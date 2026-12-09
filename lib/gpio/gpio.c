#include "gpio.h"
#include "config.h"
#include "driver/gpio.h"

bool gpio_output_init(uint8_t pin)
{
    if (pin != PUMP_IA_PIN && pin != PUMP_IB_PIN) return false;
    if (gpio_set_level((gpio_num_t)pin, 0) != ESP_OK) return false;
    gpio_config_t cfg = {.pin_bit_mask = 1ULL << pin, .mode = GPIO_MODE_OUTPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE, .pull_down_en = GPIO_PULLDOWN_ENABLE,
        .intr_type = GPIO_INTR_DISABLE};
    return gpio_config(&cfg) == ESP_OK && gpio_set_level((gpio_num_t)pin, 0) == ESP_OK;
}

void gpio_write(uint8_t pin, bool high)
{
    if (pin == PUMP_IA_PIN || pin == PUMP_IB_PIN)
        (void)gpio_set_level((gpio_num_t)pin, high ? 1 : 0);
}
