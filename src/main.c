#include <stdio.h>
#include "esp_common.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "config.h"
#include "adc.h"
#include "pump.h"
#include "storage.h"
#include "irrigation.h"
#include "wifi_manager.h"
#include "local_api.h"
#include "cloud.h"
#include "button_reset.h"
#include "espconn.h"

/**
 * 4MB Flash 射频校准扇区
 */
uint32 user_rf_cal_sector_set(void)
{
    return 1024U - 5U;
}

/**
 * 土壤湿度采样任务。
 *
 * 传感器数据只进入安全控制器，不在采样任务中直接驱动水泵。
 */
static void soil_task(void *arg)
{
    (void)arg;
    uint16_t raw=0;
    for(;;){
        if(soil_adc_read(&raw)){
            irrigation_update_sensor(raw,1);
            irrigation_state_t state=irrigation_get_state();
            printf("soil_raw=%u, moisture=%u%%, request=%s, pump=%s, auto=%s\r\n",
                (unsigned int)raw,
                (unsigned int)state.moisture_percent,
                state.pump_requested?"ON":"OFF",
                state.pump_running?"ON":"OFF",
                state.auto_mode?"ON":"OFF");
        }else{
            irrigation_update_sensor(0,0);
            printf("soil ADC error, pump forced OFF\r\n");
        }
        vTaskDelay(SOIL_INTERVAL_MS/portTICK_RATE_MS);
    }
}

/**
 * 系统初始化完成后启动网络、配对、本地 API 与云连接。
 */
static void app_start(void)
{
    if(!storage_init()){
        printf("STORAGE INIT FAILED; networking disabled\r\n");
        return;
    }
    if(!pump_init()){
        printf("PUMP INIT FAILED; networking disabled\r\n");
        return;
    }
    if(!irrigation_init()){
        printf("IRRIGATION INIT FAILED; networking disabled\r\n");
        return;
    }


    if(!wifi_manager_init()){
        printf("WIFI INIT FAILED\r\n");
        return;
    }
    if(!local_api_start()){
        printf("LOCAL API INIT FAILED\r\n");
        return;
    }
    if(!cloud_init()){
        printf("CLOUD INIT FAILED\r\n");
        return;
    }
    if(!button_reset_start()){
        printf("RESET BUTTON INIT FAILED\r\n");
    }
    if(!irrigation_start()){
        printf("IRRIGATION TASK START FAILED\r\n");
        return;
    }
    if(xTaskCreate(soil_task,"soil_task",2048,NULL,2,NULL)!=pdPASS){
        printf("SOIL TASK START FAILED\r\n");
        return;
    }
    if(xTaskCreate(cloud_task,"cloud_task",4096,NULL,2,NULL)!=pdPASS){
        printf("CLOUD TASK START FAILED\r\n");
        return;
    }

    app_settings_t *settings=storage_settings();
    printf("\r\n");
    printf("BOOT: SMART SOIL STAGE 3B\r\n");
    printf("DEVICE ID: %s\r\n",settings->device_id);
    printf("FIRMWARE: %s\r\n",SMART_SOIL_FIRMWARE_VERSION);
    printf("SOFTAP SSID: %s\r\n",settings->ap_ssid);
    printf("SOFTAP PASSWORD: %s\r\n",settings->ap_password);
    if(!settings->paired){
        printf("ONE-TIME PAIRING CODE: %s\r\n",settings->pairing_code);
    }
    printf("LOCAL API: http://192.168.4.1/local/v1\r\n");
    printf("PUMP OUTPUT ENABLED: %d\r\n",PUMP_ENABLED);
    printf("AUTO MODE: DISABLED BY DEFAULT\r\n");
    printf("PHYSICAL RESET: hold FLASH/GPIO0 for 8 seconds\r\n");
}

/**
 * ESP8266 RTOS SDK 入口。
 */
static void app_start_task(void *arg)
{
    (void)arg;
    app_start();
    vTaskDelete(NULL);
}

void user_init(void)
{
    espconn_init();
    if(xTaskCreate(app_start_task,"app_start",3072,NULL,2,NULL)!=pdPASS){
        printf("APP START TASK FAILED\\r\\n");
    }
}
