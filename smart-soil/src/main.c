#include <stdio.h>
#include <string.h>
#include "esp_attr.h"
#include "esp_system.h"
#include "sdkconfig.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "driver/gpio.h"

#include "config.h"
#include "control_schedule.h"
#include "device_runtime.h"
#include "device_network.h"
#include "device_ota.h"

/* FLASH/GPIO0 is a strapping pin; press only after normal startup. */
static TaskHandle_t soil_task_handle;
static volatile uint32_t isr_wake_ms;
static bool button_irq_ready;

static void IRAM_ATTR reset_button_isr(void *arg)
{
    (void)arg;
    isr_wake_ms = (uint32_t)xTaskGetTickCountFromISR() * portTICK_PERIOD_MS;
    BaseType_t woken = pdFALSE;
    if (soil_task_handle) (void)xTaskNotifyFromISR(soil_task_handle, 1U, eSetBits, &woken);
    if (woken) portYIELD_FROM_ISR();
}

static bool reset_button_init(void)
{
    gpio_config_t cfg = {.pin_bit_mask = 1U << 0U, .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE, .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_ANYEDGE};
    if (gpio_config(&cfg) != ESP_OK) return false;
    /* Any-edge notification preserves 5 s press / release response during idle waits.
     * On ISR setup failure the control loop falls back to 50 ms button polling. */
    esp_err_t svc = gpio_install_isr_service(0);
    if (svc != ESP_OK && svc != ESP_FAIL) return true;
    button_irq_ready = gpio_set_intr_type(GPIO_NUM_0, GPIO_INTR_ANYEDGE) == ESP_OK &&
        gpio_isr_handler_add(GPIO_NUM_0, reset_button_isr, NULL) == ESP_OK;
    if (!button_irq_ready) printf("GPIO0 ISR unavailable; using 50 ms button polling\r\n");
    return true;
}

typedef struct {
    uint32_t cycles, notify_wakes, timeout_wakes, active_ms, idle_ms, max_delay_ms;
} control_diag_t;

static void control_diag_reset(control_diag_t *d)
{
    memset(d, 0, sizeof *d);
}

static void control_diag_print(const control_diag_t *d, uint32_t window_ms)
{
    printf("CONTROL DIAG: window_ms=%u cycles=%u notify=%u timeout=%u active_ms=%u idle_ms=%u max_delay_ms=%u\r\n",
           (unsigned)window_ms, (unsigned)d->cycles, (unsigned)d->notify_wakes,
           (unsigned)d->timeout_wakes, (unsigned)d->active_ms, (unsigned)d->idle_ms,
           (unsigned)d->max_delay_ms);
}

static void soil_task(void *arg)
{
    (void)arg;
    uint32_t now = device_now_ms();
    uint32_t last_sample = now - SOIL_INTERVAL_MS;
    uint32_t last_log = now - 1000U;
    uint32_t last_diag = now;
    uint32_t last_iter = now;
    uint32_t pressed_at = 0;
    bool pressed = false, armed = false;
    control_diag_t diag;
    control_diag_reset(&diag);
    for (;;) {
        now = device_now_ms();
        uint32_t iter_ms = (uint32_t)(now - last_iter);
        last_iter = now;
        diag.cycles++;
        if (armed) device_runtime_stop();
        device_runtime_tick();
        soil_control_t state;
        device_runtime_snapshot(&state);
        /* Keep the control tick at 50 ms while active; only idle ADC reads are reduced. */
        device_power_mode_t mode = device_runtime_power_mode();
        bool active = state.running || !state.healthy || mode == DEVICE_POWER_NORMAL ||
                      pressed || armed || !button_irq_ready;
        uint32_t sample_interval = active ? SOIL_INTERVAL_MS :
            (mode == DEVICE_POWER_SUPER ? 30000U : 5000U);
        uint32_t log_interval = active ? 1000U : 30000U;
        if (control_next_due(now, last_sample, sample_interval) == 0U) {
            last_sample = now;
            device_runtime_sample();
            if (armed) device_runtime_stop();
            /* Re-read after sampling: automatic watering may have started. */
            device_runtime_snapshot(&state);
            mode = device_runtime_power_mode();
            active = state.running || !state.healthy || mode == DEVICE_POWER_NORMAL ||
                     pressed || armed || !button_irq_ready;
            sample_interval = active ? SOIL_INTERVAL_MS :
                (mode == DEVICE_POWER_SUPER ? 30000U : 5000U);
            log_interval = active ? 1000U : 30000U;
        }
        if (control_next_due(now, last_log, log_interval) == 0U) {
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
        active = active || pressed || armed || !button_irq_ready;
        if (active) diag.active_ms += iter_ms;
        else diag.idle_ms += iter_ms;
        if (control_next_due(now, last_diag, CONTROL_DIAG_INTERVAL_MS) == 0U) {
            control_diag_print(&diag, (uint32_t)(now - last_diag));
            control_diag_reset(&diag);
            last_diag = now;
        }
        uint32_t wait = control_wait_ms(now, last_sample, sample_interval, last_log, log_interval,
                                        last_diag, CONTROL_DIAG_INTERVAL_MS, active,
                                        mode == DEVICE_POWER_SUPER);
        TickType_t ticks = pdMS_TO_TICKS(wait);
        if (!ticks) ticks = 1;
        uint32_t wait_start = device_now_ms();
        uint32_t woke_event = ulTaskNotifyTake(pdTRUE, ticks);
        uint32_t woke = device_now_ms();
        if (woke_event) {
            diag.notify_wakes++;
            uint32_t stamp = device_runtime_last_wake_ms();
            if ((int32_t)(isr_wake_ms - stamp) > 0) stamp = isr_wake_ms;
            if ((int32_t)(stamp - wait_start) < 0 || (int32_t)(woke - stamp) < 0) stamp = wait_start;
            uint32_t delay = (uint32_t)(woke - stamp);
            if (delay > diag.max_delay_ms) diag.max_delay_ms = delay;
        } else {
            diag.timeout_wakes++;
            uint32_t target = wait_start + wait;
            if ((int32_t)(woke - target) > 0) {
                uint32_t delay = (uint32_t)(woke - target);
                if (delay > diag.max_delay_ms) diag.max_delay_ms = delay;
            }
        }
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
    if (xTaskCreate(soil_task, "soil_task", 2048, NULL, 3, &soil_task_handle) != pdPASS) {
        device_runtime_stop();
        printf("CONTROL TASK FAILED; networking disabled\r\n");
        return;
    }
    device_runtime_control_attach(soil_task_handle);
    if (!device_network_start()) printf("NETWORK DISABLED; local safe control only\r\n");
}
