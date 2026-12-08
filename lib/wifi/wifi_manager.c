#include "wifi_manager.h"
#include "storage.h"
#include "esp_common.h"
#include "user_interface.h"
#include "osapi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "lwip/ip_addr.h"
#include <string.h>
#include <stdio.h>

static wifi_scan_item_t scan_items[WIFI_SCAN_LIMIT];
static volatile size_t scan_count;
static volatile int scan_complete=1;
static volatile int scan_running;
static volatile int wifi_started;
static TickType_t retry_at;
static uint32_t retry_delay_ms=5000U;

static void scan_done(void *arg,STATUS status)
{
    scan_count=0;
    if(status==OK){
        scaninfo *info=(scaninfo *)arg;
        struct bss_info *item=(info&&info->pbss)?STAILQ_FIRST(info->pbss):NULL;
        while(item&&scan_count<WIFI_SCAN_LIMIT){
            wifi_scan_item_t *out=&scan_items[scan_count];
            memset(out,0,sizeof(*out));
            size_t n=item->ssid_len>32U?32U:item->ssid_len;
            memcpy(out->ssid,item->ssid,n);
            out->rssi=item->rssi;out->channel=item->channel;out->auth_mode=(uint8_t)item->authmode;
            scan_count++;
            item=STAILQ_NEXT(item,next);
        }
    }
    scan_running=0;
    scan_complete=1;
}
static void wifi_task(void *arg)
{
    (void)arg;
    for(;;){
        app_settings_t *cfg=storage_settings();
        uint8 status=wifi_station_get_connect_status();
        if(cfg->wifi_configured&&status==STATION_GOT_IP){
            retry_delay_ms=5000U;
        }else if(cfg->wifi_configured&&!scan_running&&
                 (int32_t)(xTaskGetTickCount()-retry_at)>=0){
            wifi_station_connect();
            retry_at=xTaskGetTickCount()+pdMS_TO_TICKS(retry_delay_ms);
            if(retry_delay_ms<60000U){retry_delay_ms*=2U;if(retry_delay_ms>60000U)retry_delay_ms=60000U;}
        }
        vTaskDelay(1000U/portTICK_RATE_MS);
    }
}
int wifi_manager_init(void)
{
    app_settings_t *cfg=storage_settings();
    if(!wifi_set_opmode_current(STATIONAP_MODE))return 0;
    struct softap_config ap;memset(&ap,0,sizeof(ap));
    strncpy((char *)ap.ssid,cfg->ap_ssid,sizeof(ap.ssid)-1);
    strncpy((char *)ap.password,cfg->ap_password,sizeof(ap.password)-1);
    ap.ssid_len=(uint8)strlen(cfg->ap_ssid);
    ap.channel=1;ap.authmode=AUTH_WPA2_PSK;ap.ssid_hidden=0;ap.max_connection=2;ap.beacon_interval=100;
    if(!wifi_softap_set_config_current(&ap))return 0;
    wifi_station_set_reconnect_policy(true);
    if(cfg->wifi_configured){
        struct station_config sta;memset(&sta,0,sizeof(sta));
        strncpy((char *)sta.ssid,cfg->wifi_ssid,sizeof(sta.ssid));
        strncpy((char *)sta.password,cfg->wifi_password,sizeof(sta.password));
        sta.bssid_set=0;
        if(!wifi_station_set_config_current(&sta))return 0;
        wifi_station_connect();
    }
    wifi_started=1;
    retry_at=xTaskGetTickCount()+pdMS_TO_TICKS(5000U);
    return xTaskCreate(wifi_task,"wifi_mgr",1024,NULL,1,NULL)==pdPASS;
}
int wifi_manager_set_credentials(const char *ssid,const char *password)
{
    if(!wifi_started||!ssid||!password)return 0;
    size_t ssid_len=strlen(ssid),pass_len=strlen(password);
    if(ssid_len<1||ssid_len>32||pass_len>63||(pass_len>0&&pass_len<8))return 0;
    app_settings_t *cfg=storage_settings();
    memset(cfg->wifi_ssid,0,sizeof(cfg->wifi_ssid));memset(cfg->wifi_password,0,sizeof(cfg->wifi_password));
    memcpy(cfg->wifi_ssid,ssid,ssid_len);memcpy(cfg->wifi_password,password,pass_len);cfg->wifi_configured=1;
    if(!storage_save())return 0;
    struct station_config sta;memset(&sta,0,sizeof(sta));
    memcpy(sta.ssid,ssid,ssid_len);memcpy(sta.password,password,pass_len);sta.bssid_set=0;
    wifi_station_disconnect();
    if(!wifi_station_set_config_current(&sta))return 0;
    retry_delay_ms=5000U;retry_at=xTaskGetTickCount();
    return wifi_station_connect()?1:0;
}
int wifi_manager_scan_start(void)
{
    if(!wifi_started||scan_running)return 0;
    scan_complete=0;scan_count=0;scan_running=1;
    if(!wifi_station_scan(NULL,scan_done)){scan_running=0;scan_complete=1;return 0;}
    return 1;
}
int wifi_manager_scan_results(wifi_scan_item_t *items,size_t capacity,size_t *count,int *complete)
{
    if(!count||!complete)return 0;
    *count=scan_count;*complete=scan_complete;
    size_t n=scan_count<capacity?scan_count:capacity;
    if(items&&n)memcpy(items,scan_items,n*sizeof(*items));
    return 1;
}
wifi_manager_state_t wifi_manager_get_state(void)
{
    wifi_manager_state_t out;memset(&out,0,sizeof(out));
    app_settings_t *cfg=storage_settings();
    strncpy(out.ap_ssid,cfg->ap_ssid,sizeof(out.ap_ssid)-1);
    strcpy(out.ap_ip,"192.168.4.1");
    out.status=wifi_station_get_connect_status();
    out.connected=out.status==STATION_GOT_IP;
    if(out.connected){
        struct ip_info info;
        if(wifi_get_ip_info(STATION_IF,&info)){
            const char *ip=ipaddr_ntoa(&info.ip);
            if(ip)strncpy(out.station_ip,ip,sizeof(out.station_ip)-1);
        }
        out.rssi=wifi_station_get_rssi();
    }
    return out;
}
int wifi_manager_is_ap_client(const uint8_t ip[4])
{
    return ip&&ip[0]==192U&&ip[1]==168U&&ip[2]==4U;
}
