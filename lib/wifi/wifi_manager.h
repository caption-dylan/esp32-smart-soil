#ifndef SMART_SOIL_WIFI_MANAGER_H
#define SMART_SOIL_WIFI_MANAGER_H

#include <stdint.h>
#include <stddef.h>

#define WIFI_SCAN_LIMIT 12

typedef struct {
    char ssid[33];
    int8_t rssi;
    uint8_t channel;
    uint8_t auth_mode;
} wifi_scan_item_t;

typedef struct {
    uint8_t connected;
    uint8_t status;
    char station_ip[16];
    char ap_ssid[33];
    char ap_ip[16];
    int8_t rssi;
} wifi_manager_state_t;

int wifi_manager_init(void);
int wifi_manager_set_credentials(const char *ssid,const char *password);
int wifi_manager_scan_start(void);
int wifi_manager_scan_results(wifi_scan_item_t *items,size_t capacity,size_t *count,int *complete);
wifi_manager_state_t wifi_manager_get_state(void);
int wifi_manager_is_ap_client(const uint8_t remote_ip[4]);

#endif
