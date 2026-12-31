#ifndef NETWORK_POLICY_H
#define NETWORK_POLICY_H

#include <stdbool.h>
#include <stdint.h>

typedef enum {
    NETWORK_POWER_NORMAL = 0,
    NETWORK_POWER_SMART = 1,
    NETWORK_POWER_SUPER = 2
} network_power_mode_t;

/* Modem sleep is only safe with an acknowledged cloud clock, no pump output,
 * and no provisioning / TLS handshake / OTA / local HTTPS work in progress. */
static inline bool network_modem_sleep_allowed(network_power_mode_t mode, bool clock_fresh,
                                               bool pump_running, bool network_busy)
{
    return mode != NETWORK_POWER_NORMAL && clock_fresh && !pump_running && !network_busy;
}

static inline uint32_t network_idle_report_floor_ms(network_power_mode_t mode)
{
    return mode == NETWORK_POWER_SUPER ? 120000U :
           mode == NETWORK_POWER_SMART ? 30000U : 0U;
}

/* Merge non-urgent state reports up to the mode floor; immediate transitions,
 * cooling changes, config updates and the 15 s heartbeat are unaffected. */
static inline uint32_t network_report_interval_ms(uint32_t configured_seconds,
                                                  network_power_mode_t mode,
                                                  bool pump_running, bool healthy)
{
    uint32_t ms = configured_seconds * 1000U;
    uint32_t floor = (!pump_running && healthy) ? network_idle_report_floor_ms(mode) : 0U;
    return ms < floor ? floor : ms;
}

/* An open cloud socket already blocks up to 200 ms in device_ws_read();
 * avoid stacking an extra 100 ms idle tick on top of it. */
static inline uint32_t network_loop_delay_ms(bool cloud_open, bool waiting_backoff)
{
    return cloud_open ? 0U : (waiting_backoff ? 200U : 100U);
}

#endif
