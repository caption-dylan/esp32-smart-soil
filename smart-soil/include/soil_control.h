#ifndef SOIL_CONTROL_H
#define SOIL_CONTROL_H
#include <stdbool.h>
#include <stdint.h>

/* Allowed local-time windows: [start, end), wraps across midnight when start > end.
 * Factory windows exclude midday. Offset from UTC is in minutes; no DST
 * database exists on ESP8266, so the phone can update the stored offset. */
typedef struct {
    uint16_t morning_start, morning_end, evening_start, evening_end;
    int16_t utc_offset_minutes;
    bool enabled;
} soil_schedule_t;

soil_schedule_t soil_schedule_default(void);
bool soil_schedule_valid(const soil_schedule_t *schedule);
bool soil_schedule_allowed(const soil_schedule_t *schedule, uint16_t minute);

typedef struct {
    uint32_t version;
    uint16_t dry_raw, wet_raw;
    double threshold, hysteresis;
    uint8_t max_seconds;
    uint32_t cooldown_seconds, report_seconds;
    bool auto_mode, calibrated;
} soil_config_t;

/* Unified pump stop deadline: configured max_seconds, capped by this hard limit. */
#define SOIL_PUMP_HARD_LIMIT_MS 30000U

/* Single start-prohibition bitmask shared by all start paths. */
#define SOIL_LOCK_NONE    0U
#define SOIL_LOCK_STORAGE 1U
#define SOIL_LOCK_RESET   2U
#define SOIL_LOCK_OTA     4U
#define SOIL_LOCK_REBOOT  8U
#define SOIL_LOCK_GUARD   16U

typedef struct {
    soil_config_t config;
    soil_schedule_t schedule;
    bool schedule_valid, clock_valid;
    uint16_t local_minute;
    uint32_t started_ms, stopped_ms, duration_ms;
    uint32_t deadline_ms;   /* Absolute stop deadline; zero while idle. */
    uint32_t generation;    /* Invalidates stale start/stop callbacks. */
    uint32_t start_lock;    /* Non-zero blocks every pump start. */
    uint16_t raw;
    double moisture;
    bool healthy, requested, running, manual;
} soil_control_t;

void soil_control_init(soil_control_t *s, uint32_t now);
uint32_t soil_control_deadline_ms(const soil_control_t *s);
uint32_t soil_control_generation(const soil_control_t *s);
uint32_t soil_control_start_lock(const soil_control_t *s);
/* Atomically prohibit starts and stop the pump; stop commands stay allowed. */
void soil_control_lock(soil_control_t *s, uint32_t reasons, uint32_t now);
void soil_control_unlock(soil_control_t *s, uint32_t reasons);
bool soil_config_valid(const soil_config_t *c);
bool soil_control_configure(soil_control_t *s, const soil_config_t *c, uint32_t now);
void soil_control_sample(soil_control_t *s, bool healthy, uint16_t raw, uint32_t now);
/* Called with synchronized UTC-derived local minute, before sample/tick. */
void soil_control_set_clock(soil_control_t *s, bool valid, uint16_t minute, uint32_t now);
void soil_control_tick(soil_control_t *s, uint32_t now);
bool soil_control_manual(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now);
bool soil_control_interactive(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now);
uint32_t soil_control_cooldown_remaining(const soil_control_t *s, uint32_t now);
void soil_control_stop(soil_control_t *s, uint32_t now);
#endif
