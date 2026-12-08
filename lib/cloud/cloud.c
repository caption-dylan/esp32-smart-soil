#include "cloud.h"
#include "config.h"
#include "storage.h"
#include "wifi_manager.h"
#include "irrigation.h"
#include "sha256.h"
#include "sha1.h"
#include "jsmn.h"
#include "esp_common.h"
#include "user_interface.h"
#include "espconn.h"
#include "osapi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "lwip/ip_addr.h"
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
#ifndef SMART_SOIL_FIRMWARE_VERSION
#define SMART_SOIL_FIRMWARE_VERSION "0.3.0"
#endif
#if PUMP_ENABLED
#define CLOUD_PUMP_WRITABLE "true"
#define CLOUD_AUTO_WRITABLE "true"
#else
#define CLOUD_PUMP_WRITABLE "false"
#define CLOUD_AUTO_WRITABLE "false"
#endif

#define CLOUD_CA_FLASH_SECTOR 0x3F7U
#define CLOUD_TLS_BUFFER_SIZE 4096U
#define CLOUD_RX_CAPACITY 4096U
#define CLOUD_TX_CAPACITY 1400U
#define CLOUD_JSON_CAPACITY 1100U
#define CLOUD_MAX_FRAME 1024U
#define CLOUD_HEARTBEAT_SECONDS 15U

typedef enum {
    CLOUD_IDLE=0,
    CLOUD_DNS,
    CLOUD_TLS,
    CLOUD_HTTP_REGISTER,
    CLOUD_HTTP_WEBSOCKET,
    CLOUD_WEBSOCKET,
    CLOUD_FAILED
} cloud_phase_t;

static struct espconn cloud_connection;
static esp_tcp cloud_tcp;
static volatile cloud_phase_t cloud_phase=CLOUD_IDLE;
static volatile uint8_t cloud_connected;
static volatile uint8_t cloud_connection_live;
static volatile uint8_t cloud_tx_pending;
static volatile uint8_t cloud_start_requested;
static volatile uint8_t cloud_stop_requested;
static volatile uint8_t cloud_disconnect_pending;
static volatile uint8_t cloud_paused;
static char cloud_rx[CLOUD_RX_CAPACITY];
static size_t cloud_rx_length;
static char cloud_tx[CLOUD_TX_CAPACITY];
typedef struct { uint16_t length; uint8_t opcode; char payload[CLOUD_JSON_CAPACITY]; } cloud_outbound_t;
typedef struct { uint16_t length; char payload[CLOUD_MAX_FRAME+1U]; } cloud_inbound_t;
static QueueHandle_t outbound_queue;
static QueueHandle_t inbound_queue;
static uint8_t tx_completed;
static volatile uint8_t pending_pong;
static volatile uint16_t pending_pong_length;
static char pong_payload[128];
static char frame_buffer[CLOUD_MAX_FRAME+1U];
static char websocket_key[32];
static char websocket_accept[40];
static uint32_t retry_delay_ms=5000U;
static TickType_t retry_at;
static uint32_t last_heartbeat_us;
static uint32_t last_state_us;
static uint32_t state_sequence;
static char boot_id[33];
static int64_t server_epoch_base;
static uint32_t server_uptime_base;
static volatile uint8_t server_time_synced;
static volatile uint8_t tls_ready_pending;
static volatile uint8_t registration_response_pending;
static volatile uint8_t initial_reports_pending;
static char registration_body[1200];
static volatile uint16_t registration_body_length;
static irrigation_command_result_t queued_result;
static uint8_t result_queued;

static void cloud_dns_found(const char *name,ip_addr_t *address,void *arg);
static void cloud_connect_cb(void *arg);
static void cloud_reconnect_cb(void *arg,sint8 error);
static void cloud_disconnect_cb(void *arg);
static void cloud_receive_cb(void *arg,char *data,unsigned short length);
static void cloud_sent_cb(void *arg);
static void cloud_fail(void);

