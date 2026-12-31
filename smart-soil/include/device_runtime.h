#ifndef DEVICE_RUNTIME_H
#define DEVICE_RUNTIME_H
#include "soil_control.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stddef.h>

#define DEVICE_ID_CAP 129
#define DEVICE_TOKEN_CAP 129
#define DEVICE_SESSION_CAP 129
#define DEVICE_RECENT 8

typedef struct {
    char ssid[33], password[65];
    char session_id[DEVICE_SESSION_CAP], claim_token[DEVICE_TOKEN_CAP];
    char device_id[DEVICE_ID_CAP], device_token[DEVICE_TOKEN_CAP], local_token[DEVICE_TOKEN_CAP];
    bool revoked;
} device_binding_t;

typedef enum {
    DEVICE_OK, DEVICE_CONFLICT, DEVICE_SAFETY, DEVICE_STORAGE, DEVICE_INVALID
} device_result_t;

typedef enum { DEVICE_POWER_NORMAL=0, DEVICE_POWER_SMART=1, DEVICE_POWER_SUPER=2 } device_power_mode_t;
device_power_mode_t device_runtime_power_mode(void);
bool device_runtime_set_power_mode(device_power_mode_t mode);
bool device_runtime_init(void);
uint32_t device_now_ms(void);
void device_runtime_sample(void);
void device_runtime_tick(void);
void device_runtime_snapshot(soil_control_t *out);
bool device_runtime_binding(device_binding_t *out);
bool device_runtime_provision(const device_binding_t *next);
bool device_runtime_register(const char *id, const char *token);
bool device_runtime_cancel(void);
void device_runtime_revoke(void);
bool device_runtime_reset(void);
device_result_t device_runtime_pump(const char *id, bool enabled, uint32_t seconds, bool interactive);
device_result_t device_runtime_config(const char *id, const soil_config_t *cfg, const soil_schedule_t *schedule);
bool device_runtime_command_status(const char *id, device_result_t *out);
void device_runtime_stop(void);

/* Control task notification registration; NULL disables wakeups safely. */
#define DEVICE_NOTIFY_WAKE     1U
#define DEVICE_NOTIFY_DEADLINE 2U
#define DEVICE_NOTIFY_BUTTON   4U
void device_runtime_control_attach(TaskHandle_t task);
TaskHandle_t device_runtime_control_task(void);
void device_runtime_notify_control(void);
uint32_t device_runtime_last_wake_ms(void);

/* Unified start prohibition: stop + lock in one protected state transition.
 * Stop commands remain allowed while locked; unlocking never replays starts. */
void device_runtime_lock(uint32_t reasons);
void device_runtime_unlock(uint32_t reasons);
uint32_t device_runtime_start_lock(void);

/* Called by the control task after the hardware deadline notification. */
void device_runtime_deadline_trip(void);
uint32_t device_runtime_max_stop_overrun_ms(void);
uint32_t device_runtime_hardware_trips(void);
#endif
