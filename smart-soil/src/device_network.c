#include "device_network.h"
#include "esp_system.h"
#include "device_wifi.h"
#include "esp_wifi.h"
#include "esp_err.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#ifndef SMART_SOIL_PROVISIONED
bool device_network_start(void)
{
    return false;
}
#else
#include "device_secrets.h"
#include "device_runtime.h"
#include "device_transport.h"
#include "device_time.h"
#include "device_trust.h"
#include "device_protocol.h"
#include "device_local.h"
#include "device_mdns.h"
#include "device_ota.h"
#include "network_policy.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define AP_TTL_MS 300000U
#define OTA_CHECK_SUCCESS_MS (6U*60U*60U*1000U)
#define OTA_CHECK_BACKOFF_MIN_MS 30000U
#define OTA_CHECK_BACKOFF_MAX_MS 900000U
static bool ap_mode;
static uint32_t ap_started,sta_attempt,last_register,cloud_retry,cloud_wait,heartbeat_at,report_at;
static const char *registration_error;
static mbedtls_net_context listener;
static device_tls_t *cloud;
/* Cloud-only buffer: don't reserve 4 KiB throughout local AP provisioning. */
static char *cloud_rx;
static bool cloud_open,listener_open,network_busy;
static bool last_running,last_healthy,last_cooling;
static uint32_t last_config;
static uint32_t ota_check_at,ota_check_interval,ota_check_failures;

#define NETWORK_DIAG_INTERVAL_MS 30000U
typedef struct {
    uint32_t window_start, cycles, messages, fast_returns, backoffs;
    uint32_t reconnects, read_total_ms, read_max_ms, ps_failures, errors;
} network_diag_t;
static network_diag_t net_diag;

