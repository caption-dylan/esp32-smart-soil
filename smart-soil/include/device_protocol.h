#ifndef DEVICE_PROTOCOL_H
#define DEVICE_PROTOCOL_H
#include "device_http.h"
#include "device_runtime.h"
#ifdef SMART_SOIL_PROVISIONED
#include "cJSON.h"
cJSON *device_json_parse(const char *text);
const char *device_json_string(cJSON *obj,const char *key);
bool device_json_uint(cJSON *obj,const char *key,uint32_t max,uint32_t *out);
bool device_json_bool(cJSON *obj,const char *key,bool *out);
bool device_json_copy(cJSON *obj,const char *key,char *dst,size_t cap);
bool device_protocol_init(void);
const char *device_boot_id(void);
void device_clock_reset(void);
bool device_clock_update(const char *utc);
bool device_clock_fresh(void);
bool device_command_fresh(const char *expiry);
bool device_command_fresh_limit(const char *expiry,uint32_t max_seconds);
cJSON *device_state_json(const char *id,bool online);
cJSON *device_config_json(const char *id);
cJSON *device_registration_json(const device_binding_t *binding);
const char *device_result_code(device_result_t r);
device_result_t device_execute(cJSON *cmd,bool remote,bool *reboot,bool *config_changed);
bool device_send_message(device_tls_t *t,const char *type,const char *id,cJSON *payload);
bool device_send_state(device_tls_t *t,const char *id);
bool device_send_hello(device_tls_t *t,const char *id);
bool device_cloud_message(device_tls_t *t,const char *id,char *json,bool *reboot,bool *ota_install);
#endif
#endif
