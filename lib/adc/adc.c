#include "adc.h"
#include "config.h"
#include "driver/adc.h"
#include <stddef.h>

bool soil_adc_read(uint16_t *raw)
{
    static bool initialized;
    if (!raw) return false;
    if (!initialized) {
        adc_config_t config = {.mode = ADC_READ_TOUT_MODE, .clk_div = 8};
        if (adc_init(&config) != ESP_OK) return false;
        initialized = true;
    }
    uint32_t sum = 0;
    for (uint32_t i = 0; i < SOIL_SAMPLE_COUNT; i++) {
        uint16_t value;
        if (adc_read(&value) != ESP_OK || value > SOIL_ADC_MAX) return false;
        sum += value;
    }
    *raw = sum / SOIL_SAMPLE_COUNT;
    return true;
}
