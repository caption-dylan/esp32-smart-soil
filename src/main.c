#include <stdio.h>
#include "esp_common.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "config.h"
#include "adc.h"
#include "pump.h"

/**
 * 4MB Flash 射频校准扇区
 */
uint32 user_rf_cal_sector_set(void)
{
    return 1024U - 5U;
}

/**
 * 计算相对湿度百分比
 */
static unsigned int soil_moisture(uint16_t raw)
{
    if (raw >= SOIL_DRY_RAW) {
        return 0;
    }

    if (raw <= SOIL_WET_RAW) {
        return 100;
    }

    return (SOIL_DRY_RAW - raw) * 100U /
           (SOIL_DRY_RAW - SOIL_WET_RAW);
}

/**
 * 土壤湿度监测任务
 */
static void soil_task(void *arg)
{
    uint16_t raw = 0;

    while (1)
    {
        if (soil_adc_read(&raw))
        {
            bool requested = raw <= SOIL_PUMP_THRESHOLD;

            pump_set_running(requested);

            printf(
                "soil_raw=%u, moisture=%u%%, "
                "request=%s, pump=%s\r\n",
                (unsigned int)raw,
                soil_moisture(raw),
                requested ? "ON" : "OFF",
                pump_is_running() ? "ON" : "OFF"
            );
        }
        else
        {
            pump_set_running(false);

            printf("soil ADC error, pump=OFF\r\n");
        }

        vTaskDelay(
            SOIL_INTERVAL_MS / portTICK_RATE_MS
        );
    }
}

/**
 * 系统初始化
 */
void user_init(void)
{
    if (!pump_init())
    {
        printf("PUMP INIT FAILED\r\n");
        return;
    }

    printf("\r\n");
    printf("BOOT: ESP8266 SMART SOIL\r\n");
    printf("ADC: 10-bit\r\n");
    printf("PUMP IA: GPIO5\r\n");
    printf("PUMP IB: GPIO4\r\n");
    printf("THRESHOLD: %u\r\n", SOIL_PUMP_THRESHOLD);
    printf("PUMP ENABLED: %d\r\n", PUMP_ENABLED);

    xTaskCreate(
        soil_task,
        "soil_task",
        2048,
        NULL,
        1,
        NULL
    );
}