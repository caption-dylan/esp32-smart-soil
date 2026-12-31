#ifndef SMART_SOIL_PUMP_H
#define SMART_SOIL_PUMP_H

#include <stdbool.h>
#include <stdint.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

/* 初始化水泵控制引脚与硬件截止时间保护；保护不可用时返回 false。 */
bool pump_init(void);

/* 注册硬件截止触发时通知的控制任务；bits 为任务通知位掩码。 */
void pump_deadline_attach(TaskHandle_t task, uint32_t bits);

/* 截止时间保护是否已就绪；未就绪时必须拒绝启动水泵。 */
bool pump_guard_ready(void);

/* 硬件截止时间已触发的次数（诊断用）。 */
uint32_t pump_guard_trips(void);

/* 设置水泵运行状态；启动时必须提供统一的绝对截止时刻。
 * 返回 false 表示保护不可用或已触发，输出保持关闭。 */
bool pump_set_running(bool running, uint32_t deadline_ms);

/* 获取水泵控制状态 */
bool pump_is_running(void);

#endif
