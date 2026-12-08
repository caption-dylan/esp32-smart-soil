#ifndef SMART_SOIL_IRRIGATION_H
#define SMART_SOIL_IRRIGATION_H

#include <stdint.h>
#include <stdbool.h>

typedef enum {
    IRRIGATION_OK=0,
    IRRIGATION_PUMP_DISABLED,
    IRRIGATION_SENSOR_INVALID,
    IRRIGATION_DURATION_INVALID,
    IRRIGATION_CONFIG_INVALID,
    IRRIGATION_STORAGE_ERROR
} irrigation_result_t;

typedef struct {
    uint16_t raw;
    uint8_t moisture_percent;
    uint8_t sensor_valid;
    uint8_t pump_running;
    uint8_t pump_requested;
    uint8_t auto_mode;
    uint8_t manual_override;
    uint8_t pump_enabled;
    uint16_t threshold_raw;
    uint16_t hysteresis_raw;
    uint16_t max_runtime_seconds;
    uint16_t cooldown_seconds;
    uint32_t uptime_seconds;
} irrigation_state_t;

typedef struct {
    char command_id[65];
    char error_code[32];
    uint8_t success;
} irrigation_command_result_t;

int irrigation_init(void);
int irrigation_start(void);
void irrigation_update_sensor(uint16_t raw,int valid);
irrigation_result_t irrigation_set_pump(int enabled,uint16_t duration_seconds,const char *command_id);
irrigation_result_t irrigation_set_auto(int enabled);
irrigation_result_t irrigation_set_config(uint16_t dry_raw,uint16_t wet_raw,uint16_t threshold_raw,uint16_t hysteresis_raw,uint16_t max_runtime_seconds,uint16_t cooldown_seconds,uint16_t report_interval_seconds);
irrigation_state_t irrigation_get_state(void);
int irrigation_pop_command_result(irrigation_command_result_t *result);
uint8_t irrigation_moisture_percent(uint16_t raw);

#endif
