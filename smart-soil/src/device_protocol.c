#include "device_protocol.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#include "config.h"
#include "device_wifi.h"
#include "device_time.h"
#include "device_trust.h"
#include "device_ota.h"
#include "esp_system.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>

#define FW_VERSION SMART_SOIL_FIRMWARE_VERSION
static char boot_id[32];
static uint32_t sequence, clock_tick;
static uint64_t clock_epoch_ms;
static bool clock_valid;

cJSON *device_json_parse(const char *text)
{
    if(!text)return NULL;
    unsigned depth=0;bool quoted=false,escape=false;
    for(const unsigned char *p=(const unsigned char*)text;*p;p++){
        if(quoted){if(escape)escape=false;else if(*p=='\\')escape=true;else if(*p=='"')quoted=false;continue;}
        if(*p=='"')quoted=true;
        else if(*p=='{'||*p=='['){if(++depth>16)return NULL;}
        else if(*p=='}'||*p==']'){if(!depth)return NULL;depth--;}
    }
    if(depth||quoted||escape)return NULL;
    return cJSON_ParseWithOpts(text,NULL,1);
}
static cJSON *item(cJSON *o,const char *k){return o&&(o->type&255)==cJSON_Object?cJSON_GetObjectItem(o,k):NULL;}
const char *device_json_string(cJSON *o,const char *k)
{
    cJSON *v=item(o,k);return v&&(v->type&255)==cJSON_String?v->valuestring:NULL;
}
bool device_json_uint(cJSON *o,const char *k,uint32_t max,uint32_t *out)
{
    cJSON *v=item(o,k);
    if(!v||(v->type&255)!=cJSON_Number||!isfinite(v->valuedouble)||v->valuedouble<0||v->valuedouble>max)return false;
    uint32_t n=(uint32_t)v->valuedouble;if((double)n!=v->valuedouble)return false;*out=n;return true;
}
bool device_json_bool(cJSON *o,const char *k,bool *out)
{
    cJSON *v=item(o,k);if(!v)return false;
    if((v->type&255)==cJSON_True){*out=true;return true;}
    if((v->type&255)==cJSON_False){*out=false;return true;}return false;
}
bool device_json_copy(cJSON *o,const char *k,char *dst,size_t cap)
{
    const char *s=device_json_string(o,k);if(!s||strlen(s)>=cap)return false;strcpy(dst,s);return true;
}
static bool number(cJSON *o,const char *k,double *out)
{
    cJSON *v=item(o,k);if(!v||(v->type&255)!=cJSON_Number||!isfinite(v->valuedouble))return false;*out=v->valuedouble;return true;
}
/* Test the actual SDK libc and cJSON paths before serving network requests.
 * No device credentials or real request data are used. */
