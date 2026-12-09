#include "device_wifi.h"
#include "esp_wifi.h"
#include "tcpip_adapter.h"
#include "esp_event.h"

#include <string.h>
#include <stdlib.h>
#include <stdio.h>

static bool initialized, started;
/* ESP8266 single-core: aligned status word shared by event and network tasks. */
static volatile device_sta_status_t status = DEVICE_STA_IDLE;

static void event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void)arg;
    if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        status = DEVICE_STA_GOT_IP;
    } else if (base == IP_EVENT && id == IP_EVENT_STA_LOST_IP) {
        if (status == DEVICE_STA_GOT_IP) status = DEVICE_STA_CONNECTING;
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_CONNECTED) {
        status = DEVICE_STA_CONNECTING;
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        const wifi_event_sta_disconnected_t *d = data;
        if (status == DEVICE_STA_IDLE) return;
        unsigned reason = d ? d->reason : 0;
        if (reason == WIFI_REASON_ASSOC_LEAVE && status == DEVICE_STA_CONNECTING) return;
        printf("Wi-Fi station disconnected: reason=%u\r\n", reason);
        switch (reason) {
        case WIFI_REASON_AUTH_FAIL:
        case WIFI_REASON_4WAY_HANDSHAKE_TIMEOUT:
        case WIFI_REASON_HANDSHAKE_TIMEOUT:
            status = DEVICE_STA_WRONG_PASSWORD; break;
        case WIFI_REASON_NO_AP_FOUND:
            status = DEVICE_STA_NO_AP; break;
        default:
            status = DEVICE_STA_FAILED; break;
        }
    }
}

bool device_wifi_init(void)
{
    if (initialized) return true;
    tcpip_adapter_init();
    if (esp_event_loop_create_default() != ESP_OK) return false;
    wifi_init_config_t config = WIFI_INIT_CONFIG_DEFAULT();
    if (esp_wifi_init(&config) != ESP_OK ||
        esp_wifi_set_storage(WIFI_STORAGE_RAM) != ESP_OK ||
        esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, event, NULL) != ESP_OK ||
        esp_event_handler_register(IP_EVENT, ESP_EVENT_ANY_ID, event, NULL) != ESP_OK) return false;
    initialized = true;
    return true;
}

bool device_wifi_start_ap(const char *ssid, const char *password)
{
    if (!initialized || started || !ssid || !password ||
        !strlen(ssid) || strlen(ssid)>32 || strlen(password)<16 || strlen(password)>63) return false;
    wifi_config_t cfg = {0};
    memcpy(cfg.ap.ssid, ssid, strlen(ssid)); cfg.ap.ssid_len = strlen(ssid);
    memcpy(cfg.ap.password, password, strlen(password)); cfg.ap.channel = 1;
    cfg.ap.authmode = WIFI_AUTH_WPA2_PSK; cfg.ap.max_connection = 1; cfg.ap.beacon_interval = 100;
    bool ok = esp_wifi_set_mode(WIFI_MODE_APSTA) == ESP_OK &&
        esp_wifi_set_config(WIFI_IF_AP, &cfg) == ESP_OK && esp_wifi_start() == ESP_OK;
    memset(&cfg, 0, sizeof cfg);
    started = ok;
    if (ok) (void)esp_wifi_set_ps(WIFI_PS_NONE);
    return ok;
}

bool device_wifi_start_station(void)
{
    if (!initialized || esp_wifi_set_mode(WIFI_MODE_STA) != ESP_OK) return false;
    if (!started) {
        if (esp_wifi_start() != ESP_OK) return false;
        started = true;
        (void)esp_wifi_set_ps(WIFI_PS_NONE);
    }
    return true;
}

void device_wifi_stop(void)
{
    status = DEVICE_STA_IDLE;
    if (started) { (void)esp_wifi_stop(); started = false; }
}

bool device_wifi_connect(const char *ssid, const char *password)
{
    if (!started || !ssid || !password || strlen(ssid)>32 || strlen(password)>64) return false;
    status = DEVICE_STA_IDLE;
    (void)esp_wifi_disconnect();
    if (!*ssid) return true;
    wifi_config_t cfg = {0};
    memcpy(cfg.sta.ssid, ssid, strlen(ssid)); memcpy(cfg.sta.password, password, strlen(password));
    cfg.sta.threshold.authmode = *password ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
    cfg.sta.pmf_cfg.capable = true;
    bool ok = esp_wifi_set_config(WIFI_IF_STA, &cfg) == ESP_OK;
    memset(&cfg, 0, sizeof cfg);
    if (ok) {
        status = DEVICE_STA_CONNECTING;
        ok = esp_wifi_connect() == ESP_OK;
    }
    if (!ok) status = DEVICE_STA_FAILED;
    return ok;
}

device_sta_status_t device_wifi_status(void) { return (device_sta_status_t)status; }
bool device_wifi_ip(uint32_t *ip)
{
    tcpip_adapter_ip_info_t info;
    if (!ip || device_wifi_status() != DEVICE_STA_GOT_IP ||
        tcpip_adapter_get_ip_info(TCPIP_ADAPTER_IF_STA, &info) != ESP_OK || !info.ip.addr) return false;
    *ip = info.ip.addr; return true;
}
int device_wifi_rssi(void)
{
    wifi_ap_record_t ap;
    return esp_wifi_sta_get_ap_info(&ap) == ESP_OK ? ap.rssi : 0;
}

bool device_wifi_scan(device_wifi_ap_t *items, size_t capacity, unsigned *count)
{
    if (!items || !count || !capacity || capacity > 12 || !started) return false;
    *count = 0;
    wifi_scan_config_t config = {.show_hidden = false, .scan_type = WIFI_SCAN_TYPE_ACTIVE,
        .scan_time.active = {.min = 40, .max = 120}};
    wifi_ap_record_t *records = calloc(capacity, sizeof *records);
    if (!records) return false;
    if (esp_wifi_scan_start(&config, true) != ESP_OK) { free(records); return false; }
    uint16_t n = (uint16_t)capacity;
    esp_err_t result = esp_wifi_scan_get_ap_records(&n, records);
    if (result == ESP_OK) {
        for (unsigned i = 0; i < n; i++) {
            size_t len = strnlen((const char *)records[i].ssid, 32);
            memcpy(items[i].ssid, records[i].ssid, len); items[i].ssid[len] = 0;
            items[i].rssi = records[i].rssi; items[i].channel = records[i].primary;
            items[i].secured = records[i].authmode != WIFI_AUTH_OPEN;
        }
        *count = n;
    }
    free(records);
    return result == ESP_OK;
}
