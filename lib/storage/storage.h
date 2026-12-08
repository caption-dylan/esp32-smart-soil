#ifndef SMART_SOIL_STORAGE_H
#define SMART_SOIL_STORAGE_H

#include <stdint.h>

#define DEVICE_ID_CAPACITY 32
#define WIFI_SSID_CAPACITY 33
#define WIFI_PASSWORD_CAPACITY 65
#define LOCAL_CLIENT_CAPACITY 33
#define CLOUD_HOST_CAPACITY 64
#define CLOUD_PATH_CAPACITY 96
#define CLOUD_TOKEN_CAPACITY 64
#define PROVISION_ID_CAPACITY 128
#define PROVISION_TOKEN_CAPACITY 64

typedef struct {
    uint32_t magic;
    uint16_t version;
    uint16_t length;
    uint32_t crc32;
    uint8_t paired;
    uint8_t wifi_configured;
    uint8_t cloud_enabled;
    uint8_t auto_mode;
    uint16_t threshold_raw;
    uint16_t hysteresis_raw;
    uint16_t max_pump_runtime_seconds;
    uint16_t pump_cooldown_seconds;
    uint16_t report_interval_seconds;
    uint16_t cloud_port;
    uint16_t config_version;
    uint16_t dry_raw;
    uint16_t wet_raw;
    char last_command_id[65];
    char last_command_status[16];
    char last_command_error[32];
    char device_id[DEVICE_ID_CAPACITY];
    char ap_ssid[33];
    char ap_password[17];
    char pairing_code[9];
    char wifi_ssid[WIFI_SSID_CAPACITY];
    char wifi_password[WIFI_PASSWORD_CAPACITY];
    char owner_client_id[LOCAL_CLIENT_CAPACITY];
    uint8_t local_token[32];
    char cloud_host[CLOUD_HOST_CAPACITY];
    char cloud_path[CLOUD_PATH_CAPACITY];
    char session_id[PROVISION_ID_CAPACITY];
    char claim_token[PROVISION_TOKEN_CAPACITY];
    char device_token[CLOUD_TOKEN_CAPACITY];
} app_settings_t;

int storage_init(void);
app_settings_t *storage_settings(void);
int storage_save(void);
int storage_reset_network(void);

#endif
