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
    if (soil_task_handle)
        (void)xTaskNotifyFromISR(soil_task_handle, DEVICE_NOTIFY_BUTTON, eSetBits, &woken);
    if (woken) portYIELD_FROM_ISR();
}

static bool reset_button_init(void)
{
    gpio_config_t cfg = {.pin_bit_mask = 1U << 0U, .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE, .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE};
    if (gpio_config(&cfg) != ESP_OK) return false;
    /* Any-edge notification preserves 5 s press / release response during idle waits.
     * On ISR setup failure the control loop falls back to 50 ms button polling. */
    button_irq_ready = false;
    esp_err_t svc = gpio_install_isr_service(0);
    if (svc != ESP_OK && svc != ESP_FAIL) return true;
    if (gpio_set_intr_type(GPIO_NUM_0, GPIO_INTR_ANYEDGE) != ESP_OK) return true;
    if (gpio_isr_handler_add(GPIO_NUM_0, reset_button_isr, NULL) != ESP_OK) {
        (void)gpio_isr_handler_remove(GPIO_NUM_0);
        (void)gpio_set_intr_type(GPIO_NUM_0, GPIO_INTR_DISABLE);
        printf("GPIO0 ISR unavailable; using 50 ms button polling\r\n");
        return true;
    }
    button_irq_ready = true;
    return true;
}

typedef struct {
    uint32_t cycles, notify_wakes, notify_wake, notify_deadline, notify_button, timeout_wakes;
    uint32_t active_ms, idle_ms, work_max_ms, wait_ms, notify_delay_max_ms, timeout_overrun_max_ms;
} control_diag_t;

static void control_diag_reset(control_diag_t *d)
{
    memset(d, 0, sizeof *d);
}

/* Counters are per-window (30 s) and notifications are merged by FreeRTOS:
 * notify_* counts wake classes, not the number of underlying events. */
static void control_diag_print(const control_diag_t *d, uint32_t window_ms)
{
    printf("CONTROL DIAG: window_ms=%u cycles=%u active_ms=%u idle_ms=%u work_max_ms=%u wait_ms=%u "
           "notify_classes=%u(runtime=%u button=%u deadline=%u) notify_delay_max_ms=%u "
           "timeout=%u timeout_overrun_max_ms=%u "
           "stop_overrun_max_ms=%u hw_trips=%u start_lock=0x%x\r\n",
           (unsigned)window_ms, (unsigned)d->cycles, (unsigned)d->active_ms, (unsigned)d->idle_ms,
           (unsigned)d->work_max_ms, (unsigned)d->wait_ms, (unsigned)d->notify_wakes,
           (unsigned)d->notify_wake, (unsigned)d->notify_button, (unsigned)d->notify_deadline,
           (unsigned)d->notify_delay_max_ms, (unsigned)d->timeout_wakes, (unsigned)d->timeout_overrun_max_ms,
           (unsigned)device_runtime_max_stop_overrun_ms(),
           (unsigned)device_runtime_hardware_trips(),
           (unsigned)device_runtime_start_lock());
}

