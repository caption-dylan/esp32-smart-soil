#include "device_ota.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#ifndef DEVICE_CLOUD_PATH
#define DEVICE_CLOUD_PATH ""
#endif
#include "config.h"
#include "device_protocol.h"
#include "device_runtime.h"
#include "device_transport.h"
#include "device_http.h"
#include "device_time.h"
#include "esp_ota_ops.h"
#include "esp_partition.h"
#include "esp_system.h"
#include "nvs.h"
#include "mbedtls/sha256.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define OTA_MANIFEST_CAP 1024U
#define OTA_URL_CAP 256U
#define OTA_GUARD_NS "otaguard"
#define OTA_GUARD_PENDING "pending"
#define OTA_GUARD_PREVIOUS "previous"
#define OTA_ROLLBACK_MS 180000U

static bool available;
static char offered_version[32];
static char offered_url[OTA_URL_CAP];
static char offered_sha256[65];
static uint32_t offered_size;

typedef struct { char data[OTA_MANIFEST_CAP]; size_t used; } manifest_buffer_t;

static esp_err_t manifest_event(esp_http_client_event_t *event)
{
    if(event->event_id!=HTTP_EVENT_ON_DATA || !event->data || event->data_len<=0)return ESP_OK;
    manifest_buffer_t *b=(manifest_buffer_t*)event->user_data;
    if(!b || (size_t)event->data_len>=sizeof b->data-b->used)return ESP_FAIL;
    memcpy(b->data+b->used,event->data,(size_t)event->data_len);
    b->used+=(size_t)event->data_len;b->data[b->used]=0;
    return ESP_OK;
}
static bool https_url(const char *url)
{
    return url && strncmp(url,"https://",8)==0 && strlen(url)<OTA_URL_CAP &&
        strchr(url+8,'/')!=NULL;
}
static size_t origin_length(const char *url)
{
    if(!https_url(url))return 0;
    const char *end=strchr(url+8,'/');
    return end?(size_t)(end-url):strlen(url);
}
static bool same_origin(const char *a,const char *b)
{
    size_t an=origin_length(a),bn=origin_length(b);
    return an>0 && an==bn && strncmp(a,b,an)==0;
}
static bool version_parts(const char *text,unsigned out[3])
{
    if(!text)return false;
    char tail=0;
    return sscanf(text,"%u.%u.%u%c",&out[0],&out[1],&out[2],&tail)>=3;
}
static bool newer_version(const char *candidate,const char *current)
{
    unsigned a[3]={0},b[3]={0};
    if(!version_parts(candidate,a)||!version_parts(current,b))return false;
    for(unsigned i=0;i<3;i++){if(a[i]>b[i])return true;if(a[i]<b[i])return false;}
    return false;
}
static bool hex_digest(const char *text,unsigned char out[32])
{
    if(!text||strlen(text)!=64)return false;
    for(unsigned i=0;i<32;i++){
        unsigned a,b;char x=text[i*2],y=text[i*2+1];
        if(x>='0'&&x<='9')a=(unsigned)(x-'0');else if(x>='a'&&x<='f')a=(unsigned)(x-'a'+10);else if(x>='A'&&x<='F')a=(unsigned)(x-'A'+10);else return false;
        if(y>='0'&&y<='9')b=(unsigned)(y-'0');else if(y>='a'&&y<='f')b=(unsigned)(y-'a'+10);else if(y>='A'&&y<='F')b=(unsigned)(y-'A'+10);else return false;
        out[i]=(unsigned char)((a<<4)|b);
    }
    return true;
}
static bool build_manifest_url(char *out,size_t cap,const device_binding_t *binding)
{
    if(!binding||!binding->device_id[0]||!binding->device_token[0]||
       !DEVICE_CLOUD_HOST[0]||!DEVICE_CLOUD_CA_PEM[0])return false;
    int n=snprintf(out,cap,"https://%s:%s%s/api/v1/devices/%s/firmware/manifest",
        DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,DEVICE_CLOUD_PATH,binding->device_id);
    return n>0&&(size_t)n<cap;
}
static bool request_open(device_tls_t *tls,const char *url,const device_binding_t *binding,
                          const char *method,device_http_header_t *response)
{
    if(!tls||!https_url(url)||!binding||!binding->device_id[0]||!binding->device_token[0])return false;
    size_t origin=origin_length(url);
    const char *path=url+origin;
    if(!origin||!path[0]||path[0]!='/'||strchr(path,'\r')||strchr(path,'\n'))return false;
    device_tls_init(tls);
    if(!device_tls_cloud(tls)){device_tls_close(tls);return false;}
    char request[1024],authorization[DEVICE_TOKEN_CAP+16];
    int an=snprintf(authorization,sizeof authorization,"Bearer %s",binding->device_token);
    if(an<=0||(size_t)an>=sizeof authorization){device_tls_close(tls);return false;}
    int n=snprintf(request,sizeof request,
        "%s %s HTTP/1.1\r\nHost: %s:%s\r\nAuthorization: %s\r\n"
        "X-Device-ID: %s\r\nAccept: application/json, application/octet-stream\r\n"
        "Connection: close\r\n\r\n",
        method,path,DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,authorization,binding->device_id);
    memset(authorization,0,sizeof authorization);
    if(n<=0||(size_t)n>=sizeof request||!device_tls_write(tls,request,(size_t)n)||
       !device_http_header(tls,response,true)){device_tls_close(tls);return false;}
    return true;
}
static bool read_firmware_bytes(device_tls_t *tls,unsigned char *buffer,size_t wanted,
                                mbedtls_sha256_context *sha,esp_ota_handle_t handle)
{
    if(!tls||!buffer||!sha||wanted==0||wanted>1024U)return false;
    size_t received=0;uint32_t start=device_now_ms();
    while(received<wanted){
        int n=device_tls_read(tls,buffer+received,wanted-received);
        if(n==MBEDTLS_ERR_SSL_WANT_READ||n==MBEDTLS_ERR_SSL_WANT_WRITE||n==MBEDTLS_ERR_SSL_TIMEOUT){
            if((uint32_t)(device_now_ms()-start)>30000U)return false;
            continue;
        }
        if(n<=0||(size_t)n>wanted-received)return false;
        if(mbedtls_sha256_update_ret(sha,buffer,(size_t)n)!=0||
           esp_ota_write(handle,buffer,(size_t)n)!=ESP_OK)return false;
        received+=(size_t)n;
    }
    return true;
}
bool device_ota_check(void)
{
    device_binding_t binding={0};char manifest_url[OTA_URL_CAP];
    if(!device_runtime_binding(&binding)||binding.revoked||
       !build_manifest_url(manifest_url,sizeof manifest_url,&binding)){
        memset(&binding,0,sizeof binding);return false;
    }
    device_tls_t tls;device_http_header_t response;manifest_buffer_t body={0};
    bool opened=request_open(&tls,manifest_url,&binding,"GET",&response);
    memset(&binding,0,sizeof binding);
    if(!opened)return false;
    bool received=response.status==200&&response.length>=0&&!response.chunked&&
        (size_t)response.length<sizeof body.data&&
        device_http_body(&tls,&response,body.data,sizeof body.data,true);
    device_tls_close(&tls);
    if(!received||body.used==0)return false;
    cJSON *json=device_json_parse(body.data);if(!json)return false;
    const char *version=device_json_string(json,"version");
    const char *url=device_json_string(json,"url");
    const char *digest=device_json_string(json,"sha256");
    uint32_t size=0;const esp_partition_t *target=esp_ota_get_next_update_partition(NULL);
    unsigned char parsed_digest[32];
    bool valid=version&&strlen(version)<sizeof offered_version&&url&&https_url(url)&&
        same_origin(manifest_url,url)&&device_json_uint(json,"size",target?target->size:0,&size)&&
        size>0&&digest&&hex_digest(digest,parsed_digest)&&target&&
        newer_version(version,SMART_SOIL_FIRMWARE_VERSION);
    if(valid){
        strcpy(offered_version,version);strcpy(offered_url,url);strcpy(offered_sha256,digest);
        offered_size=size;available=true;
        printf("OTA available: version=%s size=%lu free_heap=%u\r\n",offered_version,(unsigned long)offered_size,(unsigned)esp_get_free_heap_size());
    }else{
        available=false;offered_version[0]=0;offered_url[0]=0;offered_sha256[0]=0;offered_size=0;
    }
    cJSON_Delete(json);memset(&body,0,sizeof body);return valid;
}
bool device_ota_available(void){return available;}
const char *device_ota_version(void){return offered_version;}
uint32_t device_ota_size(void){return offered_size;}

