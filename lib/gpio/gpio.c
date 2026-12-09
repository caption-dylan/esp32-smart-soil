#include "gpio.h"
#include "esp_common.h"
#include "esp8266/eagle_soc.h"
#include "esp8266/gpio_register.h"
#include "esp8266/pin_mux_register.h"

/**
 * 初始化 GPIO 输出模式
 * 当前支持 GPIO4、GPIO5
 */
bool gpio_output_init(uint8_t pin)
{
    if (pin != 4U && pin != 5U) {
        return false;
    }

    uint32_t mask = 1U << pin;

    /* 关闭 GPIO 输出 */
    GPIO_REG_WRITE(GPIO_ENABLE_W1TC_ADDRESS, mask);

    /* 预设低电平，防止初始化时误启动 */
    GPIO_REG_WRITE(GPIO_OUT_W1TC_ADDRESS, mask);

    /* 配置引脚复用功能 */
    switch (pin)
    {
        case 4:
            PIN_FUNC_SELECT(PERIPHS_IO_MUX_GPIO4_U, FUNC_GPIO4);
            PIN_PULLUP_DIS(PERIPHS_IO_MUX_GPIO4_U);
            break;

        case 5:
            PIN_FUNC_SELECT(PERIPHS_IO_MUX_GPIO5_U, FUNC_GPIO5);
            PIN_PULLUP_DIS(PERIPHS_IO_MUX_GPIO5_U);
            break;
    }

    /* 配置普通推挽输出 */
    GPIO_REG_WRITE(GPIO_PIN0_ADDRESS + pin * 4U, 0U);

    /* 开启 GPIO 输出 */
    GPIO_REG_WRITE(GPIO_ENABLE_W1TS_ADDRESS, mask);

    return true;
}

/**
 * 设置 GPIO 输出电平
 */
void gpio_write(uint8_t pin, bool high)
{
    if (pin != 4U && pin != 5U) {
        return;
    }

    uint32_t mask = 1U << pin;

    if (high)
    {
        GPIO_REG_WRITE(GPIO_OUT_W1TS_ADDRESS, mask);
    }
    else
    {
        GPIO_REG_WRITE(GPIO_OUT_W1TC_ADDRESS, mask);
    }
}