static void delay_ms(unsigned ms){TickType_t t=pdMS_TO_TICKS(ms);vTaskDelay(t?t:1);}
static bool elapsed(uint32_t start,uint32_t ms){return (uint32_t)(device_now_ms()-start)>=ms;}
static unsigned jitter(unsigned upper){unsigned char b[2];return device_random(b,sizeof b)?(((unsigned)b[0]<<8)|b[1])%upper:0;}
static void ota_sched_diag(const char *stage)
{
    printf("OTA SCHED %s: stack_hwm=%u free_heap=%u min_free_heap=%u\r\n",
           stage,(unsigned)uxTaskGetStackHighWaterMark(NULL),
           (unsigned)esp_get_free_heap_size(),(unsigned)esp_get_minimum_free_heap_size());
}
static uint32_t ota_check_backoff(uint32_t failures)
{
    uint32_t shift=failures-1U;if(shift>5U)shift=5U;
    uint32_t base=OTA_CHECK_BACKOFF_MIN_MS<<shift;
    if(base>OTA_CHECK_BACKOFF_MAX_MS)base=OTA_CHECK_BACKOFF_MAX_MS;
    return base+jitter(base/10U);
}
static void network_diag_print(uint32_t now)
{
    uint32_t window=now-net_diag.window_start;
    uint32_t reads=net_diag.cycles?net_diag.read_total_ms/net_diag.cycles:0U;
    printf("NETWORK DIAG: window_ms=%u cycles=%u messages=%u fast_idle=%u backoffs=%u "
           "reconnects=%u read_avg_ms=%u read_max_ms=%u ps_failures=%u errors=%u\r\n",
           (unsigned)window,(unsigned)net_diag.cycles,(unsigned)net_diag.messages,
           (unsigned)net_diag.fast_returns,(unsigned)net_diag.backoffs,
           (unsigned)net_diag.reconnects,(unsigned)reads,(unsigned)net_diag.read_max_ms,
           (unsigned)net_diag.ps_failures,(unsigned)net_diag.errors);
    memset(&net_diag,0,sizeof net_diag);net_diag.window_start=now;
}
/* Only the network task changes power save; never restart Wi-Fi to switch. */
static bool wifi_power_save(bool enabled)
{
    wifi_ps_type_t desired=enabled?WIFI_PS_MIN_MODEM:WIFI_PS_NONE;
    wifi_ps_type_t current;
    if(esp_wifi_get_ps(&current)==ESP_OK&&current==desired)return true;
    esp_err_t rc=esp_wifi_set_ps(desired);
    if(rc!=ESP_OK){net_diag.ps_failures++;printf("WiFi power save %s failed: %s\r\n",enabled?"MODEM":"NONE",esp_err_to_name(rc));}
    else printf("WiFi power save %s: %s\r\n",enabled?"MODEM":"NONE",esp_err_to_name(rc));
    return rc==ESP_OK;
}
static void cloud_close(void)
{
    if(cloud_open)wifi_power_save(false);
    if(cloud){device_tls_close(cloud);free(cloud);cloud=NULL;}
    free(cloud_rx);cloud_rx=NULL;
    cloud_open=false;device_clock_reset();cloud_retry=device_now_ms();
}
static void listener_close(void)
{
    if(listener_open){mbedtls_net_free(&listener);listener_open=false;}
}
static bool listener_start(void)
{
    if(listener_open)return true;
    mbedtls_net_init(&listener);
    if(mbedtls_net_bind(&listener,ap_mode?"192.168.4.1":NULL,"8443",MBEDTLS_NET_PROTO_TCP)!=0||
       mbedtls_net_set_nonblock(&listener)!=0){mbedtls_net_free(&listener);return false;}
    listener_open=true;
    printf("Local HTTPS listening on 8443: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());return true;
}
static bool configure_ap(void)
{
    printf("NETWORK: starting AP provisioning mode, ssid=%s\r\n",DEVICE_AP_SSID);
    if(!device_wifi_start_ap(DEVICE_AP_SSID,DEVICE_AP_PASSWORD)){
        printf("NETWORK: AP provisioning start failed\r\n");
        return false;
    }
    ap_mode=true;ap_started=device_now_ms();
    device_local_reset_session();
    printf("NETWORK: AP provisioning mode active; address=https://192.168.4.1:8443\r\n");
    return true;
}
static bool configure_station(const device_binding_t *b)
{
    sta_attempt=device_now_ms();
    return device_wifi_connect(b->ssid,b->password);
}
static bool provision_ready(void)
{
    unsigned char b[32];
    bool ok=device_id_valid(DEVICE_HARDWARE_ID)&&strlen(DEVICE_HARDWARE_ID)<=40&&
       device_decode64(DEVICE_PUBLIC_KEY,b,32)&&device_decode64(DEVICE_PRIVATE_SEED,b,32)&&
       device_decode64(DEVICE_OWNERSHIP_PROOF,b,32)&&strlen(DEVICE_AP_SSID)>0&&strlen(DEVICE_AP_SSID)<=32&&
       strlen(DEVICE_AP_PASSWORD)>=16&&strlen(DEVICE_AP_PASSWORD)<=63&&DEVICE_CLOUD_HOST[0]&&
       DEVICE_CLOUD_CA_PEM[0]&&DEVICE_LOCAL_CERT[0]&&DEVICE_LOCAL_KEY[0];
    memset(b,0,sizeof b);return ok;
}
static bool register_cloud(const device_binding_t *b)
{
    if(!b->session_id[0]||!b->claim_token[0]){
        printf("REGISTRATION: skipped; session or claim missing\r\n");return false;
    }
    network_busy=true;wifi_power_save(false);
    printf("REGISTRATION: attempt session_prefix=%.*s hardware_id=%s\r\n",
        8,b->session_id,DEVICE_HARDWARE_ID);
    cJSON *body=device_registration_json(b);
    if(!body){registration_error="INVALID_DEVICE_PROOF";printf("REGISTRATION: request build failed\r\n");network_busy=false;return false;}
    char *json=cJSON_PrintUnformatted(body);cJSON_Delete(body);
    char *reply=malloc(HTTP_LIMIT+1);device_tls_t *tls=calloc(1,sizeof *tls);
    if(!json||!reply||!tls){
        free(json);free(reply);free(tls);registration_error="STORAGE_ERROR";network_busy=false;return false;
    }
    device_tls_init(tls);int status=0;
    bool tls_ok=device_tls_cloud(tls);
    bool received=tls_ok&&device_http_register(tls,json,reply,HTTP_LIMIT+1,&status);
    printf("REGISTRATION: transport=%s tls=%s http_status=%d\r\n",
        received?"RESPONSE":"FAILED",tls_ok?"OK":"FAILED",status);
    device_tls_close(tls);free(tls);memset(json,0,strlen(json));free(json);
    bool ok=false;
    if(received&&status==201){
        cJSON *o=device_json_parse(reply);
        cJSON *data=o?cJSON_GetObjectItem(o,"data"):NULL;
        const char *id=device_json_string(data,"deviceId"),*token=device_json_string(data,"deviceToken");
        if(id&&token&&device_runtime_register(id,token)){
            ok=true;registration_error=NULL;
            printf("REGISTRATION: accepted device_prefix=%.*s binding_saved=YES\r\n",8,id);
        }else{
            registration_error="STORAGE_ERROR";
            printf("REGISTRATION: server accepted but local binding save failed\r\n");
        }
        cJSON_Delete(o);
    }else {
        registration_error=!received?"NETWORK_UNREACHABLE":status==410?"SESSION_EXPIRED":
            status==403?"INVALID_DEVICE_PROOF":status==409?"RESOURCE_CONFLICT":"PROVISIONING_FAILED";
        printf("REGISTRATION: rejected error=%s http_status=%d\r\n",registration_error,status);
    }
    memset(reply,0,HTTP_LIMIT+1);free(reply);network_busy=false;return ok;
}
static void retry_cloud(bool increase)
{
    cloud_close();net_diag.reconnects++;
    if(increase){cloud_wait=cloud_wait<1000?1000:cloud_wait>=15000?30000:cloud_wait*2;}
    else cloud_wait=1000;
    cloud_wait+=jitter(250);
}
static bool open_cloud(const device_binding_t *b)
{
    network_busy=true;wifi_power_save(false);
    cloud=calloc(1,sizeof *cloud);if(!cloud){retry_cloud(true);network_busy=false;return false;}
    device_tls_init(cloud);int status=0;
    if(!device_tls_cloud(cloud)||!device_ws_upgrade(cloud,b->device_id,b->device_token,&status)){
        if(status==401){
            printf("Cloud WebSocket rejected credentials: device_prefix=%.*s; binding preserved for diagnosis\r\n",
                8,b->device_id);
        }else if(status>0){
            printf("Cloud WebSocket upgrade rejected: HTTP %d\r\n",status);
        }
        retry_cloud(true);network_busy=false;return false;
    }
    cloud_rx=malloc(HTTP_LIMIT+1);
    if(!cloud_rx){printf("Cloud RX allocation failed: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());retry_cloud(true);network_busy=false;return false;}
    device_tls_timeout(cloud,200);
    if(!device_send_hello(cloud,b->device_id)){retry_cloud(true);network_busy=false;return false;}
    cloud_open=true;cloud_wait=1000;
    device_ota_confirm();
    printf("Cloud WSS connected: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());
    heartbeat_at=report_at=device_now_ms();
    soil_control_t s;device_runtime_snapshot(&s);last_running=s.running;last_healthy=s.healthy;last_config=s.config.version;
    last_cooling=soil_control_cooldown_remaining(&s,device_now_ms())>0;
    network_busy=false;
    return true;
}
/* read_ms and fast_idle classify the read without penalizing normal traffic. */
static bool cloud_step(const device_binding_t *b,char *rx,bool *ota_install,
                       uint32_t *read_ms,bool *fast_idle)
{
    uint32_t read_start=device_now_ms();
    int n=device_ws_read(cloud,rx,HTTP_LIMIT+1);
    *read_ms=(uint32_t)(device_now_ms()-read_start);
    *fast_idle=false;bool reboot=false,sent=false;*ota_install=false;
    if(n<0){net_diag.errors++;printf("Cloud WSS read failed: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());return false;}
    if(n>0){
        net_diag.messages++;
        if(!device_cloud_message(cloud,b->device_id,rx,&reboot,ota_install)){
            net_diag.errors++;printf("Cloud WSS message rejected\r\n");return false;
        }
    }
    if(reboot){device_runtime_lock(SOIL_LOCK_REBOOT);delay_ms(100);esp_restart();return false;}
    if(*ota_install)return true;
    if(!device_clock_fresh()&&elapsed(heartbeat_at,12000U)){
        net_diag.errors++;printf("Cloud heartbeat acknowledgement expired\r\n");return false;
    }
    if(elapsed(heartbeat_at,15000U)){
        heartbeat_at=device_now_ms();sent=true;
        if(!device_send_message(cloud,"HEARTBEAT",b->device_id,cJSON_CreateObject())){net_diag.errors++;return false;}
    }
    soil_control_t s;device_runtime_snapshot(&s);
    bool cooling=soil_control_cooldown_remaining(&s,device_now_ms())>0;
    uint32_t report_ms=network_report_interval_ms(s.config.report_seconds,
        (network_power_mode_t)device_runtime_power_mode(),s.running,s.healthy);
    if(s.running!=last_running||s.healthy!=last_healthy||cooling!=last_cooling||s.config.version!=last_config||elapsed(report_at,report_ms)){
        last_running=s.running;last_healthy=s.healthy;last_cooling=cooling;last_config=s.config.version;report_at=device_now_ms();
        sent=true;
        if(!device_send_state(cloud,b->device_id)){net_diag.errors++;return false;}
    }
    *fast_idle=n==0&&!sent&&*read_ms<NETWORK_FAST_RETURN_MS;
    return true;
}
static bool serve_local(device_binding_t *binding,bool *reconfigure)
{
    if(!listener_open)return false;
    mbedtls_net_context accepted;mbedtls_net_init(&accepted);size_t peer_len=0;
    if(mbedtls_net_accept(&listener,&accepted,NULL,0,&peer_len)!=0){mbedtls_net_free(&accepted);return false;}
    network_busy=true;wifi_power_save(false);
    /* Only one TLS context at a time on this memory-limited MCU. */
    if(cloud_open){printf("Cloud WSS paused for local HTTPS\r\n");retry_cloud(false);}
    int rc=mbedtls_net_set_block(&accepted);
    if(rc!=0){
        printf("Local TCP blocking mode failed: rc=%d\r\n",rc);
        mbedtls_net_free(&accepted);network_busy=false;return true;
    }
    device_tls_t *tls=calloc(1,sizeof *tls);
    if(tls){
        device_tls_init(tls);
        if(device_tls_local(tls,&accepted)){
            bool ok=device_local_handle(tls,ap_mode,registration_error,binding,reconfigure);
            printf("Local HTTP %s: free_heap=%u\r\n",ok?"complete":"failed",(unsigned)esp_get_free_heap_size());
        }
        device_tls_close(tls);free(tls);
    }else printf("Local TLS context allocation failed: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());
    mbedtls_net_free(&accepted);network_busy=false;return true;
}
static void network_task(void *arg)
{
    (void)arg;
    device_binding_t *b=malloc(sizeof *b);
    if(!b){
        printf("NETWORK: binding allocation failed\r\n");
        device_wifi_stop();vTaskDelete(NULL);return;
    }
    if(!provision_ready()){
        printf("NETWORK: static provisioning configuration invalid\r\n");
        memset(b,0,sizeof *b);free(b);device_wifi_stop();vTaskDelete(NULL);return;
    }
    if(!device_runtime_binding(b)){
        printf("NETWORK: runtime binding unavailable (NVS/storage error)\r\n");
        memset(b,0,sizeof *b);free(b);device_wifi_stop();vTaskDelete(NULL);return;
    }
    if(b->revoked){
        printf("NETWORK: device credentials revoked; AP provisioning disabled\r\n");
        memset(b,0,sizeof *b);free(b);device_wifi_stop();vTaskDelete(NULL);return;
    }
    printf("NETWORK: binding=%s saved_wifi=%s\r\n",
        b->device_id[0]?"BOUND":"UNBOUND",b->ssid[0]?"YES":"NO");
    if(!device_wifi_init()){
        printf("NETWORK: Wi-Fi driver initialization failed\r\n");
        memset(b,0,sizeof *b);free(b);device_wifi_stop();vTaskDelete(NULL);return;
    }
    bool ready=b->device_id[0]?device_wifi_start_station():configure_ap();
    printf("NETWORK: initial Wi-Fi mode=%s result=%s\r\n",
        b->device_id[0]?"STA":"AP",ready?"OK":"FAILED");
    /* Wi-Fi must be active before generating the cryptographic boot ID. */
    if(!ready||!device_protocol_init()){
        if(ready)printf("NETWORK: protocol initialization failed\r\n");
        device_wifi_stop();memset(b,0,sizeof *b);free(b);vTaskDelete(NULL);return;
    }
    if(b->device_id[0])configure_station(b);
    last_register=device_now_ms()-5000U;cloud_retry=device_now_ms()-1000U;cloud_wait=1000;
    uint32_t mdns_attempt=device_now_ms()-5000U;
    ota_check_at=device_now_ms()-OTA_CHECK_SUCCESS_MS;
    ota_check_interval=OTA_CHECK_SUCCESS_MS;ota_check_failures=0;
    uint32_t last_network_diag=0;
    uint32_t fast_returns=0;
    net_diag.window_start=device_now_ms();
    for(;;){
        net_diag.cycles++;
        if(elapsed(net_diag.window_start,NETWORK_DIAG_INTERVAL_MS))network_diag_print(device_now_ms());
        if(!device_runtime_binding(b)||b->revoked){
            cloud_close();listener_close();device_mdns_stop();device_wifi_stop();delay_ms(1000);continue;
        }
        bool bound=b->device_id[0]!=0;
        if(ap_mode&&elapsed(ap_started,AP_TTL_MS)){
            listener_close();device_local_reset_session();device_wifi_stop();ap_mode=false;
            printf("Provisioning window expired; reboot to retry\r\n");
            for(;;)delay_ms(1000);
        }
        device_sta_status_t st=device_wifi_status();
        bool online=st==DEVICE_STA_GOT_IP;
        if(elapsed(last_network_diag,10000U)){
            uint32_t now=device_now_ms();
            uint32_t retry_in=cloud_open||elapsed(cloud_retry,cloud_wait)?0U:cloud_wait-(uint32_t)(now-cloud_retry);
            last_network_diag=now;
            printf("NETWORK: loop online=%s bound=%s ap=%s utc_ready=%s cloud=%s retry_in_ms=%u free_heap=%u\r\n",
                online?"YES":"NO",bound?"YES":"NO",ap_mode?"YES":"NO",
                device_time_ready()?"YES":"NO",cloud_open?"YES":"NO",
                (unsigned)retry_in,(unsigned)esp_get_free_heap_size());
        }
        if(!online){
            if(cloud_open){printf("Cloud WSS disconnected: station not ready\r\n");retry_cloud(true);}
            device_mdns_stop();
            if(!ap_mode)listener_close();
            if(b->ssid[0]&&elapsed(sta_attempt,st==DEVICE_STA_CONNECTING?30000U:10000U))configure_station(b);
        }
        if(ap_mode||(bound&&online)){
            (void)listener_start();bool reconfigure=false;
            if(serve_local(b,&reconfigure)&&reconfigure){
                if(device_runtime_binding(b)){
                    registration_error=NULL;configure_station(b);last_register=device_now_ms()-5000U;
                    delay_ms(100);continue;
                }
            }
        }
        if(online)device_time_start();
        if(online&&!device_time_ready()){
            static uint32_t last_time_log;
            if(elapsed(last_time_log,10000U)){
                last_time_log=device_now_ms();
                printf("Cloud TLS waiting for valid SNTP UTC\r\n");
            }
        }else if(online&&!bound&&b->session_id[0]&&elapsed(last_register,5000U)){
            last_register=device_now_ms();
            if(register_cloud(b)){
                listener_close();device_local_reset_session();
                if(!device_wifi_start_station()){device_wifi_stop();printf("STA mode transition failed; rebooting safely\r\n");device_runtime_lock(SOIL_LOCK_REBOOT);esp_restart();}
                ap_mode=false;
                cloud_retry=device_now_ms()-1000U;
                printf("Device registration complete\r\n");
            }
        }else if(online&&bound&&!ap_mode){
            uint32_t ip;
            if(elapsed(mdns_attempt,5000U)){mdns_attempt=device_now_ms();if(device_wifi_ip(&ip))device_mdns_start(ip);}
            device_mdns_poll();
            soil_control_t ota_power;device_runtime_snapshot(&ota_power);
            if(device_time_ready() && !ota_power.running &&
               elapsed(ota_check_at,ota_check_interval)){
                ota_check_at=device_now_ms();
                ota_sched_diag("check_start");
                if(cloud_open)retry_cloud(false); /* Only one TLS connection fits safely in ESP8266 RAM. */
                network_busy=true;wifi_power_save(false);
                device_runtime_lock(SOIL_LOCK_OTA);
                (void)device_ota_check();
                device_runtime_unlock(SOIL_LOCK_OTA);
                network_busy=false;
                ota_check_result_t check=device_ota_last_check();
                if(check==OTA_CHECK_ERROR){
                    ota_check_failures++;
                    ota_check_interval=ota_check_backoff(ota_check_failures);
                    printf("OTA check failed; retry_in_ms=%u failures=%u\r\n",
                           (unsigned)ota_check_interval,(unsigned)ota_check_failures);
                }else{
                    ota_check_failures=0;ota_check_interval=OTA_CHECK_SUCCESS_MS;
                    printf("OTA check %s; next_in_ms=%u\r\n",
                           check==OTA_CHECK_UPDATE?"update available":"no update",
                           (unsigned)ota_check_interval);
                }
            }
            if(!cloud_open&&elapsed(cloud_retry,cloud_wait)){
                printf("Cloud WSS connection attempt: device_prefix=%.*s\r\n",8,b->device_id);
                wifi_power_save(false);
                open_cloud(b);
            }
            if(cloud_open){
                bool ota_install=false,fast_idle=false;uint32_t read_ms=0;
                if(!cloud_step(b,cloud_rx,&ota_install,&read_ms,&fast_idle)){
                    fast_returns=0;retry_cloud(true);
                }else if(ota_install){
                    fast_returns=0;
                    device_runtime_lock(SOIL_LOCK_OTA);
                    retry_cloud(false);
                    network_busy=true;wifi_power_save(false);
                    ota_sched_diag("install_start");
                    (void)device_ota_install();
                    network_busy=false;
                    ota_sched_diag("install_done");
                    /* On failure, unlock so normal operation resumes; on success esp_restart() never returns. */
                    device_runtime_unlock(SOIL_LOCK_OTA);
                }else{
                    net_diag.read_total_ms+=read_ms;
                    if(read_ms>net_diag.read_max_ms)net_diag.read_max_ms=read_ms;
                    if(fast_idle){
                        fast_returns++;net_diag.fast_returns++;
                        if(network_no_progress_backoff_ms(fast_returns)>0)net_diag.backoffs++;
                    }else fast_returns=0;
                }
            }
        }
        if(!cloud_open||!bound||!online)fast_returns=0;
        /* Single power-save policy: always restored after provisioning, TLS
         * handshake, local HTTPS or OTA completes, and during active watering. */
        soil_control_t power_state;device_runtime_snapshot(&power_state);
        bool clock_fresh=device_clock_fresh();
        bool busy=ap_mode||network_busy||!online||power_state.running||!clock_fresh;
        (void)wifi_power_save(network_modem_sleep_allowed((network_power_mode_t)device_runtime_power_mode(),
                                                    clock_fresh,power_state.running,busy));
        bool waiting_backoff=!cloud_open&&bound&&online&&!elapsed(cloud_retry,cloud_wait);
        delay_ms(network_loop_delay_ms(cloud_open,waiting_backoff,fast_returns));
    }
}
bool device_network_start(void)
{
    if(!provision_ready())return false;
    /* TLS certificate parsing and SNTP callbacks share this task. Keep headroom
     * for the SDK mbedTLS SHA-512 path; 6144 bytes trips the stack canary. */
    if(xTaskCreate(network_task,"soil_net",8192,NULL,1,NULL)==pdPASS)return true;
    device_wifi_stop();return false;
}
#endif
