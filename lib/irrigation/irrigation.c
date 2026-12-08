#include "irrigation.h"
#include "config.h"
#include "storage.h"
#include "pump.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include <string.h>

#define SENSOR_STALE_MS 1500U
#define CONTROL_INTERVAL_MS 100U

static SemaphoreHandle_t lock_handle;
static irrigation_state_t state;
static TickType_t last_sensor_tick;
static TickType_t pump_started_tick;
static TickType_t manual_deadline_tick;
static TickType_t cooldown_deadline_tick;
static uint8_t manual_active;
static uint8_t auto_cycle;
static char active_command_id[65];
static irrigation_command_result_t pending_result;
static uint8_t result_pending;

uint8_t irrigation_moisture_percent(uint16_t raw)
{
    uint16_t dry=storage_settings()->dry_raw,wet=storage_settings()->wet_raw;
    if(dry<=wet)return 0;
    if(raw>=dry)return 0;
    if(raw<=wet)return 100;
    return (uint8_t)(((dry-raw)*100U)/(dry-wet));
}
static void set_pump_locked(int running)
{
#if PUMP_ENABLED
    pump_set_running(running!=0);
    state.pump_running=pump_is_running()?1U:0U;
#else
    (void)running;
    pump_set_running(false);
    state.pump_running=0;
#endif
}
static void finish_command_locked(int success,const char *error)
{
    if(active_command_id[0]){
        memset(&pending_result,0,sizeof(pending_result));
        strncpy(pending_result.command_id,active_command_id,sizeof(pending_result.command_id)-1);
        pending_result.success=success?1U:0U;
        if(error)strncpy(pending_result.error_code,error,sizeof(pending_result.error_code)-1);
        result_pending=1;
        active_command_id[0]='\0';
    }
}
static void stop_locked(const char *error)
{
    int was_running=state.pump_running;
    set_pump_locked(0);
    state.pump_requested=0;
    if(was_running||manual_active){
        cooldown_deadline_tick=xTaskGetTickCount()+pdMS_TO_TICKS(storage_settings()->pump_cooldown_seconds*1000U);
    }
    if(manual_active)finish_command_locked(error==NULL,error);
    manual_active=0;
    auto_cycle=0;
}
static void control_task(void *arg)
{
    (void)arg;
    for(;;){
        TickType_t now=xTaskGetTickCount();
        xSemaphoreTake(lock_handle,portMAX_DELAY);
        int stale=!state.sensor_valid||((now-last_sensor_tick)>pdMS_TO_TICKS(SENSOR_STALE_MS));
        if(stale){
            if(state.pump_running||manual_active)stop_locked("SENSOR_UNAVAILABLE");
            state.sensor_valid=0;
        }else if(state.pump_running&&pump_started_tick&&
                 (now-pump_started_tick)>=pdMS_TO_TICKS(state.max_runtime_seconds*1000U)){
            stop_locked("PUMP_TIMEOUT");
        }else if(manual_active&&state.pump_running&&
                 (TickType_t)(now-manual_deadline_tick)<(TickType_t)0x80000000U){
            stop_locked(NULL);
        }else if(!manual_active&&state.auto_mode&&!state.manual_override){
            if(!state.pump_running&&!auto_cycle&&
               (int32_t)(now-cooldown_deadline_tick)>=0&&
               state.raw<=state.threshold_raw){
#if PUMP_ENABLED
                set_pump_locked(1);
                state.pump_requested=1;
                pump_started_tick=now;
                auto_cycle=1;
#else
                state.pump_requested=0;
#endif
            }else if(state.pump_running&&auto_cycle&&
                     state.raw>=(uint16_t)(state.threshold_raw+state.hysteresis_raw)){
                stop_locked(NULL);
            }
        }
        state.uptime_seconds=(uint32_t)(xTaskGetTickCount()*portTICK_RATE_MS/1000U);
        xSemaphoreGive(lock_handle);
        vTaskDelay(CONTROL_INTERVAL_MS/portTICK_RATE_MS);
    }
}
int irrigation_init(void)
{
    app_settings_t *cfg=storage_settings();
    lock_handle=xSemaphoreCreateMutex();
    if(!lock_handle)return 0;
    memset(&state,0,sizeof(state));
    state.threshold_raw=cfg->threshold_raw;
    state.hysteresis_raw=cfg->hysteresis_raw;
    state.max_runtime_seconds=cfg->max_pump_runtime_seconds;
    state.cooldown_seconds=cfg->pump_cooldown_seconds;
    state.auto_mode=cfg->auto_mode;
    state.pump_enabled=PUMP_ENABLED?1U:0U;
    state.sensor_valid=0;
    set_pump_locked(0);
    return 1;
}
int irrigation_start(void)
{
    return xTaskCreate(control_task,"irrigation",1024,NULL,2,NULL)==pdPASS;
}
void irrigation_update_sensor(uint16_t raw,int valid)
{
    if(!lock_handle)return;
    xSemaphoreTake(lock_handle,portMAX_DELAY);
    state.sensor_valid=valid?1U:0U;
    if(valid){state.raw=raw;state.moisture_percent=irrigation_moisture_percent(raw);last_sensor_tick=xTaskGetTickCount();}
    else if(state.pump_running||manual_active)stop_locked("SENSOR_UNAVAILABLE");
    xSemaphoreGive(lock_handle);
}
irrigation_result_t irrigation_set_pump(int enabled,uint16_t duration,const char *command_id)
{
    if(!lock_handle)return IRRIGATION_CONFIG_INVALID;
    xSemaphoreTake(lock_handle,portMAX_DELAY);
    if(!enabled){stop_locked(NULL);state.manual_override=1;xSemaphoreGive(lock_handle);return IRRIGATION_OK;}
#if !PUMP_ENABLED
    xSemaphoreGive(lock_handle);return IRRIGATION_PUMP_DISABLED;
#endif
    if(!state.sensor_valid||((xTaskGetTickCount()-last_sensor_tick)>pdMS_TO_TICKS(SENSOR_STALE_MS))){xSemaphoreGive(lock_handle);return IRRIGATION_SENSOR_INVALID;}
    if(duration<1||duration>state.max_runtime_seconds){xSemaphoreGive(lock_handle);return IRRIGATION_DURATION_INVALID;}
    if((int32_t)(xTaskGetTickCount()-cooldown_deadline_tick)<0){xSemaphoreGive(lock_handle);return IRRIGATION_CONFIG_INVALID;}
    state.manual_override=1;state.pump_requested=1;manual_active=1;auto_cycle=0;
    pump_started_tick=xTaskGetTickCount();manual_deadline_tick=pump_started_tick+pdMS_TO_TICKS(duration*1000U);
    if(command_id)strncpy(active_command_id,command_id,sizeof(active_command_id)-1);
    else active_command_id[0]='\0';
    set_pump_locked(1);
    if(!state.pump_running){finish_command_locked(0,"PUMP_DISABLED");manual_active=0;xSemaphoreGive(lock_handle);return IRRIGATION_PUMP_DISABLED;}
    xSemaphoreGive(lock_handle);return IRRIGATION_OK;
}
irrigation_result_t irrigation_set_auto(int enabled)
{
    if(!lock_handle)return IRRIGATION_CONFIG_INVALID;
    xSemaphoreTake(lock_handle,portMAX_DELAY);
    if(enabled){
#if !PUMP_ENABLED
        xSemaphoreGive(lock_handle);return IRRIGATION_PUMP_DISABLED;
#endif
        if(state.hysteresis_raw==0||storage_settings()->dry_raw<=storage_settings()->wet_raw){xSemaphoreGive(lock_handle);return IRRIGATION_CONFIG_INVALID;}
        if(!state.sensor_valid){xSemaphoreGive(lock_handle);return IRRIGATION_SENSOR_INVALID;}
        state.auto_mode=1;state.manual_override=0;storage_settings()->auto_mode=1;
    }else{
        state.auto_mode=0;state.manual_override=1;storage_settings()->auto_mode=0;stop_locked(NULL);
    }
    int saved=storage_save();
    xSemaphoreGive(lock_handle);
    return saved?IRRIGATION_OK:IRRIGATION_STORAGE_ERROR;
}
irrigation_result_t irrigation_set_config(uint16_t dry,uint16_t wet,uint16_t threshold,uint16_t hysteresis,uint16_t max_runtime,uint16_t cooldown,uint16_t report_interval)
{
    if(dry>SOIL_ADC_MAX||wet>SOIL_ADC_MAX||dry<=wet||dry-wet<20U||threshold>SOIL_ADC_MAX||hysteresis>SOIL_ADC_MAX||max_runtime<1||max_runtime>30||cooldown<30||cooldown>3600||report_interval<2||report_interval>300)return IRRIGATION_CONFIG_INVALID;
    if(threshold<wet||threshold>dry||(uint32_t)threshold+hysteresis>dry)return IRRIGATION_CONFIG_INVALID;
    xSemaphoreTake(lock_handle,portMAX_DELAY);
    state.threshold_raw=threshold;state.hysteresis_raw=hysteresis;state.max_runtime_seconds=max_runtime;state.cooldown_seconds=cooldown;
    app_settings_t *cfg=storage_settings();cfg->dry_raw=dry;cfg->wet_raw=wet;cfg->threshold_raw=threshold;cfg->hysteresis_raw=hysteresis;cfg->max_pump_runtime_seconds=max_runtime;cfg->pump_cooldown_seconds=cooldown;cfg->report_interval_seconds=report_interval;
    int saved=storage_save();
    xSemaphoreGive(lock_handle);
    return saved?IRRIGATION_OK:IRRIGATION_STORAGE_ERROR;
}
irrigation_state_t irrigation_get_state(void)
{
    irrigation_state_t copy;memset(&copy,0,sizeof(copy));
    if(!lock_handle)return copy;
    xSemaphoreTake(lock_handle,portMAX_DELAY);copy=state;xSemaphoreGive(lock_handle);return copy;
}
int irrigation_pop_command_result(irrigation_command_result_t *result)
{
    if(!result||!lock_handle)return 0;
    xSemaphoreTake(lock_handle,portMAX_DELAY);
    int available=result_pending;
    if(available){*result=pending_result;result_pending=0;memset(&pending_result,0,sizeof(pending_result));}
    xSemaphoreGive(lock_handle);return available;
}