static int copy_json_string(const char *json,const json_token_t *tokens,int count,int object,const char *key,char *out,size_t capacity)
{
    int token=json_object_get(json,tokens,count,object,key);
    return token>=0&&json_token_copy(json,&tokens[token],out,capacity);
}
static int get_json_int(const char *json,const json_token_t *tokens,int count,int object,const char *key,int *value)
{
    int token=json_object_get(json,tokens,count,object,key);
    return token>=0&&json_token_int(json,&tokens[token],value);
}
static int get_json_float(const char *json,const json_token_t *tokens,int count,int object,const char *key,float *value)
{
    int token=json_object_get(json,tokens,count,object,key);
    return token>=0&&json_token_float(json,&tokens[token],value);
}
static int get_json_bool(const char *json,const json_token_t *tokens,int count,int object,const char *key,int *value)
{
    int token=json_object_get(json,tokens,count,object,key);
    return token>=0&&json_token_bool(json,&tokens[token],value);
}
static int parse_server_url(const char *url,char *host,size_t host_capacity,uint16_t *port)
{
    if(!url||strncmp(url,"https://",8)!=0)return 0;
    const char *start=url+8,*end=start;
    while(*end&&*end!='/'&&*end!='?'&&*end!='#')end++;
    if(end==start||(size_t)(end-start)>=host_capacity)return 0;
    if(*end&&strcmp(end,"/")!=0)return 0;
    const char *colon=NULL;for(const char *p=start;p<end;p++)if(*p==':')colon=p;
    size_t host_len=colon?(size_t)(colon-start):(size_t)(end-start);
    if(host_len==0||host_len>=host_capacity)return 0;
    for(size_t i=0;i<host_len;i++){
        char c=start[i];
        if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='.'||c=='-'))return 0;
    }
    memcpy(host,start,host_len);host[host_len]='\0';*port=443;
    if(colon){
        char number[8];size_t n=(size_t)(end-colon-1);if(n==0||n>=sizeof(number))return 0;
        memcpy(number,colon+1,n);number[n]='\0';char *tail=NULL;long value=strtol(number,&tail,10);
        if(!tail||*tail||value<1||value>65535)return 0;*port=(uint16_t)value;
    }
    return 1;
}
static int64_t days_from_civil(int year,unsigned month,unsigned day)
{
    year-=month<=2;
    int era=(year>=0?year:year-399)/400;
    unsigned yoe=(unsigned)(year-era*400);
    int adjusted_month=(int)month+(month>2?-3:9);
    unsigned doy=(unsigned)((153*adjusted_month+2)/5)+(day-1U);
    unsigned doe=yoe*365U+yoe/4U-yoe/100U+doy;
    return (int64_t)era*146097+(int64_t)doe-719468;
}
static int64_t parse_iso_epoch(const char *value)
{
    int y=0,mo=0,d=0,h=0,mi=0,se=0;
    if(!value||sscanf(value,"%4d-%2d-%2dT%2d:%2d:%2d",&y,&mo,&d,&h,&mi,&se)!=6)return -1;
    if(y<2020||mo<1||mo>12||d<1||d>31||h>23||mi>59||se>60)return -1;
    int64_t days=days_from_civil(y,(unsigned)mo,(unsigned)d);
    return days*86400+(int64_t)h*3600+(int64_t)mi*60+se;
}
static void set_server_time(int64_t epoch)
{
    if(epoch<1577836800LL)return;
    server_epoch_base=epoch;server_uptime_base=system_get_time();server_time_synced=1;
}
static int64_t cloud_now_epoch(void)
{
    if(!server_time_synced)return -1;
    uint32_t elapsed=(uint32_t)(system_get_time()-server_uptime_base);
    return server_epoch_base+(int64_t)(elapsed/1000000U);
}
static int valid_command_id(const char *id)
{
    size_t n=strlen(id);if(n<1||n>64)return 0;
    for(size_t i=0;i<n;i++){char c=id[i];if(!((c>='a'&&c<='z')||(c>='A'&&c<='Z')||(c>='0'&&c<='9')||c=='-'||c=='_'))return 0;}
    return 1;
}
static int send_frame(uint8_t opcode,const char *payload,size_t length)
{
    if(!cloud_connection_live||cloud_tx_pending||length>CLOUD_JSON_CAPACITY)return 0;
    uint8_t mask[4];if(os_get_random(mask,sizeof(mask))!=0)return 0;
    size_t header=length<126U?2U:4U;size_t total=header+4U+length;
    if(total>=sizeof(cloud_tx))return 0;
    cloud_tx[0]=(char)(0x80U|(opcode&0x0FU));
    if(length<126U)cloud_tx[1]=(char)(0x80U|(uint8_t)length);
    else{cloud_tx[1]=(char)0xFE;cloud_tx[2]=(char)((length>>8)&0xFFU);cloud_tx[3]=(char)(length&0xFFU);}
    memcpy(cloud_tx+header,mask,4);
    for(size_t i=0;i<length;i++)cloud_tx[header+4U+i]=payload[i]^(char)mask[i&3U];
    if(espconn_secure_send(&cloud_connection,(uint8_t *)cloud_tx,(uint16)total)!=ESPCONN_OK)return 0;
    cloud_tx_pending=1;return 1;
}
static int queue_frame(uint8_t opcode,const char *payload,size_t length)
{
    if(!outbound_queue||length>CLOUD_JSON_CAPACITY)return 0;
    cloud_outbound_t item;memset(&item,0,sizeof(item));item.opcode=opcode;item.length=(uint16_t)length;
    if(length)memcpy(item.payload,payload,length);
    return xQueueSend(outbound_queue,&item,0)==pdTRUE;
}
static int send_message(const char *type,const char *payload)
{
    char id[33],json[CLOUD_JSON_CAPACITY];uint8_t random[16];
    if(os_get_random(random,sizeof(random))!=0)return 0;
    crypto_hex_encode(random,sizeof(random),id);
    int n=snprintf(json,sizeof(json),"{\"type\":\"%s\",\"messageId\":\"%s\",\"deviceId\":\"%s\",\"payload\":%s}",type,id,storage_settings()->device_id,payload?payload:"{}");
    if(n<=0||(size_t)n>=sizeof(json))return 0;
    return queue_frame(0x1,json,(size_t)n);
}
static void send_ack(const char *id,const char *status,const char *error)
{
    char payload[180];if(error)snprintf(payload,sizeof(payload),"{\"commandId\":\"%s\",\"status\":\"%s\",\"errorCode\":\"%s\"}",id,status,error);
    else snprintf(payload,sizeof(payload),"{\"commandId\":\"%s\",\"status\":\"%s\"}",id,status);
    (void)send_message("COMMAND_ACK",payload);
}
static int send_result(const char *id,const char *status,const char *error)
{
    char payload[180];if(error)snprintf(payload,sizeof(payload),"{\"commandId\":\"%s\",\"status\":\"%s\",\"errorCode\":\"%s\"}",id,status,error);
    else snprintf(payload,sizeof(payload),"{\"commandId\":\"%s\",\"status\":\"%s\"}",id,status);
    return send_message("COMMAND_RESULT",payload);
}
static void persist_command_status(const char *id,const char *status,const char *error)
{
    app_settings_t *cfg=storage_settings();
    strncpy(cfg->last_command_id,id,sizeof(cfg->last_command_id)-1);
    strncpy(cfg->last_command_status,status,sizeof(cfg->last_command_status)-1);
    if(error)strncpy(cfg->last_command_error,error,sizeof(cfg->last_command_error)-1);
    else cfg->last_command_error[0]='\0';
    (void)storage_save();
}
static int report_state(const char *message_type)
{
    irrigation_state_t st=irrigation_get_state();wifi_manager_state_t wifi=wifi_manager_get_state();
    state_sequence++;
    char payload[800];
    int n=snprintf(payload,sizeof(payload),
        "{\"firmwareVersion\":\"%s\",\"state\":{\"deviceId\":\"%s\",\"bootId\":\"%s\",\"sequence\":%lu,\"configVersion\":%u,\"wifiRssi\":%d,\"uptimeSeconds\":%lu,\"properties\":{\"soilRaw\":%u,\"soilMoisture\":%u,\"sensorValid\":%s,\"pumpRunning\":%s,\"pumpRequested\":%s,\"pumpEnabled\":%s,\"autoMode\":%s}}}",
        SMART_SOIL_FIRMWARE_VERSION,storage_settings()->device_id,boot_id,(unsigned long)state_sequence,storage_settings()->config_version,
        wifi.rssi,(unsigned long)st.uptime_seconds,st.raw,st.moisture_percent,st.sensor_valid?"true":"false",
        st.pump_running?"true":"false",st.pump_requested?"true":"false",st.pump_enabled?"true":"false",st.auto_mode?"true":"false");
    if(n>0&&(size_t)n<sizeof(payload))return send_message(message_type,payload);
    return 0;
}
static void send_hello(void)
{
    (void)report_state("HELLO");
}
static int send_config_report(void)
{
    irrigation_state_t st=irrigation_get_state();
    uint16_t dry=storage_settings()->dry_raw,wet=storage_settings()->wet_raw;
    uint16_t span=(uint16_t)(dry-wet);if(span<20U)return 0;
    uint32_t threshold_tenths=((uint32_t)(dry-st.threshold_raw)*1000U+span/2U)/span;
    uint32_t hysteresis_tenths=((uint32_t)st.hysteresis_raw*1000U+span/2U)/span;
    char payload[480];
    int n=snprintf(payload,sizeof(payload),
        "{\"deviceId\":\"%s\",\"autoMode\":%s,\"moistureThreshold\":%lu.%lu,\"moistureHysteresis\":%lu.%lu,\"maxPumpDurationSeconds\":%u,\"pumpCooldownSeconds\":%u,\"reportIntervalSeconds\":%u,\"dryRaw\":%u,\"wetRaw\":%u,\"version\":%u}",
        storage_settings()->device_id,st.auto_mode?"true":"false",
        (unsigned long)(threshold_tenths/10U),(unsigned long)(threshold_tenths%10U),
        (unsigned long)(hysteresis_tenths/10U),(unsigned long)(hysteresis_tenths%10U),
        st.max_runtime_seconds,st.cooldown_seconds,storage_settings()->report_interval_seconds,
        dry,wet,storage_settings()->config_version);
    return n>0&&(size_t)n<sizeof(payload)&&send_message("CONFIG_REPORT",payload);
}
static int send_heartbeat(void){return send_message("HEARTBEAT","{}");}
static int send_state_report(void){return report_state("STATE_REPORT");}

