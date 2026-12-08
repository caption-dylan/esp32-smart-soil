#ifndef SOIL_ADC_H
#define SOIL_ADC_H

#include <stdbool.h>
#include <stdint.h>

/**
 * 读取土壤湿度 ADC 数值
 *
 * raw: 输出 ADC 平均值
 * 返回 true 表示采集结果有效
 */
bool soil_adc_read(uint16_t *raw);

#endif