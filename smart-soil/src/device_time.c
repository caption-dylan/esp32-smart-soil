#include "device_time.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_runtime.h"
#include "nvs.h"
#include "esp_sntp.h"
#include "esp_system.h"
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define MIN_UNIX_TIME 1735689600UL /* 2025-01-01 */
#define MAX_UNIX_TIME 2145916800UL /* 2038-01-01; ESP8266 32-bit time_t */
#define TIME_STALE_MS (12U*60U*60U*1000U)
#define WATERING_TIME_STALE_MS (72U*60U*60U*1000U)
#define TRUST_TIME_NAMESPACE "cloudtrust"
static volatile bool synced;
static volatile uint32_t last_sync_ms;
static bool started;
static uint32_t trusted_floor;
static bool floor_loaded;
static bool floor_ok;

static void on_sntp(struct timeval *tv)
{
    if (tv && tv->tv_sec >= (time_t)MIN_UNIX_TIME) {
        last_sync_ms=device_now_ms();
        synced=true;
        device_runtime_notify_control();
        printf("Cloud SNTP synchronized: unix=%lu free_heap=%u\r\n",
            (unsigned long)tv->tv_sec,(unsigned)esp_get_free_heap_size());
    }
}
static void load_floor(void)
{
    if (floor_loaded) return;
    floor_loaded=true;floor_ok=false;
    nvs_handle h;
    esp_err_t opened=nvs_open(TRUST_TIME_NAMESPACE,NVS_READONLY,&h);
    if (opened==ESP_ERR_NVS_NOT_FOUND) {
        floor_ok=true;return;
    }
    if (opened!=ESP_OK) return;
    esp_err_t r=nvs_get_u32(h,"lastutc",&trusted_floor);
    nvs_close(h);
    if (r==ESP_ERR_NVS_NOT_FOUND) { floor_ok=true; trusted_floor=0; }
    else if (r==ESP_OK && trusted_floor>=MIN_UNIX_TIME && trusted_floor<MAX_UNIX_TIME) floor_ok=true;
}
void device_time_start(void)
{
    load_floor();
    if (started || !floor_ok) return;
    sntp_setoperatingmode(SNTP_OPMODE_POLL);
    sntp_setservername(0,"pool.ntp.org");
    sntp_set_sync_mode(SNTP_SYNC_MODE_IMMED);
    sntp_set_sync_interval(3600000);
    sntp_set_time_sync_notification_cb(on_sntp);
    printf("Cloud SNTP starting: server=pool.ntp.org interval_ms=3600000\r\n");
    sntp_init();
    started=true;
    printf("Cloud UTC synchronization started: free_heap=%u\r\n",
        (unsigned)esp_get_free_heap_size());
}
bool device_time_ready(void)
{
    if (!started || !synced || !floor_ok ||
        (uint32_t)(device_now_ms()-last_sync_ms)>TIME_STALE_MS) return false;
    time_t now=time(NULL);
    if (now<(time_t)MIN_UNIX_TIME || (uint64_t)now>=MAX_UNIX_TIME) return false;
    /* Reject clock rollback past the last authenticated server time (24h margin). */
    return (uint64_t)now+86400ULL>=trusted_floor;
}
bool device_time_local_minute(int16_t offset, uint16_t *minute)
{
    if (!minute || !started || !synced || !floor_ok ||
        (uint32_t)(device_now_ms()-last_sync_ms)>WATERING_TIME_STALE_MS ||
        offset < -720 || offset > 840) return false;
    time_t utc=time(NULL);
    if (utc<(time_t)MIN_UNIX_TIME || (uint64_t)utc>=MAX_UNIX_TIME ||
        (uint64_t)utc+86400ULL<trusted_floor) return false;
    /* Positive modulo so negative UTC offsets and midnight work. */
    int64_t local=(int64_t)utc+(int64_t)offset*60;
    int64_t day=local%86400;
    if(day<0) day+=86400;
    *minute=(uint16_t)(day/60);
    return true;
}
void device_time_authenticated(uint64_t seconds)
{
    if (!device_time_ready() || seconds<MIN_UNIX_TIME || seconds>=MAX_UNIX_TIME) return;
    time_t now=time(NULL);
    if (seconds>(uint64_t)now+3600ULL || seconds+3600ULL<(uint64_t)now) return;
    if (seconds<=((uint64_t)trusted_floor+86400ULL)) return; /* Limit NVS wear. */
    nvs_handle h;
    if (nvs_open(TRUST_TIME_NAMESPACE,NVS_READWRITE,&h)!=ESP_OK) return;
    if (nvs_set_u32(h,"lastutc",(uint32_t)seconds)==ESP_OK && nvs_commit(h)==ESP_OK)
        trusted_floor=(uint32_t)seconds;
    nvs_close(h);
}
#endif
