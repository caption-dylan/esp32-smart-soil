#include "cloud.h"
#include "config.h"
#include "storage.h"
#include "wifi_manager.h"
#include "irrigation.h"
#include "sha256.h"
#include "sha1.h"
#include "jsmn.h"
#include "esp_common.h"
#include "espconn.h"
#include "user_interface.h"
#include "osapi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "lwip/ip_addr.h"
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>

#ifndef SMART_SOIL_DEVICE_SECRET_HEX
#define SMART_SOIL_DEVICE_SECRET_HEX ""
#endif
#ifndef SMART_SOIL_FIRMWARE_VERSION
#define SMART_SOIL_FIRMWARE_VERSION "0.3.0"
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
static uint8_t pending_pong;
static uint16_t pending_pong_length;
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
static uint8_t server_time_synced;
static irrigation_command_result_t queued_result;
static uint8_t result_queued;

static void cloud_dns_found(const char *name,ip_addr_t *address,void *arg);
static void cloud_connect_cb(void *arg);
static void cloud_reconnect_cb(void *arg,sint8 error);
static void cloud_disconnect_cb(void *arg);
static void cloud_receive_cb(void *arg,char *data,unsigned short length);
static void cloud_sent_cb(void *arg){(void)arg;cloud_tx_pending=0;tx_completed=1;}
static void cloud_connect_cb(void *arg)
{
    (void)arg;cloud_connection_live=1;cloud_tx_pending=0;cloud_rx_length=0;cloud_rx[0]='\0';
    if(storage_settings()->device_token[0])begin_websocket_handshake();
    else send_registration();
}
static void cloud_fail(void)
{
    cloud_connected=0;cloud_phase=CLOUD_FAILED;
    if(cloud_connection_live)cloud_disconnect_pending=1;
    cloud_tx_pending=0;tx_completed=0;if(outbound_queue)xQueueReset(outbound_queue);if(inbound_queue)xQueueReset(inbound_queue);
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
    retry_delay_ms=5000U;retry_at=0;cloud_tx_pending=0;tx_completed=0;
    outbound_queue=xQueueCreate(4,sizeof(cloud_outbound_t));inbound_queue=xQueueCreate(2,sizeof(cloud_inbound_t));
    if(!outbound_queue||!inbound_queue)return 0;
    uint8_t random[16];if(os_get_random(random,sizeof(random))==0)crypto_hex_encode(random,sizeof(random),boot_id);
    else snprintf(boot_id,sizeof(boot_id),"boot-%08X",(unsigned)system_get_chip_id());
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
    if(!session_id||!claim_token||strlen(session_id)>=sizeof(cfg->session_id)||strlen(claim_token)>=sizeof(cfg->claim_token))return 0;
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
            cloud_connection_live=0;cloud_connected=0;cloud_phase=cloud_paused?CLOUD_IDLE:CLOUD_FAILED;cloud_tx_pending=0;tx_completed=0;
            if(outbound_queue)xQueueReset(outbound_queue);if(inbound_queue)xQueueReset(inbound_queue);
        }
        if(tx_completed)tx_completed=0;
        if(cloud_phase==CLOUD_WEBSOCKET){
            cloud_inbound_t incoming;
            if(inbound_queue&&xQueueReceive(inbound_queue,&incoming,0)==pdTRUE)process_ws_message(incoming.payload,incoming.length);
            if(pending_pong&&queue_frame(0xAU,pong_payload,pending_pong_length))pending_pong=0;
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
            if(cloud_phase==CLOUD_WEBSOCKET){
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
        }
        vTaskDelay(100U/portTICK_RATE_MS);
    }
}
