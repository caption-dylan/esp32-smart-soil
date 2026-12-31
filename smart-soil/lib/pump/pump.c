#include "pump.h"
#include "gpio.h"
#include "config.h"
#include "device_runtime.h"
#include "driver/gpio.h"
#include "driver/hw_timer.h"
#include "esp8266/gpio_register.h"
#include "esp_attr.h"
#include "freertos/task.h"

/* FRC1 10ms reload: hardware deadline check independent of the control task
 * and the runtime mutex. Worst-case cutoff overshoot is <= one timer period. */
#define PUMP_GUARD_PERIOD_MS 10U
#define PUMP_GUARD_PERIOD_US (PUMP_GUARD_PERIOD_MS * 1000U)
#define PUMP_OUTPUT_MASK ((1U << PUMP_IA_PIN) | (1U << PUMP_IB_PIN))

static bool initialized;
static bool guard_ready;
static bool pump_running;
static volatile uint32_t guard_elapsed_ms;
static volatile uint32_t guard_limit_ms;
static volatile uint32_t guard_armed;
static volatile uint32_t guard_trips;
static TaskHandle_t guard_notify_task;
static uint32_t guard_notify_bits;

static void IRAM_ATTR pump_force_off(void)
{
    guard_armed = 0;
    pump_running = false;
    GPIO_REG_WRITE(GPIO_OUT_W1TC_ADDRESS, PUMP_OUTPUT_MASK);
}

static void IRAM_ATTR pump_deadline_isr(void *arg)
{
    (void)arg;
    if (!guard_armed) return;
    guard_elapsed_ms += PUMP_GUARD_PERIOD_MS;
    if (guard_elapsed_ms < guard_limit_ms) return;
    /* ISR 仅直接清除输出并通知任务，不调用任何阻塞 API。 */
    pump_force_off();
    guard_trips++;
    TaskHandle_t task = guard_notify_task;
    uint32_t bits = guard_notify_bits;
    if (task && bits) {
        BaseType_t woken = pdFALSE;
        (void)xTaskNotifyFromISR(task, bits, eSetBits, &woken);
        if (woken) portYIELD_FROM_ISR();
    }
}

void pump_deadline_attach(TaskHandle_t task, uint32_t bits)
{
    guard_notify_task = task;
    guard_notify_bits = bits;
}

bool pump_guard_ready(void) { return guard_ready; }
uint32_t pump_guard_trips(void) { return guard_trips; }

bool pump_init(void)
{
    bool ia_ok = gpio_output_init(PUMP_IA_PIN);
    bool ib_ok = gpio_output_init(PUMP_IB_PIN);
    initialized = ia_ok && ib_ok;
    gpio_write(PUMP_IA_PIN, false);
    gpio_write(PUMP_IB_PIN, false);
    pump_running = false;
    guard_armed = 0;
    guard_elapsed_ms = 0;
    guard_limit_ms = 0;
    guard_trips = 0;
    guard_ready = false;
    if (!initialized) return false;
    if (hw_timer_init(pump_deadline_isr, NULL) != ESP_OK) return false;
    if (hw_timer_alarm_us(PUMP_GUARD_PERIOD_US, true) != ESP_OK) {
        (void)hw_timer_deinit();
        return false;
    }
    (void)hw_timer_disarm();
    guard_ready = true;
    return true;
}

bool pump_set_running(bool running, uint32_t deadline_ms)
{
    if (!initialized) return false;
#if !PUMP_ENABLED
    running = false;
#endif
    if (!running && !pump_running && !guard_armed) return true;
    (void)hw_timer_disarm();
    guard_armed = 0;
    gpio_write(PUMP_IB_PIN, false);
    gpio_write(PUMP_IA_PIN, false);
    pump_running = false;
    if (!running) return true;
    if (!guard_ready) return false;
    /* 先设定截止预算再使能硬件检查，最后驱动输出；
     * 若检查已触发则立即回退到关闭，避免旧回调影响新一轮浇水。 */
    uint32_t now = (uint32_t)xTaskGetTickCount() * portTICK_PERIOD_MS;
    int32_t remaining = (int32_t)(deadline_ms - now);
    if (remaining <= 0) return false;
    guard_elapsed_ms = 0;
    guard_limit_ms = (uint32_t)remaining;
    guard_armed = 1;
    if (hw_timer_alarm_us(PUMP_GUARD_PERIOD_US, true) != ESP_OK) {
        pump_force_off();
        return false;
    }
    gpio_write(PUMP_IA_PIN, true);
    if (!guard_armed) {
        pump_force_off();
        (void)hw_timer_disarm();
        return false;
    }
    pump_running = true;
    return true;
}

bool pump_is_running(void)
{
    return pump_running;
}
