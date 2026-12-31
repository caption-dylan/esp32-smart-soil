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

/* Task-context GPIO0 debounce: raw edges notify via ISR, state commits only
 * after the level stays stable for the window. 30 ms < 50 ms active tick. */
#define BUTTON_DEBOUNCE_MS 30U
#define BUTTON_HOLD_MS     5000U

typedef struct {
    bool pressed;         /* Debounced down state. */
    bool armed;           /* Debounced 5 s long press armed. */
    uint32_t changed_ms;  /* First raw sample differing from debounced state. */
    uint32_t pressed_at;  /* Commit time of the debounced press. */
} button_state_t;

typedef enum {
    BUTTON_EVENT_NONE = 0,
    BUTTON_EVENT_ARMED,
    BUTTON_EVENT_RELEASE_ARMED
} button_event_t;

static inline void button_state_init(button_state_t *b, uint32_t now)
{
    b->pressed = false;
    b->armed = false;
    b->changed_ms = now;
    b->pressed_at = now;
}

static inline button_event_t button_update(button_state_t *b, bool raw_down, uint32_t now)
{
    if (raw_down != b->pressed) {
        if ((uint32_t)(now - b->changed_ms) < BUTTON_DEBOUNCE_MS) return BUTTON_EVENT_NONE;
        b->pressed = raw_down;
        b->changed_ms = now;
        if (raw_down) b->pressed_at = now;
        else if (b->armed) { b->armed = false; return BUTTON_EVENT_RELEASE_ARMED; }
        return BUTTON_EVENT_NONE;
    }
    b->changed_ms = now;
    if (b->pressed && !b->armed && (uint32_t)(now - b->pressed_at) >= BUTTON_HOLD_MS) {
        b->armed = true;
        return BUTTON_EVENT_ARMED;
    }
    return BUTTON_EVENT_NONE;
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
