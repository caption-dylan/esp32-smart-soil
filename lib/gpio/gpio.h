#ifndef SMART_SOIL_GPIO_H
#define SMART_SOIL_GPIO_H

#include <stdint.h>
#include <stdbool.h>

/* 初始化 GPIO 输出模式 */
bool gpio_output_init(uint8_t pin);

/* 设置 GPIO 输出电平 */
void gpio_write(uint8_t pin, bool high);

#endif