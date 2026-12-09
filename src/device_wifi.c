#include "device_wifi.h"
#include "esp_wifi.h"
#include "esp_netif.h"
#include "esp_event.h"
#include <stdatomic.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

static esp_netif_t *station;
static bool initialized, started;
static atomic_int status = ATOMIC_VAR_INIT(DEVICE_STA_IDLE);

static void event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void)arg;
    if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        atomic_store(&status, DEVICE_STA_GOT_IP);
    } else if (base == IP_EVENT && id == IP_EVENT_STA_LOST_IP) {
        if (atomic_load(&status) == DEVICE_STA_GOT_IP) atomic_store(&status, DEVICE_STA_CONNECTING);
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_CONNECTED) {
        atomic_store(&status, DEVICE_STA_CONNECTING);
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        const wifi_event_sta_disconnected_t *d = data;
        if (atomic_load(&status) == DEVICE_STA_IDLE) return;
        unsigned reason = d ? d->reason : 0;
        if (reason == WIFI_REASON_ASSOC_LEAVE && atomic_load(&status) == DEVICE_STA_CONNECTING) return;
        printf("Wi-Fi station disconnected: reason=%u\r\n", reason);
        switch (reason) {
        case WIFI_REASON_AUTH_FAIL:
        case WIFI_REASON_4WAY_HANDSHAKE_TIMEOUT:
        case WIFI_REASON_HANDSHAKE_TIMEOUT:
            atomic_store(&status, DEVICE_STA_WRONG_PASSWORD); break;
        case WIFI_REASON_NO_AP_FOUND:
            atomic_store(&status, DEVICE_STA_NO_AP); break;
        default:
            atomic_store(&status, DEVICE_STA_FAILED); break;
        }
    }
}

bool device_wifi_init(void)
{
    if (initialized) return true;
    if (esp_netif_init() != ESP_OK || esp_event_loop_create_default() != ESP_OK) return false;
    station = esp_netif_create_default_wifi_sta();
    if (!station || !esp_netif_create_default_wifi_ap()) return false;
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
    atomic_store(&status, DEVICE_STA_IDLE);
    if (started) { (void)esp_wifi_stop(); started = false; }
}

bool device_wifi_connect(const char *ssid, const char *password)
{
    if (!started || !ssid || !password || strlen(ssid)>32 || strlen(password)>64) return false;
    atomic_store(&status, DEVICE_STA_IDLE);
    (void)esp_wifi_disconnect();
    if (!*ssid) return true;
    wifi_config_t cfg = {0};
    memcpy(cfg.sta.ssid, ssid, strlen(ssid)); memcpy(cfg.sta.password, password, strlen(password));
    cfg.sta.threshold.authmode = *password ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
    cfg.sta.pmf_cfg.capable = true;
    bool ok = esp_wifi_set_config(WIFI_IF_STA, &cfg) == ESP_OK;
    memset(&cfg, 0, sizeof cfg);
    if (ok) {
        atomic_store(&status, DEVICE_STA_CONNECTING);
        ok = esp_wifi_connect() == ESP_OK;
    }
    if (!ok) atomic_store(&status, DEVICE_STA_FAILED);
    return ok;
}

device_sta_status_t device_wifi_status(void) { return (device_sta_status_t)atomic_load(&status); }
bool device_wifi_ip(uint32_t *ip)
{
    esp_netif_ip_info_t info;
    if (!ip || device_wifi_status() != DEVICE_STA_GOT_IP ||
        esp_netif_get_ip_info(station, &info) != ESP_OK || !info.ip.addr) return false;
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
    if (esp_wifi_scan_start(&config, true) != ESP_OK) return false;
    wifi_ap_record_t *records = calloc(capacity, sizeof *records);
    if (!records) { (void)esp_wifi_clear_ap_list(); return false; }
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
    } else (void)esp_wifi_clear_ap_list();
    free(records);
    return result == ESP_OK;
}