static bool set_rollback_guard(uint8_t previous_subtype)
{
    nvs_handle h;if(nvs_open(OTA_GUARD_NS,NVS_READWRITE,&h)!=ESP_OK)return false;
    esp_err_t r=nvs_set_u8(h,OTA_GUARD_PREVIOUS,previous_subtype);
    if(r==ESP_OK)r=nvs_set_u8(h,OTA_GUARD_PENDING,1);
    if(r==ESP_OK)r=nvs_commit(h);
    nvs_close(h);return r==ESP_OK;
}
void device_ota_confirm(void)
{
    nvs_handle h;if(nvs_open(OTA_GUARD_NS,NVS_READWRITE,&h)!=ESP_OK)return;
    (void)nvs_erase_key(h,OTA_GUARD_PENDING);(void)nvs_erase_key(h,OTA_GUARD_PREVIOUS);
    (void)nvs_commit(h);nvs_close(h);
    printf("OTA boot confirmed by cloud connection\r\n");
}
static void rollback_task(void *arg)
{
    (void)arg;vTaskDelay(pdMS_TO_TICKS(OTA_ROLLBACK_MS));
    nvs_handle h;uint8_t pending=0,previous=0;
    if(nvs_open(OTA_GUARD_NS,NVS_READONLY,&h)!=ESP_OK){vTaskDelete(NULL);return;}
    esp_err_t r=nvs_get_u8(h,OTA_GUARD_PENDING,&pending);
    if(r==ESP_OK && pending==1)r=nvs_get_u8(h,OTA_GUARD_PREVIOUS,&previous);
    nvs_close(h);
    if(r==ESP_OK && pending==1){
        const esp_partition_t *old=esp_partition_find_first(ESP_PARTITION_TYPE_APP,previous,NULL);
        if(old && esp_ota_set_boot_partition(old)==ESP_OK){
            printf("OTA health confirmation timed out; rolling back\r\n");
            esp_restart();
        }
    }
    vTaskDelete(NULL);
}
void device_ota_boot_guard(void)
{
    nvs_handle h;uint8_t pending=0;
    if(nvs_open(OTA_GUARD_NS,NVS_READONLY,&h)!=ESP_OK)return;
    esp_err_t r=nvs_get_u8(h,OTA_GUARD_PENDING,&pending);nvs_close(h);
    if(r==ESP_OK && pending==1 && xTaskCreate(rollback_task,"ota_guard",2048,NULL,2,NULL)!=pdPASS)
        printf("OTA rollback guard task could not start\r\n");
}
static void finish_handle(esp_ota_handle_t handle){(void)esp_ota_end(handle);}
bool device_ota_install(void)
{
    device_binding_t binding={0};
    if(!available||!device_ota_check()||!available||
       !device_runtime_binding(&binding)||binding.revoked)return false;
    const esp_partition_t *target=esp_ota_get_next_update_partition(NULL);
    const esp_partition_t *running=esp_ota_get_running_partition();
    if(!target||!running||offered_size==0||offered_size>target->size){memset(&binding,0,sizeof binding);return false;}
    device_tls_t tls;device_http_header_t response;
    bool opened=request_open(&tls,offered_url,&binding,"GET",&response);
    memset(&binding,0,sizeof binding);
    if(!opened)return false;
    if(response.status!=200||response.length<0||(uint32_t)response.length!=offered_size||response.chunked){
        printf("OTA download response rejected: status=%d length=%d chunked=%d\r\n",response.status,response.length,response.chunked);
        device_tls_close(&tls);return false;
    }
    esp_ota_handle_t handle=0;bool begun=false,success=false;
    if(esp_ota_begin(target,offered_size,&handle)!=ESP_OK)goto done;
    begun=true;
    mbedtls_sha256_context sha;mbedtls_sha256_init(&sha);
    if(mbedtls_sha256_starts_ret(&sha,0)!=0){mbedtls_sha256_free(&sha);goto done;}
    unsigned char buffer[1024],actual[32],expected[32];
    if(!hex_digest(offered_sha256,expected)){mbedtls_sha256_free(&sha);goto done;}
    uint32_t total=0;
    while(total<offered_size){
        size_t chunk=(offered_size-total)>sizeof buffer?sizeof buffer:(size_t)(offered_size-total);
        if(!read_firmware_bytes(&tls,buffer,chunk,&sha,handle)){mbedtls_sha256_free(&sha);goto done;}
        total+=(uint32_t)chunk;
    }
    if(mbedtls_sha256_finish_ret(&sha,actual)!=0){mbedtls_sha256_free(&sha);goto done;}
    mbedtls_sha256_free(&sha);
    if(total!=offered_size||memcmp(actual,expected,sizeof actual)!=0)goto done;
    if(esp_ota_end(handle)!=ESP_OK){begun=false;goto done;}
    begun=false;
    if(!set_rollback_guard(running->subtype))goto done;
    if(esp_ota_set_boot_partition(target)!=ESP_OK){device_ota_confirm();goto done;}
    printf("OTA image verified; switching partition %u -> %u, rebooting\r\n",running->subtype,target->subtype);
    success=true;device_tls_close(&tls);esp_restart();return true;
done:
    if(begun)(void)esp_ota_end(handle);
    device_tls_close(&tls);
    if(!success)printf("OTA installation failed; current firmware retained\r\n");
    return false;
}

#else
bool device_ota_check(void){return false;}
bool device_ota_available(void){return false;}
const char *device_ota_version(void){return "";}
uint32_t device_ota_size(void){return 0;}
bool device_ota_install(void){return false;}
void device_ota_boot_guard(void){}
void device_ota_confirm(void){}
#endif
