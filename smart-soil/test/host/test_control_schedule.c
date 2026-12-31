#include "control_schedule.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

static uint32_t simulate_cycles(uint32_t duration_ms, bool active, bool super_mode)
{
    uint32_t now = 100000U;
    uint32_t end = now + duration_ms;
    uint32_t last_sample = now;
    uint32_t last_log = now;
    uint32_t last_diag = now;
    uint32_t cycles = 0;
    while (now < end) {
        cycles++;
        uint32_t sample_interval = active ? 200U : (super_mode ? 30000U : 5000U);
        uint32_t log_interval = active ? 1000U : 30000U;
        uint32_t wait = control_wait_ms(now, last_sample, sample_interval, last_log, log_interval,
                                        last_diag, CONTROL_DIAG_INTERVAL_MS, active, super_mode);
        /* SDK tick rate is 100 Hz (10 ms per tick), rounded down. */
        uint32_t ticks = wait / 10U;
        if (!ticks) ticks = 1U;
        uint32_t step = ticks * 10U;
        if (control_next_due(now, last_sample, sample_interval) <= step) last_sample = now + step;
        if (control_next_due(now, last_log, log_interval) <= step) last_log = now + step;
        if (control_next_due(now, last_diag, CONTROL_DIAG_INTERVAL_MS) <= step) last_diag = now + step;
        now += step;
    }
    return cycles;
}

int main(void)
{
    assert(CONTROL_ACTIVE_TICK_MS == 50U);
    assert(control_next_due(100U, 40U, 50U) == 0U);
    assert(control_next_due(100U, 60U, 50U) == 10U);
    assert(control_next_due(UINT32_MAX - 10U, UINT32_MAX - 30U, 50U) == 30U);
    assert(control_next_due(10U, UINT32_MAX - 30U, 50U) == 9U);

    assert(control_wait_ms(1000U, 900U, 200U, 1000U, 1000U, 1000U, 30000U,
                           true, false) == CONTROL_ACTIVE_TICK_MS);
    assert(control_wait_ms(1000U, 950U, 150U, 900U, 30000U, 900U, 30000U,
                           false, false) == 100U);
    assert(control_wait_ms(1000U, 1000U, 30000U, 1000U, 30000U, 1000U, 30000U,
                           false, false) == CONTROL_IDLE_SMART_MS);
    assert(control_wait_ms(1000U, 1000U, 30000U, 1000U, 30000U, 1000U, 30000U,
                           false, true) == CONTROL_IDLE_SUPER_MS);
    assert(control_wait_ms(1000U, 1000U, 30000U, 1000U, 30000U, 950U, 100U,
                           false, true) == 50U);

    uint32_t normal = simulate_cycles(60000U, true, false);
    uint32_t smart = simulate_cycles(60000U, false, false);
    uint32_t super_mode = simulate_cycles(60000U, false, true);
    printf("60s control cycles: active=%u smart=%u super=%u (baseline=%u)\r\n",
           (unsigned)normal, (unsigned)smart, (unsigned)super_mode, (unsigned)normal);
    assert(normal == 1200U);
    assert(smart * 4U <= normal);    /* >= 75% reduction */
    assert(super_mode * 10U <= normal); /* >= 90% reduction */

    /* GPIO0 debounce: short glitches never arm reset; 5 s stable hold arms
     * on release; bounce during hold does not cancel the armed state. */
    button_state_t b;
    button_state_init(&b, 1000U);
    assert(button_update(&b, true, 1010U) == BUTTON_EVENT_NONE);
    assert(!b.pressed);
    assert(button_update(&b, false, 1020U) == BUTTON_EVENT_NONE); /* 10 ms glitch */
    assert(!b.pressed);
    assert(button_update(&b, true, 2000U) == BUTTON_EVENT_NONE);
    assert(button_update(&b, true, 2030U) == BUTTON_EVENT_NONE);
    assert(b.pressed && !b.armed);
    assert(button_update(&b, false, 2040U) == BUTTON_EVENT_NONE); /* short press */
    assert(button_update(&b, false, 2070U) == BUTTON_EVENT_NONE);
    assert(!b.pressed && !b.armed);
    button_state_init(&b, 10000U);
    for (uint32_t t = 10010U; t < 15030U; t += 10U)
        assert(button_update(&b, true, t) == BUTTON_EVENT_NONE);
    assert(b.pressed && !b.armed);
    assert(button_update(&b, true, 15030U) == BUTTON_EVENT_ARMED);
    assert(b.armed);
    assert(button_update(&b, false, 15040U) == BUTTON_EVENT_NONE); /* bounce */
    assert(button_update(&b, true, 15050U) == BUTTON_EVENT_NONE);
    assert(button_update(&b, true, 15080U) == BUTTON_EVENT_NONE);
    assert(b.armed);
    assert(button_update(&b, false, 15090U) == BUTTON_EVENT_NONE);
    assert(button_update(&b, false, 15120U) == BUTTON_EVENT_RELEASE_ARMED);
    assert(!b.pressed && !b.armed);
    puts("control schedule tests passed");
    return 0;
}
