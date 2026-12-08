#include "pump.h"
#include "gpio.h"
#include "config.h"

static bool initialized = false;
static bool pump_running = false;

/**
 * 初始化水泵控制引脚
 */
bool pump_init(void)
{
    bool ia_ok = gpio_output_init(PUMP_IA_PIN);
    bool ib_ok = gpio_output_init(PUMP_IB_PIN);

    initialized = ia_ok && ib_ok;

    gpio_write(PUMP_IA_PIN, false);
    gpio_write(PUMP_IB_PIN, false);

    pump_running = false;

    return initialized;
}

/**
 * 设置水泵运行状态
 */
void pump_set_running(bool running)
{
    if (!initialized) {
        return;
    }

#if !PUMP_ENABLED
    running = false;
#endif

    /* IB 始终保持低电平 */
    gpio_write(PUMP_IB_PIN, false);

    /* IA 控制水泵启动或停止 */
    gpio_write(PUMP_IA_PIN, running);

    pump_running = running;
}

/**
 * 获取水泵控制状态
 */
bool pump_is_running(void)
{
    return pump_running;
}