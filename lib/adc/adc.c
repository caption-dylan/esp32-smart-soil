#include "adc.h"
#include "config.h"
#include "esp_common.h"
#include <stddef.h>

/**
 * 连续采集 ADC 并计算平均值
 */
bool soil_adc_read(uint16_t *raw)
{
    if (raw == NULL) {
        return false;
    }

    uint32_t sum = 0;

    for (uint32_t i = 0; i < SOIL_SAMPLE_COUNT; i++)
    {
        uint16_t value = system_adc_read();

        if (value > SOIL_ADC_MAX) {
            return false;
        }

        sum += value;
    }

    *raw = sum / SOIL_SAMPLE_COUNT;

    return true;
}