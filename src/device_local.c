#include "device_local.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#include "esp_common.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define SCAN_MAX 12
typedef struct {char ssid[33];int rssi,channel,auth;} scan_entry_t;
static scan_entry_t scan_items[SCAN_MAX];
static volatile unsigned scan_count;
static volatile bool scan_pending,scan_failed,scan_done;
static volatile uint32_t scan_time;
static char pair_nonce[32],command_nonce[32];
static uint32_t pair_issued,command_issued,verified_at;
static bool pair_verified;

static bool fresh(uint32_t start,uint32_t ttl){return (uint32_t)(device_now_ms()-start)<ttl;}
static bool nonce(char out[32])
{
    unsigned char b[16];return device_random(b,sizeof b)&&device_encode64(b,sizeof b,out,32);
}
void device_local_reset_session(void)
{
    pair_nonce[0]=command_nonce[0]=0;pair_verified=false;
}
static const char *bearer(const device_http_header_t *h)
{
    return strncmp(h->authorization,"Bearer ",7)==0?h->authorization+7:"";
}
static bool proof(const device_http_header_t *h){return device_equal(bearer(h),DEVICE_OWNERSHIP_PROOF);}
static bool verified(void){return pair_verified&&fresh(verified_at,120000U);}
static bool method(const device_http_header_t *h,const char *m,const char *p){return !strcmp(h->method,m)&&!strcmp(h->path,p);}
static bool reply(device_tls_t *tls,int status,const char *code,cJSON *data)
{
    printf("Local HTTP reply: status=%d, code=%s, free_heap=%u\r\n",status,code,(unsigned)system_get_free_heap_size());
    cJSON *o=cJSON_CreateObject();if(!o){cJSON_Delete(data);printf("Local HTTP envelope allocation failed\r\n");return false;}
    cJSON_AddStringToObject(o,"code",code);cJSON_AddStringToObject(o,"message","");
    cJSON_AddItemToObject(o,"data",data?data:cJSON_CreateNull());
    char *s=cJSON_PrintUnformatted(o);cJSON_Delete(o);if(!s){printf("Local HTTP JSON serialization failed\r\n");return false;}
    bool ok=device_http_reply(tls,status,s);free(s);return ok;
}
static bool error(device_tls_t *tls,int status,const char *code){return reply(tls,status,code,NULL);}
static cJSON *flag(const char *k,bool v){cJSON *o=cJSON_CreateObject();if(o)cJSON_AddBoolToObject(o,k,v);return o;}
static cJSON *challenge(const char *value,unsigned ttl)
{
    cJSON *o=cJSON_CreateObject();if(o){cJSON_AddStringToObject(o,"challenge",value);cJSON_AddNumberToObject(o,"expiresIn",ttl);}return o;
}
static bool safe_ssid(const unsigned char *s,unsigned n)
{
    /* Accept valid UTF-8 SSIDs; arbitrary binary SSIDs need manual support later. */
    unsigned i=0;
    while(i<n){
        unsigned c=s[i++],need=0,cp=0,min=0;
        if(c==0||c<32||c==127)return false;
        if(c<128)continue;
        if(c>=0xc2&&c<=0xdf){need=1;cp=c&31;min=0x80;}
        else if(c>=0xe0&&c<=0xef){need=2;cp=c&15;min=0x800;}
        else if(c>=0xf0&&c<=0xf4){need=3;cp=c&7;min=0x10000;}
        else return false;
        if(i+need>n)return false;
        while(need--){unsigned b=s[i++];if((b&0xc0)!=0x80)return false;cp=(cp<<6)|(b&63);}
        if(cp<min||cp>0x10ffff||(cp>=0xd800&&cp<=0xdfff))return false;
    }
    return n>0;
}
static void scan_callback(void *arg,STATUS status)
{
    unsigned count=0;
    if(status==OK){
        for(struct bss_info *p=arg;p&&count<SCAN_MAX;p=STAILQ_NEXT(p,next)){
            unsigned n=p->ssid_len;
            if(n>32||!safe_ssid(p->ssid,n))continue;
            scan_entry_t *e=&scan_items[count++];
            memcpy(e->ssid,p->ssid,n);e->ssid[n]=0;e->rssi=p->rssi;e->channel=p->channel;e->auth=p->authmode;
        }
    }
    scan_count=count;scan_failed=status!=OK;scan_done=true;scan_time=device_now_ms();scan_pending=false;
}
static bool scan_start(void)
{
    if(scan_pending)return true;
    scan_pending=true;scan_done=false;scan_failed=false;scan_count=0;
    if(!wifi_station_scan(NULL,scan_callback)){scan_pending=false;scan_failed=true;scan_done=true;return false;}
    return true;
}
static cJSON *scan_json(void)
{
    cJSON *o=cJSON_CreateObject(),*a=cJSON_CreateArray();if(!o||!a){cJSON_Delete(o);cJSON_Delete(a);return NULL;}
    bool pending=scan_pending;
    cJSON_AddStringToObject(o,"status",pending?"SCANNING":scan_failed?"FAILED":"COMPLETED");
    if(!pending){
        unsigned count=scan_count;
        for(unsigned i=0;i<count&&i<SCAN_MAX;i++){
            const scan_entry_t *e=&scan_items[i];cJSON *v=cJSON_CreateObject();if(!v)break;
            cJSON_AddStringToObject(v,"ssid",e->ssid);cJSON_AddNumberToObject(v,"rssi",e->rssi);
            cJSON_AddNumberToObject(v,"channel",e->channel);cJSON_AddBoolToObject(v,"secured",e->auth!=AUTH_OPEN);
            cJSON_AddStringToObject(v,"band","2.4GHz");cJSON_AddItemToArray(a,v);
        }
    }
    cJSON_AddItemToObject(o,"items",a);return o;
}
static cJSON *wifi_status(const device_binding_t *b,const char *reg_error)
{
    cJSON *o=cJSON_CreateObject();if(!o)return NULL;
    STATION_STATUS st=wifi_station_get_connect_status();const char *status="IDLE",*err=NULL;
    if(b->device_id[0])status="REGISTERED";
    else if(b->ssid[0]){
        switch(st){
        case STATION_GOT_IP:status="REGISTERING";err=reg_error;break;
        case STATION_WRONG_PASSWORD:status="FAILED";err="WIFI_AUTH_FAILED";break;
        case STATION_NO_AP_FOUND:status="FAILED";err="WIFI_NOT_FOUND";break;
        case STATION_CONNECT_FAIL:status="FAILED";err="NETWORK_UNREACHABLE";break;
        default:status="CONNECTING_WIFI";break;
        }
    }
    cJSON_AddStringToObject(o,"status",status);
    if(err)cJSON_AddStringToObject(o,"errorCode",err);else cJSON_AddNullToObject(o,"errorCode");
    return o;
}
static bool password_ok(const char *s)
{
    size_t n=strlen(s);if(n==0||(n>=8&&n<=63))return true;
    if(n!=64)return false;
    for(;*s;s++)if(!((*s>='0'&&*s<='9')||(*s>='a'&&*s<='f')||(*s>='A'&&*s<='F')))return false;
    return true;
}
static bool provision(device_tls_t *tls,cJSON *body,bool *reconfigure)
{
    device_binding_t *next=calloc(1,sizeof *next);if(!next)return error(tls,503,"STORAGE_ERROR");
    unsigned char secret[32];
    bool valid=device_json_copy(body,"ssid",next->ssid,sizeof next->ssid)&&safe_ssid((unsigned char*)next->ssid,strlen(next->ssid))&&
       device_json_copy(body,"password",next->password,sizeof next->password)&&password_ok(next->password)&&
       device_json_copy(body,"sessionId",next->session_id,sizeof next->session_id)&&device_id_valid(next->session_id)&&
       device_json_copy(body,"claimToken",next->claim_token,sizeof next->claim_token)&&device_decode64(next->claim_token,secret,32)&&
       device_json_copy(body,"localToken",next->local_token,sizeof next->local_token)&&device_decode64(next->local_token,secret,32);
    memset(secret,0,sizeof secret);
    bool saved=valid&&device_runtime_provision(next);
    memset(next,0,sizeof *next);free(next);
    if(!valid)return error(tls,400,"INVALID_ARGUMENT");
    if(!saved)return error(tls,503,"STORAGE_ERROR");
    *reconfigure=true;return reply(tls,202,"OK",flag("accepted",true));
}
static bool local_command(device_tls_t *tls,cJSON *body)
{
    const char *id=device_json_string(body,"commandId"),*c=device_json_string(body,"challenge");
    if(!device_id_valid(id))return error(tls,400,"INVALID_ARGUMENT");
    device_result_t r;
    if(!device_runtime_command_status(id,&r)){
        if(!command_nonce[0]||!fresh(command_issued,10000U)||!device_equal(c,command_nonce))
            return error(tls,409,"RESOURCE_CONFLICT");
        command_nonce[0]=0;
        bool reboot,changed;r=device_execute(body,false,&reboot,&changed);
    }
    cJSON *o=cJSON_CreateObject();if(!o)return error(tls,503,"STORAGE_ERROR");
    cJSON_AddStringToObject(o,"id",id);
    cJSON_AddStringToObject(o,"status",r==DEVICE_OK?"SUCCESS":"FAILED");
    if(r!=DEVICE_OK)cJSON_AddStringToObject(o,"errorCode",device_result_code(r));
    return reply(tls,200,"OK",o);
}
bool device_local_handle(device_tls_t *tls,bool ap,const char *registration_error,device_binding_t *b,bool *reconfigure)
{
    device_http_header_t h;*reconfigure=false;
    if(!device_http_header(tls,&h,false)||h.chunked){
        printf("Local HTTP header rejected or read failed: free_heap=%u\r\n",(unsigned)system_get_free_heap_size());
        return false;
    }
    const char *stage=method(&h,"GET","/local/v1/info")?"info":
        method(&h,"POST","/local/v1/pair/challenge")?"challenge":
        method(&h,"POST","/local/v1/pair/verify")?"verify":
        !strcmp(h.path,"/local/v1/wifi/scan")?"scan":
        !strcmp(h.path,"/local/v1/wifi/configure")?"configure":"other";
    printf("Local HTTP request: stage=%s, content_length=%d, free_heap=%u\r\n",stage,h.length,(unsigned)system_get_free_heap_size());
    bool ok=false;cJSON *body=NULL;
    /* GET and empty POST requests need no body allocation. The parser already
     * rejects oversized Content-Length and chunked requests. */
    if(h.length>0){
        size_t cap=(size_t)h.length+1;
        char *raw=malloc(cap);
        if(!raw){printf("Local HTTP body allocation failed: bytes=%u\r\n",(unsigned)cap);return error(tls,503,"STORAGE_ERROR");}
        bool received=device_http_body(tls,&h,raw,cap,false);
        if(received)body=device_json_parse(raw);
        memset(raw,0,cap);free(raw);
        if(!received||!body){printf("Local HTTP body read or JSON parse failed\r\n");return error(tls,400,"INVALID_ARGUMENT");}
    }
    /* Reuse the network task's existing binding snapshot rather than allocating
     * another credential-bearing buffer after the TLS handshake. */
    if(!b||!device_runtime_binding(b)||b->revoked){ok=error(tls,503,"STORAGE_ERROR");goto done;}
    bool bound=b->device_id[0]!=0;
    if(method(&h,"GET","/local/v1/info")){
        cJSON *o=cJSON_CreateObject();if(!o){ok=false;goto done;}
        cJSON_AddStringToObject(o,"hardwareId",DEVICE_HARDWARE_ID);
        cJSON_AddStringToObject(o,"model","Smart Soil");
        cJSON_AddStringToObject(o,"bootId",device_boot_id());
        cJSON_AddNumberToObject(o,"protocolVersion",1);cJSON_AddBoolToObject(o,"bound",bound);
        ok=reply(tls,200,"OK",o);goto done;
    }
    if(ap&&!bound){
        if(!proof(&h)){ok=error(tls,401,"UNAUTHORIZED");goto done;}
        if(method(&h,"POST","/local/v1/pair/challenge")){
            pair_verified=false;if(!nonce(pair_nonce)){ok=error(tls,503,"STORAGE_ERROR");goto done;}
            pair_issued=device_now_ms();ok=reply(tls,200,"OK",challenge(pair_nonce,30));goto done;
        }
        if(method(&h,"POST","/local/v1/pair/verify")){
            if(!pair_nonce[0]||!fresh(pair_issued,30000U)||!device_equal(device_json_string(body,"challenge"),pair_nonce)){
                ok=error(tls,403,"INVALID_DEVICE_PROOF");goto done;}
            pair_nonce[0]=0;pair_verified=true;verified_at=device_now_ms();
            ok=reply(tls,200,"OK",flag("verified",true));goto done;
        }
        if(!verified()){ok=error(tls,403,"INVALID_DEVICE_PROOF");goto done;}
        verified_at=device_now_ms();
        if(method(&h,"GET","/local/v1/wifi/scan")||method(&h,"POST","/local/v1/wifi/scan")){
            if(!scan_pending&&(!scan_done||!fresh(scan_time,15000U)||!strcmp(h.method,"POST")))scan_start();
            ok=reply(tls,scan_pending?202:200,"OK",scan_json());goto done;
        }
        if(method(&h,"POST","/local/v1/wifi/configure")){ok=provision(tls,body,reconfigure);goto done;}
        if(method(&h,"GET","/local/v1/wifi/status")){ok=reply(tls,200,"OK",wifi_status(b,registration_error));goto done;}
        if(method(&h,"POST","/local/v1/wifi/cancel")){
            if(device_runtime_cancel()){*reconfigure=true;ok=reply(tls,200,"OK",flag("cancelled",true));}
            else ok=error(tls,409,"RESOURCE_CONFLICT");
            goto done;
        }
        ok=error(tls,404,"NOT_FOUND");goto done;
    }
    if(!bound||ap||strlen(b->local_token)<32||!device_equal(bearer(&h),b->local_token)){
        ok=error(tls,401,"UNAUTHORIZED");goto done;
    }
    if(method(&h,"GET","/local/v1/state"))ok=reply(tls,200,"OK",device_state_json(b->device_id,true));
    else if(method(&h,"GET","/local/v1/config"))ok=reply(tls,200,"OK",device_config_json(b->device_id));
    else if(method(&h,"GET","/local/v1/health"))ok=reply(tls,200,"OK",flag("healthy",true));
    else if(method(&h,"GET","/local/v1/commands/challenge")){
        if(!nonce(command_nonce))ok=error(tls,503,"STORAGE_ERROR");
        else{command_issued=device_now_ms();ok=reply(tls,200,"OK",challenge(command_nonce,10));}
    }else if(method(&h,"POST","/local/v1/commands"))ok=local_command(tls,body);
    else if(!strcmp(h.method,"GET")&&!strncmp(h.path,"/local/v1/commands/",19)){
        const char *id=h.path+19;device_result_t r;
        if(!device_runtime_command_status(id,&r))ok=error(tls,404,"NOT_FOUND");
        else{
            cJSON *o=cJSON_CreateObject();if(o){cJSON_AddStringToObject(o,"id",id);cJSON_AddStringToObject(o,"status",r==DEVICE_OK?"SUCCESS":"FAILED");
            if(r!=DEVICE_OK)cJSON_AddStringToObject(o,"errorCode",device_result_code(r));}ok=reply(tls,200,"OK",o);
        }
    }else if(method(&h,"PATCH","/local/v1/config"))ok=error(tls,409,"CONFIG_SYNC_REQUIRED");
    else ok=error(tls,404,"NOT_FOUND");
done:
    cJSON_Delete(body);return ok;
}
#endif
