#include "device_wifi.h"
#include "esp_wifi.h"
#include "tcpip_adapter.h"
#include "esp_event.h"
#include "esp_err.h"

#include <string.h>
#include <stdlib.h>
#include <stdio.h>

static bool initialized, started;
/* ESP8266 single-core: aligned status word shared by event and network tasks. */
static volatile device_sta_status_t status = DEVICE_STA_IDLE;

static void event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void)arg;
    if (base == WIFI_EVENT && id == WIFI_EVENT_AP_START) {
        wifi_config_t ap = {0};
        wifi_mode_t mode = WIFI_MODE_NULL;
        tcpip_adapter_ip_info_t info = {0};
        esp_err_t config_result = esp_wifi_get_config(WIFI_IF_AP, &ap);
        esp_err_t mode_result = esp_wifi_get_mode(&mode);
        esp_err_t ip_result = tcpip_adapter_get_ip_info(TCPIP_ADAPTER_IF_AP, &info);
        printf("WiFi AP started: config=%s mode=%s ssid=%.*s channel=%u ip=%u.%u.%u.%u\r\n",
            esp_err_to_name(config_result), esp_err_to_name(mode_result),
            config_result == ESP_OK ? (int)strnlen((const char *)ap.ap.ssid, sizeof ap.ap.ssid) : 0,
            config_result == ESP_OK ? (const char *)ap.ap.ssid : "",
            config_result == ESP_OK ? ap.ap.channel : 0,
            ip_result == ESP_OK ? ip4_addr1(&info.ip) : 0,
            ip_result == ESP_OK ? ip4_addr2(&info.ip) : 0,
            ip_result == ESP_OK ? ip4_addr3(&info.ip) : 0,
            ip_result == ESP_OK ? ip4_addr4(&info.ip) : 0);
        memset(&ap, 0, sizeof ap);
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STOP) {
        printf("WiFi AP stopped\r\n");
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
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
        !strlen(ssid) || strlen(ssid)>32 || strlen(password)<16 || strlen(password)>63) {
        printf("WiFi AP start rejected: initialized=%d started=%d ssid_valid=%d password_valid=%d\r\n",
            initialized, started, ssid && strlen(ssid)>0 && strlen(ssid)<=32,
            password && strlen(password)>=16 && strlen(password)<=63);
        return false;
    }
    wifi_config_t cfg = {0};
    memcpy(cfg.ap.ssid, ssid, strlen(ssid)); cfg.ap.ssid_len = strlen(ssid);
    memcpy(cfg.ap.password, password, strlen(password)); cfg.ap.channel = 1;
    cfg.ap.authmode = WIFI_AUTH_WPA2_PSK; cfg.ap.max_connection = 1; cfg.ap.beacon_interval = 100;

    esp_err_t result = esp_wifi_set_mode(WIFI_MODE_APSTA);
    if (result != ESP_OK) {
        printf("WiFi AP set mode failed: %s\r\n", esp_err_to_name(result));
        memset(&cfg, 0, sizeof cfg); return false;
    }
    result = esp_wifi_set_config(WIFI_IF_AP, &cfg);
    if (result != ESP_OK) {
        printf("WiFi AP set config failed: %s\r\n", esp_err_to_name(result));
        memset(&cfg, 0, sizeof cfg); return false;
    }
    result = esp_wifi_start();
    memset(&cfg, 0, sizeof cfg);
    if (result != ESP_OK) {
        printf("WiFi AP start failed: %s\r\n", esp_err_to_name(result));
        return false;
    }
    started = true;
    result = esp_wifi_set_ps(WIFI_PS_NONE);
    if (result != ESP_OK) printf("WiFi AP disable power save failed: %s\r\n", esp_err_to_name(result));
    printf("WiFi AP start requested: ssid=%s channel=1\r\n", ssid);
    return true;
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
    if (!items || !count || !capacity || capacity > DEVICE_WIFI_SCAN_MAX || !started) {
        printf("WiFi scan rejected: capacity=%u started=%d\\r\\n", (unsigned)capacity, started);
        return false;
    }
    *count = 0;
    wifi_scan_config_t config = {.show_hidden = false, .scan_type = WIFI_SCAN_TYPE_ACTIVE,
        .scan_time.active = {.min = 40, .max = 120}};
    wifi_ap_record_t *records = calloc(capacity, sizeof *records);
    if (!records) return false;
    esp_err_t result = esp_wifi_scan_start(&config, true);
    if (result != ESP_OK) {
        printf("WiFi scan start failed: %s\\r\\n", esp_err_to_name(result));
        free(records); return false;
    }
    uint16_t n = (uint16_t)capacity;
    result = esp_wifi_scan_get_ap_records(&n, records);
    if (result == ESP_OK) {
        /* Keep the strongest networks when the number of nearby APs exceeds the UI limit. */
        for (unsigned i = 0; i < n; i++) {
            for (unsigned j = i + 1; j < n; j++) {
                if (records[j].rssi > records[i].rssi) {
                    wifi_ap_record_t tmp = records[i];
                    records[i] = records[j];
                    records[j] = tmp;
                }
            }
        }
        for (unsigned i = 0; i < n; i++) {
            size_t len = strnlen((const char *)records[i].ssid, 32);
            memcpy(items[i].ssid, records[i].ssid, len); items[i].ssid[len] = 0;
            items[i].rssi = records[i].rssi; items[i].channel = records[i].primary;
            items[i].secured = records[i].authmode != WIFI_AUTH_OPEN;
        }
        *count = n;
    }
    printf("WiFi scan %s: returned=%u capacity=%u\\r\\n",
        result == ESP_OK ? "completed" : esp_err_to_name(result),
        result == ESP_OK ? (unsigned)n : 0U, (unsigned)capacity);
    free(records);
    return result == ESP_OK;
}
