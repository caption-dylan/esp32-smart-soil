#ifndef DEVICE_WIFI_H
#define DEVICE_WIFI_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Maximum nearby 2.4 GHz networks returned to the provisioning UI. */
#define DEVICE_WIFI_SCAN_MAX 32U

typedef enum {
    DEVICE_STA_IDLE, DEVICE_STA_CONNECTING, DEVICE_STA_GOT_IP,
    DEVICE_STA_WRONG_PASSWORD, DEVICE_STA_NO_AP, DEVICE_STA_FAILED
} device_sta_status_t;

typedef struct { char ssid[33]; int rssi, channel; bool secured; } device_wifi_ap_t;

bool device_wifi_init(void);
bool device_wifi_start_ap(const char *ssid, const char *password);
bool device_wifi_start_station(void);
void device_wifi_stop(void);
bool device_wifi_connect(const char *ssid, const char *password);
device_sta_status_t device_wifi_status(void);
bool device_wifi_ip(uint32_t *ip);
int device_wifi_rssi(void);
bool device_wifi_scan(device_wifi_ap_t *items, size_t capacity, unsigned *count);
#endif
