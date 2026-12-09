#include "adc.h"
#include "config.h"
#include "esp_adc/adc_oneshot.h"
#include <stddef.h>

static adc_oneshot_unit_handle_t adc;
static adc_channel_t channel;

static bool init_adc(void)
{
    if (adc) return true;
    adc_unit_t unit;
    if (adc_oneshot_io_to_channel(SOIL_ADC_PIN, &unit, &channel) != ESP_OK || unit != ADC_UNIT_1) return false;
    adc_oneshot_unit_init_cfg_t init = {.unit_id = unit, .ulp_mode = ADC_ULP_MODE_DISABLE};
    if (adc_oneshot_new_unit(&init, &adc) != ESP_OK) { adc = NULL; return false; }
    adc_oneshot_chan_cfg_t cfg = {.atten = ADC_ATTEN_DB_12, .bitwidth = ADC_BITWIDTH_12};
    if (adc_oneshot_config_channel(adc, channel, &cfg) != ESP_OK) {
        adc_oneshot_del_unit(adc); adc = NULL; return false;
    }
    return true;
}

bool soil_adc_read(uint16_t *raw)
{
    if (!raw || !init_adc()) return false;
    uint32_t sum = 0;
    for (unsigned i = 0; i < SOIL_SAMPLE_COUNT; i++) {
        int value = 0;
        if (adc_oneshot_read(adc, channel, &value) != ESP_OK || value < 0 || value > 4095) return false;
        sum += (unsigned)value;
    }
    /* Keep Go/iPhone calibration and wire ranges unchanged, not the old voltage curve. */
    *raw = (uint16_t)((sum * SOIL_ADC_MAX + (SOIL_SAMPLE_COUNT * 4095U)/2U) /
                      (SOIL_SAMPLE_COUNT * 4095U));
    return true;
}
