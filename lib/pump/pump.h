#ifndef SMART_SOIL_PUMP_H
#define SMART_SOIL_PUMP_H

#include <stdbool.h>

/* 初始化水泵 */
bool pump_init(void);

/* 设置水泵运行状态 */
void pump_set_running(bool running);

/* 获取水泵控制状态 */
bool pump_is_running(void);

#endif