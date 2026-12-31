#ifndef CONTROL_SCHEDULE_H
#define CONTROL_SCHEDULE_H

#include <stdbool.h>
#include <stdint.h>

/* Active safety/button/control tick: 20 Hz, unchanged from the baseline. */
#define CONTROL_ACTIVE_TICK_MS   50U
/* Proposed maximum idle waits; refined after on-device current measurement. */
#define CONTROL_IDLE_SMART_MS   200U
#define CONTROL_IDLE_SUPER_MS   500U
#define CONTROL_DIAG_INTERVAL_MS 30000U

/* Remaining milliseconds until a periodic deadline, handling 32-bit wrap. */
static inline uint32_t control_next_due(uint32_t now, uint32_t last, uint32_t interval)
{
    uint32_t passed = (uint32_t)(now - last);
    return passed >= interval ? 0U : interval - passed;
}

/* Maximum blocking wait for the control task between two iterations. */
static inline uint32_t control_wait_ms(uint32_t now, uint32_t last_sample, uint32_t sample_interval,
                                       uint32_t last_log, uint32_t log_interval,
                                       uint32_t last_diag, uint32_t diag_interval,
                                       bool active, bool super_mode)
{
    if (active) return CONTROL_ACTIVE_TICK_MS;
    uint32_t wait = super_mode ? CONTROL_IDLE_SUPER_MS : CONTROL_IDLE_SMART_MS;
    uint32_t due = control_next_due(now, last_sample, sample_interval);
    if (due < wait) wait = due;
    due = control_next_due(now, last_log, log_interval);
    if (due < wait) wait = due;
    due = control_next_due(now, last_diag, diag_interval);
    if (due < wait) wait = due;
    return wait;
}

#endif
