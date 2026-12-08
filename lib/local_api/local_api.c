#include "local_api.h"
#include "config.h"
#include "storage.h"
#include "wifi_manager.h"
#include "irrigation.h"
#include "cloud.h"
#include "sha256.h"
#include "jsmn.h"
#include "esp_common.h"
#include "espconn.h"
#include "user_interface.h"
#include "osapi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>

#if defined(__has_include)
#  if __has_include("device_secrets.h")
#    include "device_secrets.h"
#  endif
#endif

#ifndef SMART_SOIL_DEVICE_SECRET_HEX
#define SMART_SOIL_DEVICE_SECRET_HEX ""
#endif
#ifndef SMART_SOIL_OWNERSHIP_PROOF
#define SMART_SOIL_OWNERSHIP_PROOF ""
#endif
#ifndef SMART_SOIL_FIRMWARE_VERSION
#define SMART_SOIL_FIRMWARE_VERSION "0.3.0"
#endif

#define HTTP_REQUEST_CAPACITY 2304
#define HTTP_RESPONSE_CAPACITY 1400
#define HTTP_BODY_LIMIT 1024
#define PAIR_WINDOW_MS 60000U

typedef struct {
    struct espconn *connection;
    char request[HTTP_REQUEST_CAPACITY];
    size_t request_length;
    char response[HTTP_RESPONSE_CAPACITY];
    uint8_t responded;
} http_client_t;

static struct espconn http_listener;
static esp_tcp http_listener_tcp;
static char challenge_id[33];
static char challenge_value[33];
static char challenge_client[LOCAL_CLIENT_CAPACITY];
static TickType_t challenge_expires;
static TickType_t pair_lock_until;
static TickType_t pair_next_challenge;
static uint8_t pair_fail_count;
static char boot_nonce[33];
static uint32_t last_request_counter;
static void http_disconnect_cb(void *arg);
static void http_sent_cb(void *arg);

