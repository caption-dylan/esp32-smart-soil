#ifndef SOIL_CONTROL_H
#define SOIL_CONTROL_H
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t version;
    uint16_t dry_raw, wet_raw;
    double threshold, hysteresis;
    uint8_t max_seconds;
    uint32_t cooldown_seconds, report_seconds;
    bool auto_mode, calibrated;
} soil_config_t;

typedef struct {
    soil_config_t config;
    uint32_t started_ms, stopped_ms, duration_ms;
    uint16_t raw;
    double moisture;
    bool healthy, requested, running, manual;
} soil_control_t;

void soil_control_init(soil_control_t *s, uint32_t now);
bool soil_config_valid(const soil_config_t *c);
bool soil_control_configure(soil_control_t *s, const soil_config_t *c, uint32_t now);
void soil_control_sample(soil_control_t *s, bool healthy, uint16_t raw, uint32_t now);
void soil_control_tick(soil_control_t *s, uint32_t now);
bool soil_control_manual(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now);
uint32_t soil_control_cooldown_remaining(const soil_control_t *s, uint32_t now);
void soil_control_stop(soil_control_t *s, uint32_t now);
#endif
