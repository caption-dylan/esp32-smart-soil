#include <stdio.h>
#include "esp_system.h"
#include "sdkconfig.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "driver/gpio.h"

#include "config.h"
#include "device_runtime.h"
#include "device_network.h"
#include "device_ota.h"

/* FLASH/GPIO0 is a strapping pin; press only after normal startup. */
static bool reset_button_init(void)
{
    gpio_config_t cfg = {.pin_bit_mask = 1U << 0U, .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE, .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE};
    return gpio_config(&cfg) == ESP_OK;
}

static void soil_task(void *arg)
{
    (void)arg;
    uint32_t last_sample = device_now_ms() - SOIL_INTERVAL_MS;
    uint32_t last_log = device_now_ms() - 1000U;
    uint32_t pressed_at = 0;
    bool pressed = false, armed = false;
    for (;;) {
        uint32_t now = device_now_ms();
        if (armed) device_runtime_stop();
        device_runtime_tick();
        soil_control_t state;
        device_runtime_snapshot(&state);
        /* Keep the control tick at 50 ms; only idle ADC reads are reduced. */
        device_power_mode_t mode=device_runtime_power_mode();
        uint32_t sample_interval = (state.running || !state.healthy || mode==DEVICE_POWER_NORMAL) ? SOIL_INTERVAL_MS :
            (mode==DEVICE_POWER_SUPER ? 30000U : 5000U);
        if ((uint32_t)(now - last_sample) >= sample_interval) {
            last_sample = now;
            device_runtime_sample();
            if (armed) device_runtime_stop();
        }
        if ((uint32_t)(now - last_log) >= (state.running || !state.healthy || mode==DEVICE_POWER_NORMAL ? 1000U : 30000U)) {
            last_log = now;
            soil_control_t s;
            device_runtime_snapshot(&s);
            printf("soil_raw=%u, moisture=%u%%, request=%s, pump=%s, healthy=%s\r\n",
                   (unsigned)s.raw, (unsigned)s.moisture,
                   s.requested ? "ON" : "OFF", s.running ? "ON" : "OFF",
                   s.healthy ? "YES" : "NO");
        }
        bool down = gpio_get_level((gpio_num_t)0U) == 0;
        if (down && !pressed) { pressed = true; pressed_at = now; }
        if (down && pressed && !armed && (uint32_t)(now - pressed_at) >= 5000U) {
            device_runtime_stop();
            armed = true;
            printf("Physical reset armed; release FLASH button\r\n");
        }
        if (!down && pressed) {
            pressed = false;
            if (armed) {
                if (device_runtime_reset()) { printf("Local credentials cleared\r\n"); esp_restart(); }
                else { printf("Storage reset failed; outputs disabled\r\n"); }
                armed = false;
            }
        }
        TickType_t delay = pdMS_TO_TICKS(50);
        vTaskDelay(delay ? delay : 1);
    }
}
void app_main(void)
{
    if (!device_runtime_init()) { printf("DEVICE INIT FAILED\r\n"); return; }
    device_ota_boot_guard();
    if (!reset_button_init()) { device_runtime_stop(); printf("RESET GPIO INIT FAILED\r\n"); return; }
    printf("BOOT: ESP8266 SDK v3.4 SMART SOIL; pump starts off\r\n");
    printf("TLS buffers: fixed RX=%u TX=%u; firmware built %s %s\r\n",
           (unsigned)CONFIG_MBEDTLS_SSL_IN_CONTENT_LEN, (unsigned)CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN, __DATE__, __TIME__);
    if (xTaskCreate(soil_task, "soil_task", 2048, NULL, 3, NULL) != pdPASS) {
        device_runtime_stop();
        printf("CONTROL TASK FAILED; networking disabled\r\n");
        return;
    }
    if (!device_network_start()) printf("NETWORK DISABLED; local safe control only\r\n");
}