static void soil_task(void *arg)
{
    (void)arg;
    uint32_t now = device_now_ms();
    uint32_t last_sample = now - SOIL_INTERVAL_MS;
    uint32_t last_log = now - 1000U;
    uint32_t last_diag = now;
    uint32_t last_iter = now;
    button_state_t button;
    button_state_init(&button, now);
    control_diag_t diag;
    control_diag_reset(&diag);
    bool prev_active = true;
    for (;;) {
        now = device_now_ms();
        /* Attribute the elapsed interval to the state that chose the preceding wait. */
        uint32_t iter_ms = (uint32_t)(now - last_iter);
        last_iter = now;
        if (prev_active) diag.active_ms += iter_ms;
        else diag.idle_ms += iter_ms;
        diag.cycles++;
        uint32_t work_start = now;
        device_runtime_tick();
        soil_control_t state;
        device_runtime_snapshot(&state);
        /* Keep the control tick at 50 ms while active; only idle ADC reads are reduced. */
        device_power_mode_t mode = device_runtime_power_mode();
        bool raw_down = gpio_get_level((gpio_num_t)0U) == 0;
        bool button_pending = raw_down != button.pressed;
        /* A raw press stops the pump immediately, even before debounce commits. */
        if (raw_down) device_runtime_stop();
        bool active = state.running || !state.healthy || mode == DEVICE_POWER_NORMAL ||
                      raw_down || button.pressed || button_pending || button.armed ||
                      state.start_lock != 0 || !button_irq_ready;
        uint32_t sample_interval = active ? SOIL_INTERVAL_MS :
            (mode == DEVICE_POWER_SUPER ? 30000U : 5000U);
        uint32_t log_interval = active ? 1000U : 30000U;
        if (control_next_due(now, last_sample, sample_interval) == 0U) {
            last_sample = now;
            device_runtime_sample();
            /* Re-read after sampling: automatic watering may have started. */
            device_runtime_snapshot(&state);
            mode = device_runtime_power_mode();
            raw_down = gpio_get_level((gpio_num_t)0U) == 0;
            button_pending = raw_down != button.pressed;
            if (raw_down) device_runtime_stop();
            active = state.running || !state.healthy || mode == DEVICE_POWER_NORMAL ||
                     raw_down || button.pressed || button_pending || button.armed ||
                     state.start_lock != 0 || !button_irq_ready;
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
        button_event_t ev = button_update(&button, raw_down, now);
        if (ev == BUTTON_EVENT_ARMED) {
            device_runtime_lock(SOIL_LOCK_RESET);
            printf("Physical reset armed; release FLASH button\r\n");
        } else if (ev == BUTTON_EVENT_RELEASE_ARMED) {
            if (device_runtime_reset()) { printf("Local credentials cleared\r\n"); esp_restart(); }
            else {
                /* Fail closed: keep starts disabled until reboot after a storage failure. */
                device_runtime_lock(SOIL_LOCK_RESET | SOIL_LOCK_STORAGE);
                printf("Storage reset failed; outputs disabled\r\n");
            }
        }
        active = active || raw_down || button.pressed || button_pending || button.armed ||
                 state.start_lock != 0 || !button_irq_ready;
        prev_active = active;
        uint32_t work_ms = (uint32_t)(device_now_ms() - work_start);
        if (work_ms > diag.work_max_ms) diag.work_max_ms = work_ms;
        if (control_next_due(now, last_diag, CONTROL_DIAG_INTERVAL_MS) == 0U) {
            uint32_t diag_now = device_now_ms();
            control_diag_print(&diag, (uint32_t)(diag_now - last_diag));
            control_diag_reset(&diag);
            last_diag = diag_now;
        }
        uint32_t wait = control_wait_ms(now, last_sample, sample_interval, last_log, log_interval,
                                        last_diag, CONTROL_DIAG_INTERVAL_MS, active,
                                        mode == DEVICE_POWER_SUPER);
        TickType_t ticks = pdMS_TO_TICKS(wait);
        if (!ticks) ticks = 1;
        uint32_t wait_start = device_now_ms();
        uint32_t woke_event = ulTaskNotifyTake(pdTRUE, ticks);
        uint32_t woke = device_now_ms();
        diag.wait_ms += (uint32_t)(woke - wait_start);
        if (woke_event) {
            diag.notify_wakes++;
            if (woke_event & DEVICE_NOTIFY_WAKE) diag.notify_wake++;
            if (woke_event & DEVICE_NOTIFY_BUTTON) diag.notify_button++;
            if (woke_event & DEVICE_NOTIFY_DEADLINE) {
                diag.notify_deadline++;
                device_runtime_deadline_trip();
            }
            uint32_t stamp = device_runtime_last_wake_ms();
            if ((int32_t)(isr_wake_ms - stamp) > 0) stamp = isr_wake_ms;
            if ((int32_t)(stamp - wait_start) < 0 || (int32_t)(woke - stamp) < 0) stamp = wait_start;
            uint32_t delay = (uint32_t)(woke - stamp);
            if (delay > diag.notify_delay_max_ms) diag.notify_delay_max_ms = delay;
        } else {
            diag.timeout_wakes++;
            uint32_t target = wait_start + wait;
            if ((int32_t)(woke - target) > 0) {
                uint32_t delay = (uint32_t)(woke - target);
                if (delay > diag.timeout_overrun_max_ms) diag.timeout_overrun_max_ms = delay;
            }
        }
    }
}

void app_main(void)
{
    if (!device_runtime_init()) { printf("DEVICE INIT FAILED; pump starts disabled\r\n"); return; }
    device_ota_boot_guard();
    if (!reset_button_init()) {
        device_runtime_lock(SOIL_LOCK_GUARD);
        printf("RESET GPIO INIT FAILED; outputs disabled\r\n");
        return;
    }
    printf("BOOT: ESP8266 SDK v3.4 SMART SOIL; pump starts off\r\n");
    printf("TLS buffers: fixed RX=%u TX=%u; firmware built %s %s\r\n",
           (unsigned)CONFIG_MBEDTLS_SSL_IN_CONTENT_LEN, (unsigned)CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN, __DATE__, __TIME__);
    if (xTaskCreate(soil_task, "soil_task", 2048, NULL, 3, &soil_task_handle) != pdPASS) {
        device_runtime_lock(SOIL_LOCK_GUARD);
        printf("CONTROL TASK FAILED; networking disabled\r\n");
        return;
    }
    device_runtime_control_attach(soil_task_handle);
    if (!device_network_start()) printf("NETWORK DISABLED; local safe control only\r\n");
}