static bool json_runtime_check(void)
{
    char number_text[32] = {0};
    double parsed = 0;
    int length = snprintf(number_text,sizeof number_text,"%1.15g",1.25);
    bool format_ok = length==4 && !strcmp(number_text,"1.25");
    bool scan_ok = format_ok && sscanf(number_text,"%lg",&parsed)==1 && parsed==1.25;
    cJSON *o=cJSON_CreateObject();
    if(o){
        cJSON_AddNumberToObject(o,"protocolVersion",1);
        cJSON_AddNumberToObject(o,"fraction",1.25);
        cJSON_AddBoolToObject(o,"bound",false);
        cJSON_AddStringToObject(o,"model","Smart Soil");
    }
    char *json=o?cJSON_PrintUnformatted(o):NULL;
    cJSON_Delete(o);
    cJSON *decoded=json?device_json_parse(json):NULL;
    uint32_t version=0;double fraction=0;bool bound=true;
    const char *model=device_json_string(decoded,"model");
    bool json_ok=decoded&&device_json_uint(decoded,"protocolVersion",1,&version)&&version==1&&
        number(decoded,"fraction",&fraction)&&fraction==1.25&&
        device_json_bool(decoded,"bound",&bound)&&!bound&&model&&!strcmp(model,"Smart Soil");
    cJSON_Delete(decoded);free(json);
    printf("JSON runtime check: format=%s, scan=%s, roundtrip=%s, free_heap=%u\r\n",
        format_ok?"OK":"FAILED",scan_ok?"OK":"FAILED",json_ok?"OK":"FAILED",
        (unsigned)esp_get_free_heap_size());
    return format_ok&&scan_ok&&json_ok;
}
bool device_protocol_init(void)
{
    if(!json_runtime_check())return false;
    unsigned char b[16];return device_random(b,sizeof b)&&device_encode64(b,sizeof b,boot_id,sizeof boot_id);
}
const char *device_boot_id(void){return boot_id;}
static bool leap(unsigned y){return y%4==0&&(y%100!=0||y%400==0);}
static bool digits(const char **p,unsigned n,unsigned *out)
{
    unsigned x=0;for(unsigned i=0;i<n;i++){if(**p<'0'||**p>'9')return false;x=x*10U+(unsigned)(*(*p)++-'0');}*out=x;return true;
}
static bool ch(const char **p,char c){if(**p!=c)return false;(*p)++;return true;}
/* Server timestamps are RFC3339 UTC (Go time.Now().UTC()). */
static bool parse_time(const char *p,uint64_t *out)
{
    unsigned y,m,d,h,min,s,ms=0,places=0;
    if(!p||!digits(&p,4,&y)||!ch(&p,'-')||!digits(&p,2,&m)||!ch(&p,'-')||!digits(&p,2,&d)||
       !ch(&p,'T')||!digits(&p,2,&h)||!ch(&p,':')||!digits(&p,2,&min)||!ch(&p,':')||!digits(&p,2,&s))return false;
    if(*p=='.'){
        p++;while(*p>='0'&&*p<='9'){if(places<3)ms=ms*10U+(unsigned)(*p-'0');places++;p++;if(places>9)return false;}
        if(!places)return false;
        while(places<3){ms*=10;places++;}
    }
    if(*p!='Z'||p[1]||y<2024||y>2099||m<1||m>12||h>23||min>59||s>59)return false;
    const unsigned dm[]={31,28,31,30,31,30,31,31,30,31,30,31};
    if(d<1||d>dm[m-1]+(m==2&&leap(y)))return false;
    uint64_t days=0;for(unsigned yr=1970;yr<y;yr++)days+=365+leap(yr);
    for(unsigned mon=1;mon<m;mon++)days+=dm[mon-1]+(mon==2&&leap(y));
    days+=d-1;
    *out=((days*24+h)*60*60+min*60+s)*1000+ms;return true;
}
void device_clock_reset(void){clock_valid=false;}
bool device_clock_update(const char *utc)
{
    uint64_t x;if(!parse_time(utc,&x))return false;
    clock_epoch_ms=x;clock_tick=device_now_ms();clock_valid=true;
    device_time_authenticated(x/1000ULL);return true;
}
bool device_clock_fresh(void){return clock_valid&&(uint32_t)(device_now_ms()-clock_tick)<45000U;}
static uint64_t epoch_now(void){return clock_epoch_ms+(uint32_t)(device_now_ms()-clock_tick);}
bool device_command_fresh_limit(const char *expiry,uint32_t max_seconds)
{
    uint64_t end;
    if(!device_clock_fresh()||!parse_time(expiry,&end)||max_seconds==0||max_seconds>1200)return false;
    uint64_t now=epoch_now();
    return end>now+1000&&end<=now+(uint64_t)max_seconds*1000ULL+1000ULL;
}
bool device_command_fresh(const char *expiry){return device_command_fresh_limit(expiry,60);}
static void timestamp(char out[32])
{
    if(!device_clock_fresh()){strcpy(out,"0001-01-01T00:00:00Z");return;}
    uint64_t seconds=epoch_now()/1000,days=seconds/86400;
    unsigned y=1970;while(days>=365U+(unsigned)leap(y)){days-=365U+(unsigned)leap(y);y++;}
    const unsigned dm[]={31,28,31,30,31,30,31,31,30,31,30,31};unsigned m=1;
    while(days>=dm[m-1]+(m==2&&leap(y))){days-=dm[m-1]+(m==2&&leap(y));m++;}
    unsigned h=(unsigned)(seconds%86400/3600),min=(unsigned)(seconds%3600/60),s=(unsigned)(seconds%60);
    snprintf(out,32,"%04u-%02u-%02uT%02u:%02u:%02uZ",y,m,(unsigned)days+1,h,min,s);
}
cJSON *device_state_json(const char *id,bool online)
{
    soil_control_t s;device_runtime_snapshot(&s);
    cJSON *o=cJSON_CreateObject(),*p=cJSON_CreateObject();if(!o||!p){cJSON_Delete(o);cJSON_Delete(p);return NULL;}
    cJSON_AddStringToObject(o,"deviceId",id);
    cJSON_AddBoolToObject(o,"online",online);
    cJSON_AddStringToObject(o,"bootId",boot_id);
    cJSON_AddNumberToObject(o,"sequence",++sequence);
    cJSON_AddNumberToObject(o,"configVersion",s.config.version);
    cJSON_AddNumberToObject(o,"uptimeSeconds",device_now_ms()/1000U);
    if(device_wifi_status()==DEVICE_STA_GOT_IP)cJSON_AddNumberToObject(o,"wifiRssi",device_wifi_rssi());
    if(s.healthy)cJSON_AddNullToObject(o,"errorCode");else cJSON_AddStringToObject(o,"errorCode","SENSOR_ERROR");
    if(device_clock_fresh()){char utc[32];timestamp(utc);cJSON_AddStringToObject(o,"reportedAt",utc);}else cJSON_AddNullToObject(o,"reportedAt");
    if(s.healthy){cJSON_AddNumberToObject(p,"soilRaw",s.raw);cJSON_AddNumberToObject(p,"soilMoisture",s.moisture);}
    cJSON_AddBoolToObject(p,"pumpEnabled",s.running);
    cJSON_AddBoolToObject(p,"wateringRequested",s.requested);
    cJSON_AddBoolToObject(p,"autoMode",s.config.auto_mode);
    cJSON_AddBoolToObject(p,"wateringTimeAllowed",s.schedule_valid && s.clock_valid && soil_schedule_allowed(&s.schedule,s.local_minute));
    cJSON_AddNumberToObject(p,"trustVersion",device_trust_version());
    cJSON_AddBoolToObject(p,"otaAvailable",device_ota_available());
    cJSON_AddStringToObject(p,"otaVersion",device_ota_version());
    cJSON_AddNumberToObject(p,"otaSizeBytes",device_ota_size());
    cJSON_AddNumberToObject(p,"moistureThreshold",s.config.threshold);
    uint32_t pump_elapsed_ms=s.running?(uint32_t)(device_now_ms()-s.started_ms):0U;
    uint32_t pump_remaining_ms=s.running && s.duration_ms>pump_elapsed_ms?s.duration_ms-pump_elapsed_ms:0U;
    cJSON_AddNumberToObject(p,"pumpRunningSeconds",pump_elapsed_ms/1000U);
    cJSON_AddNumberToObject(p,"pumpRemainingSeconds",pump_remaining_ms/1000U+(pump_remaining_ms%1000U!=0U));
    cJSON_AddBoolToObject(p,"sensorHealthy",s.healthy);
    uint32_t cooldown=soil_control_cooldown_remaining(&s,device_now_ms());
    bool locked=device_runtime_start_lock()!=0;
    cJSON_AddBoolToObject(p,"safetyLocked",!PUMP_ENABLED||!s.healthy||cooldown>0||locked);
    cJSON_AddBoolToObject(p,"interactivePumpSupported",true);
    cJSON_AddNumberToObject(p,"cooldownRemainingSeconds",cooldown);
    const char *reason=!PUMP_ENABLED?"PUMP_DISABLED":!s.healthy?"SENSOR_ERROR":locked?"START_LOCKED":cooldown?"COOLDOWN":NULL;
    if(reason)cJSON_AddStringToObject(p,"pumpSafetyReason",reason);
    else cJSON_AddNullToObject(p,"pumpSafetyReason");
    cJSON_AddItemToObject(o,"properties",p);
    return o;
}
cJSON *device_config_json(const char *id)
{
    soil_control_t s;device_runtime_snapshot(&s);soil_config_t *c=&s.config;
    cJSON *o=cJSON_CreateObject();if(!o)return NULL;
    cJSON_AddStringToObject(o,"deviceId",id);
    cJSON_AddBoolToObject(o,"autoMode",c->auto_mode);
    cJSON *schedule=cJSON_CreateObject();
    if(!schedule){cJSON_Delete(o);return NULL;}
    cJSON_AddBoolToObject(schedule,"enabled",s.schedule.enabled);
    cJSON_AddNumberToObject(schedule,"utcOffsetMinutes",s.schedule.utc_offset_minutes);
    cJSON_AddNumberToObject(schedule,"morningStartMinute",s.schedule.morning_start);
    cJSON_AddNumberToObject(schedule,"morningEndMinute",s.schedule.morning_end);
    cJSON_AddNumberToObject(schedule,"eveningStartMinute",s.schedule.evening_start);
    cJSON_AddNumberToObject(schedule,"eveningEndMinute",s.schedule.evening_end);
    cJSON_AddItemToObject(o,"wateringSchedule",schedule);
    cJSON_AddNumberToObject(o,"moistureThreshold",c->threshold);
    cJSON_AddNumberToObject(o,"moistureHysteresis",c->hysteresis);
    cJSON_AddNumberToObject(o,"maxPumpDurationSeconds",c->max_seconds);
    cJSON_AddNumberToObject(o,"pumpCooldownSeconds",c->cooldown_seconds);
    cJSON_AddNumberToObject(o,"reportIntervalSeconds",c->report_seconds);
    if(c->calibrated){cJSON_AddNumberToObject(o,"dryRaw",c->dry_raw);cJSON_AddNumberToObject(o,"wetRaw",c->wet_raw);}
    else{cJSON_AddNullToObject(o,"dryRaw");cJSON_AddNullToObject(o,"wetRaw");}
    cJSON_AddNumberToObject(o,"version",c->version);
    if(device_clock_fresh()){char utc[32];timestamp(utc);cJSON_AddStringToObject(o,"updatedAt",utc);}
    return o;
}
static bool capability(cJSON *a,const char *key,const char *type,bool writable,const char *unit)
{
    cJSON *o=cJSON_CreateObject();if(!o)return false;
    cJSON_AddStringToObject(o,"key",key);cJSON_AddStringToObject(o,"type",type);
    cJSON_AddBoolToObject(o,"readable",true);cJSON_AddBoolToObject(o,"writable",writable);
    if(unit)cJSON_AddStringToObject(o,"unit",unit);
    cJSON_AddItemToArray(a,o);return true;
}
cJSON *device_registration_json(const device_binding_t *b)
{
    char signature[87];if(!device_sign_registration(b->session_id,b->claim_token,signature))return NULL;
    cJSON *o=cJSON_CreateObject(),*a=cJSON_CreateArray();if(!o||!a){cJSON_Delete(o);cJSON_Delete(a);return NULL;}
    cJSON_AddStringToObject(o,"hardwareId",DEVICE_HARDWARE_ID);
    cJSON_AddStringToObject(o,"model","Smart Soil");
    cJSON_AddStringToObject(o,"type","SMART_IRRIGATION");
    cJSON_AddStringToObject(o,"firmwareVersion",FW_VERSION);
    cJSON_AddNumberToObject(o,"protocolVersion",1);
    cJSON_AddStringToObject(o,"devicePublicKey",DEVICE_PUBLIC_KEY);
    cJSON_AddStringToObject(o,"sessionId",b->session_id);
    cJSON_AddStringToObject(o,"claimToken",b->claim_token);
    cJSON_AddStringToObject(o,"registrationProof",signature);
    cJSON_AddItemToObject(o,"capabilities",a);
    if(!capability(a,"soilMoisture","Percentage",false,"%")||!capability(a,"soilRaw","Integer",false,NULL)||
       !capability(a,"pump","Boolean",true,NULL)||!capability(a,"autoMode","Boolean",true,NULL)||
       !capability(a,"moistureThreshold","Percentage",true,"%")||!capability(a,"wifiRssi","Integer",false,"dBm")||
       !capability(a,"maxPumpDuration","Integer",true,"s")){cJSON_Delete(o);return NULL;}
    return o;
}
const char *device_result_code(device_result_t r)
{
    switch(r){case DEVICE_OK:return "OK";case DEVICE_CONFLICT:return "RESOURCE_CONFLICT";
    case DEVICE_SAFETY:return "SAFETY_LIMIT_REACHED";case DEVICE_STORAGE:return "STORAGE_ERROR";
    default:return "INVALID_ARGUMENT";}
}
static bool config_parse(cJSON *p,soil_config_t *cfg,soil_schedule_t *schedule,device_power_mode_t *power_mode)
{
    cJSON *o=item(p,"config");uint32_t v,max,cool,report,dry,wet,expected;
    if(!device_json_uint(p,"expectedVersion",UINT32_MAX-1,&expected)||
       !device_json_uint(o,"version",UINT32_MAX,&v)||v!=expected+1||
       !device_json_bool(o,"autoMode",&cfg->auto_mode)||!number(o,"moistureThreshold",&cfg->threshold)||
       !number(o,"moistureHysteresis",&cfg->hysteresis)||
       !device_json_uint(o,"maxPumpDurationSeconds",30,&max)||
       !device_json_uint(o,"pumpCooldownSeconds",86400,&cool)||
       !device_json_uint(o,"reportIntervalSeconds",300,&report))return false;
    cfg->version=v;cfg->max_seconds=(uint8_t)max;cfg->cooldown_seconds=cool;cfg->report_seconds=report;
    cJSON *a=item(o,"dryRaw"),*b=item(o,"wetRaw");
    if(a&&b&&(a->type&255)==cJSON_NULL&&(b->type&255)==cJSON_NULL){
        cfg->dry_raw=SOIL_DRY_RAW;cfg->wet_raw=SOIL_WET_RAW;cfg->calibrated=false;
    }else{
        if(!device_json_uint(o,"dryRaw",1023,&dry)||!device_json_uint(o,"wetRaw",1023,&wet))return false;
        cfg->dry_raw=(uint16_t)dry;cfg->wet_raw=(uint16_t)wet;cfg->calibrated=true;
    }
    const char *mode=device_json_string(o,"powerMode");
    if(!mode || !strcmp(mode,"smart"))*power_mode=DEVICE_POWER_SMART;
    else if(!strcmp(mode,"normal"))*power_mode=DEVICE_POWER_NORMAL;
    else if(!strcmp(mode,"super"))*power_mode=DEVICE_POWER_SUPER;
    else return false;
    *schedule=soil_schedule_default();
    cJSON *window=item(o,"wateringSchedule");
    if(window){
        uint32_t a,b,c,d;
        bool enabled;
        cJSON *offsetValue=item(window,"utcOffsetMinutes");
        if(!offsetValue || (offsetValue->type&255)!=cJSON_Number ||
           !isfinite(offsetValue->valuedouble) ||
           offsetValue->valuedouble<-720 || offsetValue->valuedouble>840 ||
           floor(offsetValue->valuedouble)!=offsetValue->valuedouble ||
           !device_json_bool(window,"enabled",&enabled) ||
           !device_json_uint(window,"morningStartMinute",1439,&a) ||
           !device_json_uint(window,"morningEndMinute",1439,&b) ||
           !device_json_uint(window,"eveningStartMinute",1439,&c) ||
           !device_json_uint(window,"eveningEndMinute",1439,&d))return false;
        schedule->enabled=enabled;
        schedule->utc_offset_minutes=(int16_t)offsetValue->valuedouble;
        schedule->morning_start=(uint16_t)a;
        schedule->morning_end=(uint16_t)b;
        schedule->evening_start=(uint16_t)c;
        schedule->evening_end=(uint16_t)d;
    }
    return soil_config_valid(cfg) && soil_schedule_valid(schedule);
}
device_result_t device_execute(cJSON *cmd,bool remote,bool *reboot,bool *config_changed)
{
    *reboot=false;*config_changed=false;
    const char *id=device_json_string(cmd,remote?"id":"commandId"),*action=device_json_string(cmd,"action");
    if(!device_id_valid(id)||!action)return DEVICE_INVALID;
    device_result_t prior;if(device_runtime_command_status(id,&prior))return prior;
    cJSON *params=item(cmd,"params");
    if(!strcmp(action,"SET_PUMP")){
        bool enabled,interactive=false;uint32_t sec=0;
        if(!device_json_bool(params,"enabled",&enabled)||(enabled&&!device_json_uint(params,"durationSeconds",30,&sec)))return DEVICE_INVALID;
        if(item(params,"interactive")&&!device_json_bool(params,"interactive",&interactive))return DEVICE_INVALID;
        return device_runtime_pump(id,enabled,sec,interactive);
    }
    if(!strcmp(action,"CONFIG_SYNC")&&remote){
        soil_config_t cfg;memset(&cfg,0,sizeof cfg);
        soil_schedule_t schedule;device_power_mode_t power_mode;
        if(!config_parse(params,&cfg,&schedule,&power_mode))return DEVICE_INVALID;
        device_power_mode_t previous=device_runtime_power_mode();
        if(!device_runtime_set_power_mode(power_mode))return DEVICE_STORAGE;
        device_result_t r=device_runtime_config(id,&cfg,&schedule);
        if(r!=DEVICE_OK && previous!=power_mode)(void)device_runtime_set_power_mode(previous);
        *config_changed=r==DEVICE_OK;return r;
    }
    if(!strcmp(action,"REQUEST_STATE"))return DEVICE_OK;
    if(!strcmp(action,"REBOOT")&&remote){device_runtime_lock(SOIL_LOCK_REBOOT);*reboot=true;return DEVICE_OK;}
    return DEVICE_INVALID;
}
bool device_send_message(device_tls_t *t,const char *type,const char *id,cJSON *payload)
{
    if(!payload)return false;
    unsigned char random[12];char mid[24],utc[32];
    cJSON *o=cJSON_CreateObject();
    if(!o||!device_random(random,sizeof random)||!device_encode64(random,sizeof random,mid,sizeof mid)){cJSON_Delete(o);cJSON_Delete(payload);return false;}
    timestamp(utc);
    cJSON_AddStringToObject(o,"type",type);cJSON_AddStringToObject(o,"messageId",mid);
    cJSON_AddStringToObject(o,"deviceId",id);cJSON_AddStringToObject(o,"timestamp",utc);
    cJSON_AddItemToObject(o,"payload",payload);
    char *json=cJSON_PrintUnformatted(o);cJSON_Delete(o);if(!json)return false;
    bool ok=device_ws_send(t,json);free(json);return ok;
}
bool device_send_state(device_tls_t *t,const char *id){return device_send_message(t,"STATE_REPORT",id,device_state_json(id,true));}
bool device_send_hello(device_tls_t *t,const char *id)
{
    cJSON *o=cJSON_CreateObject(),*state=device_state_json(id,true);
    if(!o||!state){cJSON_Delete(o);cJSON_Delete(state);return false;}
    cJSON_AddStringToObject(o,"firmwareVersion",FW_VERSION);cJSON_AddItemToObject(o,"state",state);
    return device_send_message(t,"HELLO",id,o);
}
static bool result_message(device_tls_t *t,const char *type,const char *device,const char *cmd,const char *status,const char *error)
{
    cJSON *o=cJSON_CreateObject();if(!o)return false;
    cJSON_AddStringToObject(o,"commandId",cmd);cJSON_AddStringToObject(o,"status",status);
    if(error)cJSON_AddStringToObject(o,"errorCode",error);
    return device_send_message(t,type,device,o);
}
bool device_cloud_message(device_tls_t *t,const char *id,char *json,bool *reboot,bool *ota_install)
{
    *reboot=false;*ota_install=false;
    cJSON *o=device_json_parse(json);if(!o)return false;
    const char *type=device_json_string(o,"type"),*target=device_json_string(o,"deviceId");
    cJSON *p=item(o,"payload");bool ok=true;
    if(!type||!target||strcmp(target,id)){ok=false;goto done;}
    if(!strcmp(type,"HEARTBEAT_ACK")){ok=device_clock_update(device_json_string(p,"serverTime"));goto done;}
    if(strcmp(type,"COMMAND"))goto done;
    const char *cmd=device_json_string(p,"id"),*dev=device_json_string(p,"deviceId");
    if(!device_id_valid(cmd)||!dev||strcmp(dev,id)){ok=false;goto done;}
    const char *action=device_json_string(p,"action");
    bool fresh=action && !strcmp(action,"OTA_INSTALL") ?
        device_command_fresh_limit(device_json_string(p,"expiresAt"),1200) :
        device_command_fresh(device_json_string(p,"expiresAt"));
    if(!fresh){
        ok=result_message(t,"COMMAND_RESULT",id,cmd,"FAILED","COMMAND_TIMEOUT");goto done;
    }
    if(!result_message(t,"COMMAND_ACK",id,cmd,"ACKNOWLEDGED",NULL)){ok=false;goto done;}
    bool changed=false;device_result_t result;
    if(action && !strcmp(action,"OTA_INSTALL")){
        result=device_ota_available()?DEVICE_OK:DEVICE_INVALID;
        if(result==DEVICE_OK)*ota_install=true;
    }else if(action && !strcmp(action,"TRUST_UPDATE")){
        cJSON *params=item(p,"params");uint32_t version=0;
        const char *pem=device_json_string(params,"caPem");
        result=device_json_uint(params,"version",1000000,&version) &&
            pem && device_trust_update(version,pem,mbedtls_ssl_get_peer_cert(&t->ssl)) ?
            DEVICE_OK : DEVICE_INVALID;
    }else result=device_execute(p,true,reboot,&changed);
    ok=result_message(t,"COMMAND_RESULT",id,cmd,result==DEVICE_OK?"SUCCESS":"FAILED",
                      result==DEVICE_OK?NULL:device_result_code(result));
    if(ok&&changed)ok=device_send_message(t,"CONFIG_REPORT",id,device_config_json(id));
    if(ok)ok=device_send_state(t,id);
done:
    cJSON_Delete(o);return ok;
}
#endif
