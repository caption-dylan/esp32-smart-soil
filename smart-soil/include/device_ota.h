#ifndef DEVICE_OTA_H
#define DEVICE_OTA_H
#include "ota_url.h"
bool device_ota_check(void);
bool device_ota_available(void);
const char *device_ota_version(void);
uint32_t device_ota_size(void);
ota_check_result_t device_ota_last_check(void);
bool device_ota_install(void);
void device_ota_boot_guard(void);
bool device_ota_confirm(void);
#endif
