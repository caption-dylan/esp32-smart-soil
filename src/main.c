#include <stdio.h>
#include "esp_common.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp8266/eagle_soc.h"
#include "esp8266/gpio_register.h"
#include "esp8266/pin_mux_register.h"

#include "config.h"
#include "device_runtime.h"
#include "device_network.h"

uint32 user_rf_cal_sector_set(void) { return 1024U - 5U; }

/* Only the running firmware interprets FLASH/GPIO0 as reset; never hold it at boot. */
static void reset_button_init(void)
{
    GPIO_REG_WRITE(GPIO_ENABLE_W1TC_ADDRESS, 1U);
    PIN_FUNC_SELECT(PERIPHS_IO_MUX_GPIO0_U, FUNC_GPIO0);
    PIN_PULLUP_EN(PERIPHS_IO_MUX_GPIO0_U);
}

static void soil_task(void *arg)
{
    (void)arg;
    uint32_t last_sample = device_now_ms() - SOIL_INTERVAL_MS;
    uint32_t pressed_at = 0;
    bool pressed = false, armed = false;
    for (;;) {
        uint32_t now = device_now_ms();
        if (armed) device_runtime_stop();
        device_runtime_tick();
        if ((uint32_t)(now - last_sample) >= SOIL_INTERVAL_MS) {
            last_sample = now;
            device_runtime_sample();
            if (armed) device_runtime_stop();
            soil_control_t s;
            device_runtime_snapshot(&s);
            printf("soil_raw=%u, moisture=%u%%, request=%s, pump=%s, healthy=%s\r\n",
                   (unsigned)s.raw, (unsigned)s.moisture,
                   s.requested ? "ON" : "OFF", s.running ? "ON" : "OFF",
                   s.healthy ? "YES" : "NO");
        }
        bool down = (GPIO_REG_READ(GPIO_IN_ADDRESS) & 1U) == 0;
        if (down && !pressed) { pressed = true; pressed_at = now; }
        if (down && pressed && !armed && (uint32_t)(now - pressed_at) >= 5000U) {
            device_runtime_stop();
            armed = true;
            printf("Physical reset armed; release FLASH button\r\n");
        }
        if (!down && pressed) {
            pressed = false;
            if (armed) {
                if (device_runtime_reset()) { printf("Local credentials cleared\r\n"); system_restart(); }
                else { printf("Storage reset failed; outputs disabled\r\n"); }
                armed = false;
            }
        }
        vTaskDelay((100U / portTICK_RATE_MS) ? (100U / portTICK_RATE_MS) : 1U);
    }
}
void user_init(void)
{
    if (!device_runtime_init()) { printf("DEVICE INIT FAILED\r\n"); return; }
    reset_button_init();
    printf("BOOT: ESP8266 SMART SOIL 3B; pump starts off\r\n");
    if (xTaskCreate(soil_task, "soil_task", 768, NULL, 3, NULL) != pdPASS) {
        device_runtime_stop();
        printf("CONTROL TASK FAILED; networking disabled\r\n");
        return;
    }
    if (!device_network_start()) printf("NETWORK DISABLED; local safe control only\r\n");
}