static int http_content_length(const char *headers,size_t *length)
{
    const char *p=strstr(headers,"\r\n");if(!p)return 0;p+=2;
    while(*p){const char *end=strstr(p,"\r\n");if(!end)return 0;if(end==p)break;
        if(strncasecmp(p,"Content-Length:",15)==0){char value[12];const char *v=p+15;while(v<end&&*v==' ')v++;size_t n=(size_t)(end-v);if(n==0||n>=sizeof(value))return 0;memcpy(value,v,n);value[n]='\0';char *tail=NULL;unsigned long x=strtoul(value,&tail,10);if(!tail||*tail||x>CLOUD_RX_CAPACITY)return 0;*length=(size_t)x;return 1;}
        p=end+2;
    }
    *length=0;return 1;
}
static int http_header(const char *headers,const char *name,char *out,size_t capacity)
{
    const char *p=strstr(headers,"\r\n");if(!p)return 0;p+=2;size_t nlen=strlen(name);
    while(*p){const char *end=strstr(p,"\r\n");if(!end||end==p)break;
        if((size_t)(end-p)>nlen&&strncasecmp(p,name,nlen)==0&&p[nlen]==':'){const char *v=p+nlen+1;while(v<end&&(*v==' '||*v=='\t'))v++;size_t n=(size_t)(end-v);if(n+1>capacity)return 0;memcpy(out,v,n);out[n]='\0';return 1;}
        p=end+2;
    }
    return 0;
}
static int parse_http_message(size_t *total,int *status,const char **body,size_t *body_length)
{
    char *end=strstr(cloud_rx,"\r\n\r\n");if(!end)return 0;
    char line[64];size_t line_len=0;char *line_end=strstr(cloud_rx,"\r\n");if(!line_end)return 0;
    line_len=(size_t)(line_end-cloud_rx);if(line_len>=sizeof(line))return 0;memcpy(line,cloud_rx,line_len);line[line_len]='\0';
    if(sscanf(line,"HTTP/1.%*d %d",status)!=1)return -1;
    size_t length=0;if(!http_content_length(cloud_rx,&length))return -1;
    size_t header_len=(size_t)(end-cloud_rx)+4U;if(cloud_rx_length<header_len+length)return 0;
    *body=cloud_rx+header_len;*body_length=length;*total=header_len+length;return 1;
}
static void remove_rx_prefix(size_t n)
{
    if(n>=cloud_rx_length){cloud_rx_length=0;cloud_rx[0]='\0';return;}
    memmove(cloud_rx,cloud_rx+n,cloud_rx_length-n);cloud_rx_length-=n;cloud_rx[cloud_rx_length]='\0';
}
static void begin_websocket_handshake(void)
{
    uint8_t random[16],digest[20];char host_header[80];char input[96];
    if(os_get_random(random,sizeof(random))!=0){cloud_phase=CLOUD_FAILED;return;}
    if(!base64_encode(random,sizeof(random),websocket_key,sizeof(websocket_key))){cloud_phase=CLOUD_FAILED;return;}
    snprintf(input,sizeof(input),"%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11",websocket_key);
    sha1_digest((const uint8_t *)input,strlen(input),digest);
    if(!base64_encode(digest,sizeof(digest),websocket_accept,sizeof(websocket_accept))){cloud_phase=CLOUD_FAILED;return;}
    app_settings_t *cfg=storage_settings();
    if(cfg->cloud_port==443)strncpy(host_header,cfg->cloud_host,sizeof(host_header)-1);
    else snprintf(host_header,sizeof(host_header),"%s:%u",cfg->cloud_host,cfg->cloud_port);
    char request[700];
    int n=snprintf(request,sizeof(request),
        "GET /api/v1/ws/device HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer %s\r\nX-Device-ID: %s\r\n\r\n",
        host_header,websocket_key,cfg->device_token,cfg->device_id);
    if(n<=0||(size_t)n>=sizeof(request)||cloud_tx_pending){cloud_phase=CLOUD_FAILED;return;}
    if(espconn_secure_send(&cloud_connection,(uint8_t *)request,(uint16)n)!=ESPCONN_OK){cloud_phase=CLOUD_FAILED;return;}
    cloud_tx_pending=1;cloud_phase=CLOUD_HTTP_WEBSOCKET;
}
static void send_registration(void)
{
    app_settings_t *cfg=storage_settings();uint8_t key[32],mac[32];
    if(!crypto_hex_decode(SMART_SOIL_DEVICE_SECRET_HEX,key,sizeof(key))){cloud_phase=CLOUD_FAILED;return;}
    char proof_message[420];
    int m=snprintf(proof_message,sizeof(proof_message),"smart-home/device/v1\n%s\n%s\n%s",cfg->device_id,cfg->session_id,cfg->claim_token);
    if(m<=0||(size_t)m>=sizeof(proof_message)){cloud_phase=CLOUD_FAILED;return;}
    hmac_sha256(key,sizeof(key),(const uint8_t *)proof_message,(size_t)m,mac);
    char proof[65];crypto_hex_encode(mac,sizeof(mac),proof);
    char body[1000];
    int b=snprintf(body,sizeof(body),
        "{\"hardwareId\":\"%s\",\"model\":\"NodeMCU V2 ESP8266\",\"type\":\"SMART_IRRIGATION\",\"firmwareVersion\":\"%s\",\"protocolVersion\":1,\"sessionId\":\"%s\",\"claimToken\":\"%s\",\"registrationProof\":\"%s\",\"capabilities\":[{\"key\":\"pump\",\"type\":\"Boolean\",\"readable\":true,\"writable\":%s},{\"key\":\"soilMoisture\",\"type\":\"Percentage\",\"readable\":true,\"writable\":false,\"unit\":\"%%\"},{\"key\":\"autoMode\",\"type\":\"Boolean\",\"readable\":true,\"writable\":%s},{\"key\":\"moistureThreshold\",\"type\":\"Percentage\",\"readable\":true,\"writable\":true,\"unit\":\"%%\"}]}",
        cfg->device_id,SMART_SOIL_FIRMWARE_VERSION,cfg->session_id,cfg->claim_token,proof,CLOUD_PUMP_WRITABLE,CLOUD_AUTO_WRITABLE);
    if(b<=0||(size_t)b>=sizeof(body)){cloud_phase=CLOUD_FAILED;return;}
    char host_header[80];if(cfg->cloud_port==443)strncpy(host_header,cfg->cloud_host,sizeof(host_header)-1);else snprintf(host_header,sizeof(host_header),"%s:%u",cfg->cloud_host,cfg->cloud_port);
    int n=snprintf(cloud_tx,sizeof(cloud_tx),
        "POST /api/v1/devices/register HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: keep-alive\r\n\r\n%s",
        host_header,b,body);
    if(n<=0||(size_t)n>=sizeof(cloud_tx)||cloud_tx_pending){cloud_phase=CLOUD_FAILED;return;}
    if(espconn_secure_send(&cloud_connection,(uint8_t *)cloud_tx,(uint16)n)!=ESPCONN_OK){cloud_phase=CLOUD_FAILED;return;}
    cloud_tx_pending=1;cloud_phase=CLOUD_HTTP_REGISTER;
}
static void handle_registration_response(const char *body,size_t length)
{
    char json[1200];if(length>=sizeof(json)){cloud_fail();return;}
    memcpy(json,body,length);json[length]='\0';json_token_t tokens[64];int count=json_parse(json,tokens,64);
    if(count<1){cloud_fail();return;}
    int data=json_object_get(json,tokens,count,0,"data");
    char device_id[DEVICE_ID_CAPACITY],device_token[CLOUD_TOKEN_CAPACITY],ws_url[160];
    if(data<0||!copy_json_string(json,tokens,count,data,"deviceId",device_id,sizeof(device_id))||
       !copy_json_string(json,tokens,count,data,"deviceToken",device_token,sizeof(device_token))||
       !copy_json_string(json,tokens,count,data,"wsUrl",ws_url,sizeof(ws_url))){cloud_fail();return;}
    app_settings_t *cfg=storage_settings();
    strncpy(cfg->device_id,device_id,sizeof(cfg->device_id)-1);
    strncpy(cfg->device_token,device_token,sizeof(cfg->device_token)-1);
    cfg->session_id[0]='\0';cfg->claim_token[0]='\0';cfg->cloud_enabled=1;
    if(!storage_save()){cloud_fail();return;}
    int stamp=json_object_get(json,tokens,count,0,"timestamp");
    if(stamp>=0){char timestamp[40];if(json_token_copy(json,&tokens[stamp],timestamp,sizeof(timestamp)))set_server_time(parse_iso_epoch(timestamp));}
    begin_websocket_handshake();
}
static void handle_websocket_upgrade(const char *headers)
{
    char value[64],date[64];
    if(!http_header(headers,"Sec-WebSocket-Accept",value,sizeof(value))||strcmp(value,websocket_accept)!=0){cloud_fail();return;}
    if(http_header(headers,"Date",date,sizeof(date))){
        static const char *months[]={"Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"};
        char weekday[4],month_name[4],zone[4];int day=0,year=0,hour=0,minute=0,second=0,month=0;
        if(sscanf(date,"%3s, %d %3s %d %d:%d:%d %3s",weekday,&day,month_name,&year,&hour,&minute,&second,zone)==8){
            for(int i=0;i<12;i++)if(strncmp(month_name,months[i],3)==0)month=i+1;
            if(month)set_server_time(days_from_civil(year,(unsigned)month,(unsigned)day)*86400+(int64_t)hour*3600+minute*60+second);
        }
    }
    cloud_phase=CLOUD_WEBSOCKET;cloud_connected=1;retry_delay_ms=5000U;last_heartbeat_us=0;last_state_us=0;
    send_hello();(void)send_config_report();(void)send_heartbeat();
    last_heartbeat_us=system_get_time();
}
static void process_command(const char *json,const json_token_t *tokens,int count,int payload)
{
    char command_id[65],action[32];int params=json_object_get(json,tokens,count,payload,"params");
    if(!copy_json_string(json,tokens,count,payload,"id",command_id,sizeof(command_id))||
       !copy_json_string(json,tokens,count,payload,"action",action,sizeof(action))||!valid_command_id(command_id))return;
    app_settings_t *cfg=storage_settings();
    if(strcmp(cfg->last_command_id,command_id)==0){
        if(strcmp(cfg->last_command_status,"EXECUTING")==0)send_ack(command_id,"EXECUTING",NULL);
        else send_result(command_id,cfg->last_command_status[0]?cfg->last_command_status:"FAILED",cfg->last_command_error[0]?cfg->last_command_error:NULL);
        return;
    }
    char expiry_text[40];int64_t expiry=-1;
    if(copy_json_string(json,tokens,count,payload,"expiresAt",expiry_text,sizeof(expiry_text)))expiry=parse_iso_epoch(expiry_text);
    int64_t server_now=cloud_now_epoch();
    if(server_now<0||expiry<0||server_now>=expiry){persist_command_status(command_id,"FAILED","COMMAND_EXPIRED");send_ack(command_id,"FAILED",server_now<0?"CLOCK_UNSYNCED":"COMMAND_EXPIRED");return;}
    persist_command_status(command_id,"EXECUTING",NULL);
    if(strcmp(action,"SET_PUMP")==0){
        int enabled=0,duration=0;
        if(params<0||!get_json_bool(json,tokens,count,params,"enabled",&enabled)){
            persist_command_status(command_id,"FAILED","INVALID_ARGUMENT");send_ack(command_id,"FAILED","INVALID_ARGUMENT");return;
        }
        if(enabled&&!get_json_int(json,tokens,count,params,"durationSeconds",&duration)){
            persist_command_status(command_id,"FAILED","INVALID_ARGUMENT");send_ack(command_id,"FAILED","INVALID_ARGUMENT");return;
        }
        irrigation_result_t result=irrigation_set_pump(enabled,(uint16_t)duration,command_id);
        if(result!=IRRIGATION_OK){
            const char *error=result==IRRIGATION_PUMP_DISABLED?"PUMP_DISABLED":result==IRRIGATION_SENSOR_INVALID?"SENSOR_UNAVAILABLE":result==IRRIGATION_DURATION_INVALID?"SAFETY_LIMIT_REACHED":"PUMP_COOLDOWN";
            persist_command_status(command_id,"FAILED",error);send_ack(command_id,"FAILED",error);return;
        }
        send_ack(command_id,"ACKNOWLEDGED",NULL);
        if(!enabled){persist_command_status(command_id,"SUCCESS",NULL);send_result(command_id,"SUCCESS",NULL);}
        return;
    }
    if(strcmp(action,"REQUEST_STATE")==0){
        send_ack(command_id,"ACKNOWLEDGED",NULL);send_state_report();persist_command_status(command_id,"SUCCESS",NULL);send_result(command_id,"SUCCESS",NULL);return;
    }
    if(strcmp(action,"CONFIG_SYNC")==0){
        int config=json_object_get(json,tokens,count,params,"config"),expected=0,version=0;
        float threshold=0,hysteresis=0;int dry=SOIL_DRY_RAW,wet=SOIL_WET_RAW,max_runtime=0,cooldown=0,report=0,auto_mode=0;
        if(params<0||config<0||!get_json_int(json,tokens,count,params,"expectedVersion",&expected)||
           !get_json_int(json,tokens,count,config,"version",&version)||
           !get_json_float(json,tokens,count,config,"moistureThreshold",&threshold)||
           !get_json_float(json,tokens,count,config,"moistureHysteresis",&hysteresis)||
           !get_json_int(json,tokens,count,config,"dryRaw",&dry)||!get_json_int(json,tokens,count,config,"wetRaw",&wet)||
           !get_json_int(json,tokens,count,config,"maxPumpDurationSeconds",&max_runtime)||
           !get_json_int(json,tokens,count,config,"pumpCooldownSeconds",&cooldown)||
           !get_json_int(json,tokens,count,config,"reportIntervalSeconds",&report)||
           !get_json_bool(json,tokens,count,config,"autoMode",&auto_mode)){
            persist_command_status(command_id,"FAILED","INVALID_CONFIG");send_ack(command_id,"FAILED","INVALID_CONFIG");return;
        }
        if(expected!=(int)cfg->config_version||version!=expected+1||dry<=wet||dry>1023||wet<0||
           threshold<0||threshold>95||hysteresis<0||hysteresis>threshold||
           max_runtime<1||max_runtime>30||cooldown<30||cooldown>3600||report<2||report>300||
           (auto_mode&&hysteresis<=0)){
            persist_command_status(command_id,"FAILED","CONFIG_VERSION_OR_SAFETY");send_ack(command_id,"FAILED","CONFIG_VERSION_OR_SAFETY");return;
        }
        int span=dry-wet;
        int threshold_raw=dry-(int)((threshold*(float)span/100.0f)+0.5f);
        int hysteresis_raw=(int)((hysteresis*(float)span/100.0f)+0.5f);
        if(threshold_raw<0||threshold_raw>1023||hysteresis_raw<0||threshold_raw+hysteresis_raw>dry){
            persist_command_status(command_id,"FAILED","CONFIG_RANGE");send_ack(command_id,"FAILED","CONFIG_RANGE");return;
        }
        if(auto_mode&&(!PUMP_ENABLED||!irrigation_get_state().sensor_valid)){
            persist_command_status(command_id,"FAILED",!PUMP_ENABLED?"PUMP_DISABLED":"SENSOR_UNAVAILABLE");
            send_ack(command_id,"FAILED",!PUMP_ENABLED?"PUMP_DISABLED":"SENSOR_UNAVAILABLE");return;
        }
        irrigation_result_t result=irrigation_set_config((uint16_t)dry,(uint16_t)wet,(uint16_t)threshold_raw,(uint16_t)hysteresis_raw,(uint16_t)max_runtime,(uint16_t)cooldown,(uint16_t)report);
        if(result!=IRRIGATION_OK){persist_command_status(command_id,"FAILED","CONFIG_STORAGE_ERROR");send_ack(command_id,"FAILED","CONFIG_STORAGE_ERROR");return;}
        if(irrigation_set_auto(auto_mode)!=IRRIGATION_OK&&auto_mode){
            persist_command_status(command_id,"FAILED","PUMP_DISABLED_OR_SENSOR_INVALID");send_ack(command_id,"FAILED","PUMP_DISABLED_OR_SENSOR_INVALID");return;
        }
        cfg->config_version=(uint16_t)version;
        if(!storage_save()){persist_command_status(command_id,"FAILED","CONFIG_STORAGE_ERROR");send_ack(command_id,"FAILED","CONFIG_STORAGE_ERROR");return;}
        send_ack(command_id,"ACKNOWLEDGED",NULL);send_config_report();send_state_report();
        persist_command_status(command_id,"SUCCESS",NULL);send_result(command_id,"SUCCESS",NULL);return;
    }
    persist_command_status(command_id,"FAILED","UNSUPPORTED_COMMAND");send_ack(command_id,"FAILED","UNSUPPORTED_COMMAND");
}
static void process_ws_message(const char *payload,size_t length)
{
    char json[CLOUD_MAX_FRAME+1U];if(length>=sizeof(json))return;
    memcpy(json,payload,length);json[length]='\0';json_token_t tokens[96];int count=json_parse(json,tokens,96);if(count<1)return;
    char type[32];if(!copy_json_string(json,tokens,count,0,"type",type,sizeof(type)))return;
    int data=json_object_get(json,tokens,count,0,"payload");
    if(strcmp(type,"HEARTBEAT_ACK")==0){
        char server_time[40];if(data>=0&&copy_json_string(json,tokens,count,data,"serverTime",server_time,sizeof(server_time)))set_server_time(parse_iso_epoch(server_time));
    }else if(strcmp(type,"COMMAND")==0&&data>=0){
        process_command(json,tokens,count,data);
    }else if(strcmp(type,"ERROR")==0){
        printf("Cloud protocol error: %s\r\n",payload);
    }else if(strcmp(type,"PING")==0){
        (void)send_message("HEARTBEAT","{}");
    }
}
static void process_ws_frames(void)
{
    while(cloud_rx_length>=2U){
        uint8_t first=(uint8_t)cloud_rx[0],second=(uint8_t)cloud_rx[1];
        uint8_t opcode=first&0x0FU;size_t length=second&0x7FU;size_t offset=2U;
        if(length==126U){if(cloud_rx_length<4U)return;length=((size_t)(uint8_t)cloud_rx[2]<<8)|(uint8_t)cloud_rx[3];offset=4U;}
        else if(length==127U){cloud_fail();return;}
        uint8_t mask[4]={0};int masked=(second&0x80U)!=0;
        if(masked){if(cloud_rx_length<offset+4U)return;memcpy(mask,cloud_rx+offset,4);offset+=4U;}
        if(length>CLOUD_MAX_FRAME){cloud_fail();return;}
        if(cloud_rx_length<offset+length)return;
        for(size_t i=0;i<length;i++)frame_buffer[i]=cloud_rx[offset+i]^(masked?mask[i&3U]:0);
        frame_buffer[length]='\0';
        if(opcode==0x1U){
            cloud_inbound_t item;item.length=(uint16_t)length;memcpy(item.payload,frame_buffer,length+1U);
            if(!inbound_queue||xQueueSend(inbound_queue,&item,0)!=pdTRUE){cloud_fail();return;}
        }else if(opcode==0x8U){cloud_fail();return;}
        else if(opcode==0x9U){
            if(length>sizeof(pong_payload)){cloud_fail();return;}
            memcpy(pong_payload,frame_buffer,length);pending_pong_length=(uint16_t)length;pending_pong=1;
        }
        remove_rx_prefix(offset+length);
    }
}
static void cloud_receive_cb(void *arg,char *data,unsigned short length)
{
    (void)arg;
    if(cloud_rx_length+length>=sizeof(cloud_rx)){cloud_fail();return;}
    memcpy(cloud_rx+cloud_rx_length,data,length);cloud_rx_length+=length;cloud_rx[cloud_rx_length]='\0';
    if(cloud_phase==CLOUD_HTTP_REGISTER||cloud_phase==CLOUD_HTTP_WEBSOCKET){
        size_t total=0,body_length=0;int status=0;const char *body=NULL;int parsed=parse_http_message(&total,&status,&body,&body_length);
        if(parsed<0){cloud_fail();return;}
        if(parsed==0)return;
        if(cloud_phase==CLOUD_HTTP_REGISTER){
            if(status!=201||body_length>=sizeof(registration_body)){printf("Cloud registration HTTP %d\r\n",status);cloud_fail();return;}
            memcpy(registration_body,body,body_length);registration_body[body_length]='\0';
            registration_body_length=(uint16_t)body_length;registration_response_pending=1;
        }else{
            if(status!=101){printf("Cloud WebSocket upgrade HTTP %d\r\n",status);cloud_phase=CLOUD_FAILED;return;}
            char headers[1200];size_t header_len=total-body_length;if(header_len>=sizeof(headers)){cloud_phase=CLOUD_FAILED;return;}
            memcpy(headers,cloud_rx,header_len);headers[header_len]='\0';
            handle_websocket_upgrade(headers);
        }
        remove_rx_prefix(total);
    }
    if(cloud_phase==CLOUD_WEBSOCKET)process_ws_frames();
}
static void cloud_sent_cb(void *arg){(void)arg;cloud_tx_pending=0;}
static void cloud_connect_cb(void *arg)
{
    (void)arg;cloud_connection_live=1;cloud_tx_pending=0;cloud_rx_length=0;cloud_rx[0]='\0';
    cloud_phase=CLOUD_TLS;tls_ready_pending=1;
}
static void cloud_fail(void)
{
    cloud_connected=0;
    if(cloud_phase==CLOUD_HTTP_REGISTER&&!storage_settings()->device_token[0]){
        app_settings_t *cfg=storage_settings();cfg->cloud_enabled=0;cfg->session_id[0]='\0';cfg->claim_token[0]='\0';(void)storage_save();
        cloud_start_requested=0;
    }
    cloud_phase=CLOUD_FAILED;initial_reports_pending=0;tls_ready_pending=0;registration_response_pending=0;
    if(cloud_connection_live)cloud_disconnect_pending=1;
    cloud_tx_pending=0;
    if(outbound_queue)xQueueReset(outbound_queue);
    if(inbound_queue)xQueueReset(inbound_queue);
    retry_at=xTaskGetTickCount()+pdMS_TO_TICKS(retry_delay_ms);
    if(retry_delay_ms<60000U){retry_delay_ms*=2U;if(retry_delay_ms>60000U)retry_delay_ms=60000U;}
}
static void cloud_reconnect_cb(void *arg,sint8 error)
{
    (void)arg;printf("Cloud TCP reconnect error=%d\r\n",error);cloud_fail();
}
static void cloud_disconnect_cb(void *arg)
{
    (void)arg;cloud_connection_live=0;cloud_disconnect_pending=0;cloud_fail();
}
static void cloud_dns_found(const char *name,ip_addr_t *address,void *arg)
{
    (void)name;(void)arg;
    if(!address){cloud_fail();return;}
    if(cloud_paused||cloud_stop_requested){cloud_phase=CLOUD_IDLE;return;}
    memcpy(cloud_tcp.remote_ip,&address->addr,4);
    cloud_phase=CLOUD_TLS;
    if(espconn_secure_connect(&cloud_connection)!=ESPCONN_OK)cloud_fail();
}
static void start_cloud_connection(void)
{
    app_settings_t *cfg=storage_settings();
    memset(&cloud_connection,0,sizeof(cloud_connection));memset(&cloud_tcp,0,sizeof(cloud_tcp));
    cloud_connection.type=ESPCONN_TCP;cloud_connection.state=ESPCONN_NONE;cloud_connection.proto.tcp=&cloud_tcp;
    cloud_tcp.local_port=espconn_port();cloud_tcp.remote_port=cfg->cloud_port;
    espconn_regist_connectcb(&cloud_connection,cloud_connect_cb);
    espconn_regist_reconcb(&cloud_connection,cloud_reconnect_cb);
    espconn_regist_disconcb(&cloud_connection,cloud_disconnect_cb);
    espconn_regist_recvcb(&cloud_connection,cloud_receive_cb);
    espconn_regist_sentcb(&cloud_connection,cloud_sent_cb);
    if(!espconn_secure_ca_enable(ESPCONN_CLIENT,CLOUD_CA_FLASH_SECTOR)||
       !espconn_secure_set_size(ESPCONN_CLIENT,CLOUD_TLS_BUFFER_SIZE)){cloud_fail();return;}
    ip_addr_t address;cloud_phase=CLOUD_DNS;
    sint8 result=espconn_gethostbyname(&cloud_connection,cfg->cloud_host,&address,cloud_dns_found);
    if(result==ESPCONN_OK){memcpy(cloud_tcp.remote_ip,&address.addr,4);cloud_phase=CLOUD_TLS;if(espconn_secure_connect(&cloud_connection)!=ESPCONN_OK)cloud_fail();}
    else if(result!=ESPCONN_INPROGRESS)cloud_fail();
}
static void poll_command_result(void)
{
    if(!result_queued){
        if(irrigation_pop_command_result(&queued_result))result_queued=1;
    }
    if(result_queued&&cloud_phase==CLOUD_WEBSOCKET){
        const char *status=queued_result.success?"SUCCESS":"FAILED";
        const char *error=queued_result.error_code[0]?queued_result.error_code:NULL;
        persist_command_status(queued_result.command_id,status,error);
        if(send_result(queued_result.command_id,status,error))result_queued=0;
    }
}
int cloud_init(void)
{
    app_settings_t *cfg=storage_settings();
    cloud_phase=CLOUD_IDLE;cloud_connected=0;cloud_paused=0;cloud_start_requested=cfg->cloud_enabled?1U:0U;
    retry_delay_ms=5000U;retry_at=0;cloud_tx_pending=0;
    outbound_queue=xQueueCreate(4,sizeof(cloud_outbound_t));
    inbound_queue=xQueueCreate(2,sizeof(cloud_inbound_t));
    if(!outbound_queue||!inbound_queue)return 0;
    uint8_t random[16];if(os_get_random(random,sizeof(random))==0)crypto_hex_encode(random,sizeof(random),boot_id);
    else snprintf(boot_id,sizeof(boot_id),"boot-%08X",(unsigned)system_get_chip_id());
    if(strcmp(cfg->last_command_status,"EXECUTING")==0){
        strncpy(cfg->last_command_status,"FAILED",sizeof(cfg->last_command_status)-1);
        strncpy(cfg->last_command_error,"DEVICE_RESTARTED",sizeof(cfg->last_command_error)-1);
        (void)storage_save();
    }
    return 1;
}
int cloud_start_provision(const char *server_url,const char *session_id,const char *claim_token)
{
    app_settings_t *cfg=storage_settings();char host[CLOUD_HOST_CAPACITY];uint16_t port;
    if(!parse_server_url(server_url,host,sizeof(host),&port))return 0;
    if(cfg->device_token[0]){
        if(strcmp(cfg->cloud_host,host)!=0||cfg->cloud_port!=port)return 0;
        if(cloud_connected){cloud_paused=0;return 1;}
        cloud_paused=0;cloud_start_requested=1;return 1;
    }
    uint8_t device_secret[32];
    if(strlen(SMART_SOIL_OWNERSHIP_PROOF)!=64U||
       !crypto_hex_decode(SMART_SOIL_DEVICE_SECRET_HEX,device_secret,sizeof(device_secret)))return 0;
    if(!session_id||!claim_token||!valid_command_id(session_id)||!valid_command_id(claim_token)||
       strlen(session_id)>=sizeof(cfg->session_id)||strlen(claim_token)>=sizeof(cfg->claim_token))return 0;
    strncpy(cfg->cloud_host,host,sizeof(cfg->cloud_host)-1);cfg->cloud_port=port;
    strncpy(cfg->cloud_path,"/api/v1/ws/device",sizeof(cfg->cloud_path)-1);
    strncpy(cfg->session_id,session_id,sizeof(cfg->session_id)-1);
    strncpy(cfg->claim_token,claim_token,sizeof(cfg->claim_token)-1);
    cfg->cloud_enabled=1;
    if(!storage_save())return 0;
    cloud_paused=0;cloud_start_requested=1;cloud_phase=CLOUD_IDLE;retry_at=0;return 1;
}
void cloud_stop(void){cloud_paused=1;cloud_stop_requested=1;}
int cloud_is_connected(void){return cloud_connected?1:0;}
void cloud_task(void *arg)
{
    (void)arg;
    for(;;){
        app_settings_t *cfg=storage_settings();
        if(cloud_stop_requested||cloud_disconnect_pending){
            cloud_stop_requested=0;cloud_disconnect_pending=0;
            if(cloud_connection_live)(void)espconn_secure_disconnect(&cloud_connection);
            cloud_connection_live=0;cloud_connected=0;cloud_phase=cloud_paused?CLOUD_IDLE:CLOUD_FAILED;cloud_tx_pending=0;
            tls_ready_pending=0;registration_response_pending=0;initial_reports_pending=0;
            if(outbound_queue)xQueueReset(outbound_queue);
            if(inbound_queue)xQueueReset(inbound_queue);
        }
        if(tls_ready_pending&&cloud_connection_live&&cloud_phase==CLOUD_TLS){
            tls_ready_pending=0;
            if(cfg->device_token[0])begin_websocket_handshake();
            else send_registration();
        }
        if(registration_response_pending&&cloud_phase==CLOUD_HTTP_REGISTER){
            registration_response_pending=0;
            handle_registration_response(registration_body,registration_body_length);
            registration_body_length=0;
        }
        if(cloud_connection_live&&!wifi_manager_get_state().connected)cloud_fail();
        if(cloud_phase==CLOUD_WEBSOCKET){
            cloud_inbound_t incoming;
            if(inbound_queue&&xQueueReceive(inbound_queue,&incoming,0)==pdTRUE)
                process_ws_message(incoming.payload,incoming.length);
            if(pending_pong&&queue_frame(0xAU,pong_payload,pending_pong_length))
                pending_pong=0;
            if(initial_reports_pending){
                if(initial_reports_pending==1){
                    send_hello();initial_reports_pending=2;last_state_us=system_get_time();
                }else if(initial_reports_pending==2){
                    (void)send_config_report();initial_reports_pending=3;
                }else{
                    (void)send_heartbeat();initial_reports_pending=0;last_heartbeat_us=system_get_time();
                }
            }else if(!cloud_paused&&cfg->cloud_enabled&&wifi_manager_get_state().connected){
                uint32_t now_us=system_get_time();
                if(last_heartbeat_us==0||(uint32_t)(now_us-last_heartbeat_us)>=CLOUD_HEARTBEAT_SECONDS*1000000U){
                    if(send_heartbeat())last_heartbeat_us=now_us;
                }
                uint32_t report_ms=(uint32_t)cfg->report_interval_seconds*1000000U;
                if(last_state_us==0||(uint32_t)(now_us-last_state_us)>=report_ms){
                    if(send_state_report())last_state_us=now_us;
                }
                poll_command_result();
            }
            if(!cloud_tx_pending&&outbound_queue){
                cloud_outbound_t outgoing;
                if(xQueueReceive(outbound_queue,&outgoing,0)==pdTRUE){
                    if(!send_frame(outgoing.opcode,outgoing.payload,outgoing.length))cloud_fail();
                }
            }
        }
        if(!cloud_paused&&cfg->cloud_enabled&&wifi_manager_get_state().connected){
            if(cloud_start_requested||((cloud_phase==CLOUD_IDLE||cloud_phase==CLOUD_FAILED)&&
               (int32_t)(xTaskGetTickCount()-retry_at)>=0)){
                cloud_start_requested=0;start_cloud_connection();
            }
        }
        vTaskDelay(100U/portTICK_RATE_MS);
    }
}
