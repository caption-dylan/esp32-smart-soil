#include "network_policy.h"
#include <assert.h>
#include <stdio.h>

int main(void)
{
    bool busy = false;
    assert(!network_modem_sleep_allowed(NETWORK_POWER_NORMAL, true, false, busy));
    assert(network_modem_sleep_allowed(NETWORK_POWER_SMART, true, false, busy));
    assert(network_modem_sleep_allowed(NETWORK_POWER_SUPER, true, false, busy));
    assert(!network_modem_sleep_allowed(NETWORK_POWER_SUPER, false, false, busy));
    assert(!network_modem_sleep_allowed(NETWORK_POWER_SUPER, true, true, busy));
    assert(!network_modem_sleep_allowed(NETWORK_POWER_SUPER, true, false, true)); /* AP/TLS/OTA/local HTTPS */

    assert(network_idle_report_floor_ms(NETWORK_POWER_NORMAL) == 0U);
    assert(network_idle_report_floor_ms(NETWORK_POWER_SMART) == 30000U);
    assert(network_idle_report_floor_ms(NETWORK_POWER_SUPER) == 120000U);
    assert(network_report_interval_ms(5, NETWORK_POWER_NORMAL, false, true) == 5000U);
    assert(network_report_interval_ms(5, NETWORK_POWER_SMART, false, true) == 30000U);
    assert(network_report_interval_ms(5, NETWORK_POWER_SUPER, false, true) == 120000U);
    assert(network_report_interval_ms(150, NETWORK_POWER_SUPER, false, true) == 150000U);
    /* Immediate reporting on running, sensor fault or config changes. */
    assert(network_report_interval_ms(5, NETWORK_POWER_SUPER, true, true) == 5000U);
    assert(network_report_interval_ms(5, NETWORK_POWER_SUPER, false, false) == 5000U);

    assert(network_loop_delay_ms(true, false) == 0U);
    assert(network_loop_delay_ms(false, false) == 100U);
    assert(network_loop_delay_ms(false, true) == 200U);
    puts("network policy tests passed");
    return 0;
}