static const char *status_text(int status)
{
    switch(status){
        case 200:return "OK";
        case 201:return "Created";
        case 202:return "Accepted";
        case 400:return "Bad Request";
        case 401:return "Unauthorized";
        case 403:return "Forbidden";
        case 404:return "Not Found";
        case 409:return "Conflict";
        case 413:return "Payload Too Large";
        case 422:return "Unprocessable Entity";
        case 429:return "Too Many Requests";
        case 503:return "Service Unavailable";
        default:return "Internal Server Error";
    }
}
static void send_json(http_client_t *client,int status,const char *code,const char *message,const char *data)
{
    if(!client||!client->connection||client->responded)return;
    char body[1050];
    int body_len=snprintf(body,sizeof(body),"{\"code\":\"%s\",\"message\":\"%s\",\"data\":%s}",code,message?message:"",data?data:"null");
    if(body_len<0||(size_t)body_len>=sizeof(body))return;
    int n=snprintf(client->response,sizeof(client->response),
        "HTTP/1.1 %d %s\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n%s",
        status,status_text(status),body_len,body);
    if(n<=0||(size_t)n>=sizeof(client->response))return;
    client->responded=1;
    (void)espconn_sent(client->connection,(uint8_t *)client->response,(uint16)n);
}
static int header_value(const char *headers,const char *name,char *out,size_t capacity)
{
    const char *line=strstr(headers,"\r\n");
    size_t name_len=strlen(name);
    if(!line)return 0;
    line+=2;
    while(*line){
        const char *end=strstr(line,"\r\n");if(!end)break;
        if(end==line)break;
        if((size_t)(end-line)>name_len&&strncasecmp(line,name,name_len)==0&&line[name_len]==':'){
            const char *v=line+name_len+1;while(v<end&&(*v==' '||*v=='\t'))v++;
            size_t n=(size_t)(end-v);if(n+1>capacity)return 0;memcpy(out,v,n);out[n]='\0';return 1;
        }
        line=end+2;
    }
    return 0;
}
static int content_length(const char *headers,size_t *length)
{
    char value[16];if(!header_value(headers,"Content-Length",value,sizeof(value))){*length=0;return 1;}
    char *end=NULL;unsigned long n=strtoul(value,&end,10);if(!end||*end||n>HTTP_BODY_LIMIT)return 0;*length=(size_t)n;return 1;
}
static int get_string(const char *body,const json_token_t *tokens,int count,int object,const char *key,char *out,size_t capacity,int required)
{
    int t=json_object_get(body,tokens,count,object,key);
    if(t<0)return required?0:2;
    return json_token_copy(body,&tokens[t],out,capacity);
}
static int get_integer(const char *body,const json_token_t *tokens,int count,int object,const char *key,int *out,int required)
{
    int t=json_object_get(body,tokens,count,object,key);
    if(t<0)return required?0:2;
    return json_token_int(body,&tokens[t],out);
}
static int get_boolean(const char *body,const json_token_t *tokens,int count,int object,const char *key,int *out,int required)
{
    int t=json_object_get(body,tokens,count,object,key);
    if(t<0)return required?0:2;
    return json_token_bool(body,&tokens[t],out);
}
static int verify_local(http_client_t *client,const char *method,const char *uri,const char *headers,const char *body,size_t body_length)
{
    app_settings_t *settings=storage_settings();
    if(!settings->paired||!settings->owner_client_id[0])return 0;
    char client_id[LOCAL_CLIENT_CAPACITY],nonce[33],signature[65];
    if(!header_value(headers,"X-Local-Client",client_id,sizeof(client_id))||
       !header_value(headers,"X-Local-Nonce",nonce,sizeof(nonce))||
       !header_value(headers,"X-Local-Signature",signature,sizeof(signature)))return 0;
    if(strcmp(client_id,settings->owner_client_id)!=0||strlen(nonce)!=32||strlen(signature)!=64)return 0;
    uint8_t nonce_bytes[16],supplied[32],expected[32],body_hash[32];
    if(!crypto_hex_decode(nonce,nonce_bytes,sizeof(nonce_bytes))||!crypto_hex_decode(signature,supplied,sizeof(supplied)))return 0;
    for(unsigned i=0;i<NONCE_CACHE_SIZE;i++)if(nonce_cache[i][0]&&strcmp(nonce_cache[i],nonce)==0)return 0;
    sha256_context_t hash;sha256_init(&hash);sha256_update(&hash,(const uint8_t *)body,body_length);sha256_final(&hash,body_hash);
    char body_hash_hex[65];crypto_hex_encode(body_hash,sizeof(body_hash),body_hash_hex);
    char signed_text[1500];int n=snprintf(signed_text,sizeof(signed_text),"%s\n%s\n%s\n%s\n%s",method,uri,client_id,nonce,body_hash_hex);
    if(n<=0||(size_t)n>=sizeof(signed_text))return 0;
    hmac_sha256(settings->local_token,sizeof(settings->local_token),(const uint8_t *)signed_text,(size_t)n,expected);
    if(!crypto_equal(supplied,expected,sizeof(expected)))return 0;
    strncpy(nonce_cache[nonce_cache_next],nonce,sizeof(nonce_cache[0])-1);
    nonce_cache[nonce_cache_next][32]='\0';nonce_cache_next=(uint8_t)((nonce_cache_next+1U)%NONCE_CACHE_SIZE);
    (void)client;
    return 1;
}
static int local_pair_challenge(const char *body,http_client_t *client,const uint8_t remote_ip[4])
{
    if(!wifi_manager_is_ap_client(remote_ip)){send_json(client,403,"PAIRING_AP_ONLY","Pairing is only allowed through the device SoftAP","null");return 1;}
    app_settings_t *cfg=storage_settings();
    if(cfg->paired||!cfg->pairing_code[0]){send_json(client,409,"ALREADY_PAIRED","Device already has an owner","null");return 1;}
    if((int32_t)(xTaskGetTickCount()-pair_lock_until)<0){send_json(client,429,"PAIRING_LOCKED","Too many incorrect pairing attempts","null");return 1;}
    if((int32_t)(xTaskGetTickCount()-pair_next_challenge)<0){send_json(client,429,"PAIRING_RATE_LIMITED","Wait before requesting another challenge","null");return 1;}
    pair_next_challenge=xTaskGetTickCount()+pdMS_TO_TICKS(1000U);
    json_token_t tokens[32];int count=json_parse(body,tokens,32);char client_id[LOCAL_CLIENT_CAPACITY];
    if(count<1||!get_string(body,tokens,count,0,"clientId",client_id,sizeof(client_id),1)||!client_id[0]){send_json(client,400,"INVALID_ARGUMENT","clientId required","null");return 1;}
    uint8_t random[16];if(os_get_random(random,sizeof(random))!=0){send_json(client,503,"RANDOM_UNAVAILABLE","Secure random source unavailable","null");return 1;}
    crypto_hex_encode(random,16,challenge_id);crypto_hex_encode(random,16,challenge_value);
    /* Use a distinct challenge value even if the first random draw is repeated. */
    if(os_get_random(random,sizeof(random))!=0){send_json(client,503,"RANDOM_UNAVAILABLE","Secure random source unavailable","null");return 1;}
    crypto_hex_encode(random,16,challenge_value);
    strncpy(challenge_client,client_id,sizeof(challenge_client)-1);challenge_client[sizeof(challenge_client)-1]='\0';
    challenge_expires=xTaskGetTickCount()+pdMS_TO_TICKS(PAIR_WINDOW_MS);
    char data[180];snprintf(data,sizeof(data),"{\"challengeId\":\"%s\",\"challenge\":\"%s\",\"expiresIn\":60}",challenge_id,challenge_value);
    send_json(client,200,"OK","",data);return 1;
}
static int local_pair_verify(const char *body,http_client_t *client,const uint8_t remote_ip[4])
{
    if(!wifi_manager_is_ap_client(remote_ip)){send_json(client,403,"PAIRING_AP_ONLY","Pairing is only allowed through the device SoftAP","null");return 1;}
    app_settings_t *cfg=storage_settings();
    if(cfg->paired||!cfg->pairing_code[0]){send_json(client,409,"ALREADY_PAIRED","Device already has an owner","null");return 1;}
    if((int32_t)(xTaskGetTickCount()-pair_lock_until)<0){send_json(client,429,"PAIRING_LOCKED","Too many incorrect pairing attempts","null");return 1;}
    if(!challenge_id[0]||(int32_t)(xTaskGetTickCount()-challenge_expires)>=0){send_json(client,410,"CHALLENGE_EXPIRED","Request a new pairing challenge","null");return 1;}
    json_token_t tokens[32];int count=json_parse(body,tokens,32);char client_id[LOCAL_CLIENT_CAPACITY],proof[65];
    if(count<1||!get_string(body,tokens,count,0,"clientId",client_id,sizeof(client_id),1)||!get_string(body,tokens,count,0,"proof",proof,sizeof(proof),1)||
       strcmp(client_id,challenge_client)!=0||strlen(proof)!=64){send_json(client,400,"INVALID_ARGUMENT","Invalid pairing proof","null");return 1;}
    char signed_text[256];int n=snprintf(signed_text,sizeof(signed_text),"smart-home/local-pair/v1\n%s\n%s\n%s\n%s",cfg->device_id,challenge_id,challenge_value,client_id);
    uint8_t expected[32],provided[32];
    if(n<=0||(size_t)n>=sizeof(signed_text)||!crypto_hex_decode(proof,provided,sizeof(provided))){send_json(client,400,"INVALID_ARGUMENT","Invalid pairing proof","null");return 1;}
    hmac_sha256((const uint8_t *)cfg->pairing_code,strlen(cfg->pairing_code),(const uint8_t *)signed_text,(size_t)n,expected);
    if(!crypto_equal(expected,provided,sizeof(expected))){
        pair_fail_count++;
        if(pair_fail_count>=5U){pair_fail_count=0;pair_lock_until=xTaskGetTickCount()+pdMS_TO_TICKS(300000U);challenge_id[0]=challenge_value[0]=challenge_client[0]='\\0';}
        send_json(client,403,"PAIRING_PROOF_INVALID","Pairing code is incorrect","null");return 1;
    }
    if(os_get_random(cfg->local_token,sizeof(cfg->local_token))!=0){send_json(client,503,"RANDOM_UNAVAILABLE","Secure random source unavailable","null");return 1;}
    cfg->paired=1;pair_fail_count=0;strncpy(cfg->owner_client_id,client_id,sizeof(cfg->owner_client_id)-1);
    memset(cfg->pairing_code,0,sizeof(cfg->pairing_code));
    if(!storage_save()){cfg->paired=0;memset(cfg->local_token,0,sizeof(cfg->local_token));send_json(client,500,"STORAGE_ERROR","Could not persist device owner","null");return 1;}
    challenge_id[0]=challenge_value[0]=challenge_client[0]='\0';memset(nonce_cache,0,sizeof(nonce_cache));nonce_cache_next=0;
    char token[65],data[100];crypto_hex_encode(cfg->local_token,32,token);snprintf(data,sizeof(data),"{\"localToken\":\"%s\",\"algorithm\":\"HMAC-SHA256\"}",token);
    send_json(client,201,"OK","",data);return 1;
}
static void handle_request(http_client_t *client,const char *method,const char *uri,const char *headers,const char *body,size_t body_length,const uint8_t remote_ip[4])
{
    char path[160];strncpy(path,uri,sizeof(path)-1);path[sizeof(path)-1]='\0';
    char *query=strchr(path,'?');if(query)*query='\0';
    json_token_t tokens[96];int count=0,root=-1;
    if(body_length){count=json_parse(body,tokens,96);if(count<1){send_json(client,400,"INVALID_ARGUMENT","Malformed JSON","null");return;}root=0;}
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/health")==0){send_json(client,200,"OK","", "{\"healthy\":true}");return;}
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/info")==0){
        app_settings_t *cfg=storage_settings();wifi_manager_state_t wifi=wifi_manager_get_state();irrigation_state_t st=irrigation_get_state();
        char ssid[80],ip[16];json_escape(wifi.ap_ssid,ssid,sizeof(ssid));strncpy(ip,wifi.station_ip,sizeof(ip)-1);ip[sizeof(ip)-1]='\0';
        char data[420];snprintf(data,sizeof(data),"{\"deviceId\":\"%s\",\"hardwareId\":\"%s\",\"firmwareVersion\":\"%s\",\"paired\":%s,\"apSsid\":\"%s\",\"apIp\":\"%s\",\"stationIp\":\"%s\",\"wifiConnected\":%s,\"pumpEnabled\":%s}",
            cfg->device_id,cfg->device_id,SMART_SOIL_FIRMWARE_VERSION,cfg->paired?"true":"false",ssid,"192.168.4.1",ip,wifi.connected?"true":"false",st.pump_enabled?"true":"false");
        send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/pair/challenge")==0){local_pair_challenge(body,client,remote_ip);return;}
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/pair/verify")==0){local_pair_verify(body,client,remote_ip);return;}
    if(!verify_local(client,method,uri,headers,body,body_length)){send_json(client,401,"LOCAL_AUTH_REQUIRED","Local request signature is invalid","null");return;}
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/cloud/identity")==0){
        if(!SMART_SOIL_OWNERSHIP_PROOF[0]||!SMART_SOIL_DEVICE_SECRET_HEX[0]){send_json(client,409,"DEVICE_NOT_ENROLLED","Generate device enrollment material before cloud binding","null");return;}
        char data[240];snprintf(data,sizeof(data),"{\"hardwareId\":\"%s\",\"ownershipProof\":\"%s\",\"protocolVersion\":1}",storage_settings()->device_id,SMART_SOIL_OWNERSHIP_PROOF);
        send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/wifi/status")==0){
        wifi_manager_state_t w=wifi_manager_get_state();char data[220];snprintf(data,sizeof(data),"{\"connected\":%s,\"status\":%u,\"stationIp\":\"%s\",\"rssi\":%d}",w.connected?"true":"false",w.status,w.station_ip,w.rssi);
        send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/wifi/scan")==0){
        int started=wifi_manager_scan_start();if(!started){send_json(client,409,"SCAN_BUSY","Wi-Fi scan is already running or unavailable","null");return;}
        send_json(client,202,"OK","", "{\"status\":\"SCANNING\"}");return;
    }
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/wifi/scan")==0){
        wifi_scan_item_t items[WIFI_SCAN_LIMIT];size_t n=0;int complete=0;wifi_manager_scan_results(items,WIFI_SCAN_LIMIT,&n,&complete);
        char data[800];size_t used=(size_t)snprintf(data,sizeof(data),"{\"complete\":%s,\"items\":[",complete?"true":"false");
        for(size_t i=0;i<n;i++){char escaped[80];if(!json_escape(items[i].ssid,escaped,sizeof(escaped)))continue;int w=snprintf(data+used,sizeof(data)-used,"%s{\"ssid\":\"%s\",\"rssi\":%d,\"channel\":%u,\"authMode\":%u}",i?",":"",escaped,items[i].rssi,items[i].channel,items[i].auth_mode);if(w<0||(size_t)w>=sizeof(data)-used)break;used+=(size_t)w;}
        snprintf(data+used,sizeof(data)-used,"]}");send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/wifi/configure")==0){
        if(!wifi_manager_is_ap_client(remote_ip)){send_json(client,403,"WIFI_CREDENTIALS_AP_ONLY","Wi-Fi credentials may only be sent over the protected device SoftAP","null");return;}
        char ssid[33],password[65];password[0]='\\0';if(!get_string(body,tokens,count,root,"ssid",ssid,sizeof(ssid),1)||get_string(body,tokens,count,root,"password",password,sizeof(password),0)==0){send_json(client,400,"INVALID_ARGUMENT","SSID or password is invalid","null");return;}
        if(!wifi_manager_set_credentials(ssid,password)){send_json(client,422,"WIFI_CONFIG_INVALID","SSID or password is invalid","null");return;}
        send_json(client,202,"OK","", "{\"status\":\"CONNECTING\"}");return;
    }
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/state")==0){
        irrigation_state_t st=irrigation_get_state();char data[360];snprintf(data,sizeof(data),"{\"raw\":%u,\"moisturePercent\":%u,\"sensorValid\":%s,\"pumpRunning\":%s,\"pumpRequested\":%s,\"pumpEnabled\":%s,\"autoMode\":%s,\"manualOverride\":%s,\"uptimeSeconds\":%lu}",
            st.raw,st.moisture_percent,st.sensor_valid?"true":"false",st.pump_running?"true":"false",st.pump_requested?"true":"false",st.pump_enabled?"true":"false",st.auto_mode?"true":"false",st.manual_override?"true":"false",(unsigned long)st.uptime_seconds);
        send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/config")==0){
        irrigation_state_t st=irrigation_get_state();char data[300];snprintf(data,sizeof(data),"{\"thresholdRaw\":%u,\"hysteresisRaw\":%u,\"maxPumpDurationSeconds\":%u,\"pumpCooldownSeconds\":%u,\"reportIntervalSeconds\":%u,\"autoMode\":%s,\"pumpEnabled\":%s}",
            st.threshold_raw,st.hysteresis_raw,st.max_runtime_seconds,st.cooldown_seconds,storage_settings()->report_interval_seconds,st.auto_mode?"true":"false",st.pump_enabled?"true":"false");
        send_json(client,200,"OK","",data);return;
    }
    if(strcmp(method,"PATCH")==0&&strcmp(path,"/local/v1/config")==0){
        irrigation_state_t st=irrigation_get_state();int dry=storage_settings()->dry_raw,wet=storage_settings()->wet_raw,threshold=st.threshold_raw,hysteresis=st.hysteresis_raw,max_runtime=st.max_runtime_seconds,cooldown=st.cooldown_seconds,report=storage_settings()->report_interval_seconds;
        int v=get_integer(body,tokens,count,root,"dryRaw",&dry,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid dryRaw","null");return;}
        v=get_integer(body,tokens,count,root,"wetRaw",&wet,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid wetRaw","null");return;}
        v=get_integer(body,tokens,count,root,"thresholdRaw",&threshold,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid thresholdRaw","null");return;}
        v=get_integer(body,tokens,count,root,"hysteresisRaw",&hysteresis,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid hysteresisRaw","null");return;}
        v=get_integer(body,tokens,count,root,"maxPumpDurationSeconds",&max_runtime,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid maxPumpDurationSeconds","null");return;}
        v=get_integer(body,tokens,count,root,"pumpCooldownSeconds",&cooldown,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid pumpCooldownSeconds","null");return;}
        v=get_integer(body,tokens,count,root,"reportIntervalSeconds",&report,0);if(v==0){send_json(client,400,"INVALID_ARGUMENT","Invalid reportIntervalSeconds","null");return;}
        irrigation_result_t result=irrigation_set_config((uint16_t)dry,(uint16_t)wet,(uint16_t)threshold,(uint16_t)hysteresis,(uint16_t)max_runtime,(uint16_t)cooldown,(uint16_t)report);
        if(result!=IRRIGATION_OK){send_json(client,422,"CONFIG_INVALID","Configuration outside safety bounds","null");return;}
        send_json(client,200,"OK","", "{\"saved\":true}");return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/commands")==0){
        char action[32],command_id[65]={0};int enabled=0,duration=0;
        if(!get_string(body,tokens,count,root,"action",action,sizeof(action),1)){send_json(client,400,"INVALID_ARGUMENT","Action required","null");return;}
        get_string(body,tokens,count,root,"commandId",command_id,sizeof(command_id),0);
        int params=json_object_get(body,tokens,count,root,"params");
        if(strcmp(action,"SET_PUMP")==0){
            if(params<0||!get_boolean(body,tokens,count,params,"enabled",&enabled,1)){send_json(client,400,"INVALID_ARGUMENT","params.enabled required","null");return;}
            if(enabled&&!get_integer(body,tokens,count,params,"durationSeconds",&duration,1)){send_json(client,400,"INVALID_ARGUMENT","durationSeconds required","null");return;}
            irrigation_result_t r=irrigation_set_pump(enabled,(uint16_t)duration,command_id);
            if(r==IRRIGATION_PUMP_DISABLED){send_json(client,422,"PUMP_DISABLED","Pump output is disabled in this firmware build","null");return;}
            if(r!=IRRIGATION_OK){send_json(client,422,"SAFETY_LIMIT_REACHED","Pump command rejected by local safety controller","null");return;}
            send_json(client,202,"OK","", "{\"accepted\":true}");return;
        }
        if(strcmp(action,"SET_AUTO_MODE")==0){
            if(params<0||!get_boolean(body,tokens,count,params,"enabled",&enabled,1)){send_json(client,400,"INVALID_ARGUMENT","params.enabled required","null");return;}
            irrigation_result_t r=irrigation_set_auto(enabled);
            if(r==IRRIGATION_PUMP_DISABLED){send_json(client,422,"PUMP_DISABLED","Pump output is disabled in this firmware build","null");return;}
            if(r!=IRRIGATION_OK){send_json(client,422,"SAFETY_LIMIT_REACHED","Automatic mode requires valid sensor data and non-zero hysteresis","null");return;}
            send_json(client,202,"OK","", "{\"accepted\":true}");return;
        }
        if(strcmp(action,"REQUEST_STATE")==0){send_json(client,200,"OK","", "{\"accepted\":true}");return;}
        send_json(client,422,"UNSUPPORTED_COMMAND","Unsupported local command","null");return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/cloud/provision")==0){
        char server_url[128],session_id[PROVISION_ID_CAPACITY],claim_token[PROVISION_TOKEN_CAPACITY];
        if(!get_string(body,tokens,count,root,"serverUrl",server_url,sizeof(server_url),1)||
           !get_string(body,tokens,count,root,"sessionId",session_id,sizeof(session_id),1)||
           !get_string(body,tokens,count,root,"claimToken",claim_token,sizeof(claim_token),1)){
            send_json(client,400,"INVALID_ARGUMENT","serverUrl, sessionId and claimToken required","null");return;
        }
        if(!wifi_manager_get_state().connected){send_json(client,503,"WIFI_OFFLINE","Connect the device to Wi-Fi first","null");return;}
        if(!SMART_SOIL_DEVICE_SECRET_HEX[0]||!SMART_SOIL_OWNERSHIP_PROOF[0]){send_json(client,409,"DEVICE_NOT_ENROLLED","Generate device enrollment material before cloud binding","null");return;}
        if(!cloud_start_provision(server_url,session_id,claim_token)){send_json(client,422,"CLOUD_CONFIG_INVALID","Cloud provisioning configuration is invalid","null");return;}
        send_json(client,202,"OK","", "{\"status\":\"REGISTERING\"}");return;
    }
    if(strcmp(method,"POST")==0&&strcmp(path,"/local/v1/cloud/disconnect")==0){cloud_stop();send_json(client,200,"OK","", "{\"disconnected\":true}");return;}
    if(strcmp(method,"GET")==0&&strcmp(path,"/local/v1/cloud/status")==0){send_json(client,200,"OK","",cloud_is_connected()?"{\"connected\":true}":"{\"connected\":false}");return;}
    send_json(client,404,"NOT_FOUND","Local endpoint not found","null");
}
static void http_recv_cb(void *arg,char *data,unsigned short length)
{
    struct espconn *connection=(struct espconn *)arg;
    if(!connection)return;
    http_client_t *client=(http_client_t *)connection->reverse;
    if(!client||client->responded)return;
    if(client->request_length+length>=sizeof(client->request)){
        send_json(client,413,"PAYLOAD_TOO_LARGE","HTTP request is too large","null");return;
    }
    memcpy(client->request+client->request_length,data,length);client->request_length+=length;client->request[client->request_length]='\0';
    char *header_end=strstr(client->request,"\r\n\r\n");if(!header_end)return;
    char method[8],uri[160];if(sscanf(client->request,"%7s %159s",method,uri)!=2){send_json(client,400,"INVALID_ARGUMENT","Invalid HTTP request line","null");return;}
    size_t body_size=0;if(!content_length(client->request,&body_size)){send_json(client,413,"PAYLOAD_TOO_LARGE","HTTP body exceeds limit","null");return;}
    size_t header_size=(size_t)(header_end-client->request)+4U;
    if(client->request_length<header_size+body_size)return;
    char *body=header_end+4;body[body_size]='\0';
    uint8_t remote_ip[4]={0};if(connection->proto.tcp)memcpy(remote_ip,connection->proto.tcp->remote_ip,4);
    handle_request(client,method,uri,client->request,body,body_size,remote_ip);
}
static void http_connect_cb(void *arg)
{
    struct espconn *connection=(struct espconn *)arg;
    if(!connection)return;
    http_client_t *client=(http_client_t *)os_zalloc(sizeof(http_client_t));
    if(!client){espconn_disconnect(connection);return;}
    client->connection=connection;connection->reverse=client;
    espconn_regist_recvcb(connection,http_recv_cb);
    espconn_regist_disconcb(connection,http_disconnect_cb);
    espconn_regist_sentcb(connection,http_sent_cb);
}
static void http_disconnect_cb(void *arg)
{
    struct espconn *connection=(struct espconn *)arg;
    if(connection&&connection->reverse){os_free(connection->reverse);connection->reverse=NULL;}
}
static void http_sent_cb(void *arg){(void)arg;}
int local_api_start(void)
{
    memset(&http_listener,0,sizeof(http_listener));memset(&http_listener_tcp,0,sizeof(http_listener_tcp));
    http_listener.type=ESPCONN_TCP;http_listener.state=ESPCONN_NONE;http_listener.proto.tcp=&http_listener_tcp;
    http_listener_tcp.local_port=80;
    if(espconn_tcp_set_max_con(4)!=ESPCONN_OK)return 0;
    if(espconn_regist_connectcb(&http_listener,http_connect_cb)!=ESPCONN_OK)return 0;
    uint8_t random_boot[16];if(os_get_random(random_boot,sizeof(random_boot))!=0)return 0;
    crypto_hex_encode(random_boot,sizeof(random_boot),boot_nonce);
    last_request_counter=0;
    return espconn_accept(&http_listener)==ESPCONN_OK;
}
