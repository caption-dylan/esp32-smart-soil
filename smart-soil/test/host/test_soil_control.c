#include "soil_control.h"
#include <assert.h>
#include <stdio.h>
#include <stdint.h>

int main(void)
{
    soil_control_t s;
    soil_control_init(&s, 0);
    assert(!s.running && !s.config.auto_mode);
    assert(soil_control_cooldown_remaining(&s, 0) == 60);
    assert(soil_control_cooldown_remaining(&s, 59999) == 1);
    assert(soil_control_cooldown_remaining(&s, 60000) == 0);
    soil_control_sample(&s, true, 712, 60000);
    assert(s.moisture == 0 && s.requested && !s.running);
    assert(!soil_control_manual(&s, true, 31, 60000));
    assert(soil_control_manual(&s, true, 10, 60000));
    assert(!soil_control_manual(&s, true, 10, 60001));
    soil_control_tick(&s, 69999); assert(s.running);
    soil_control_tick(&s, 70000); assert(!s.running);
    assert(!soil_control_manual(&s, true, 10, 70001));
    soil_config_t c = s.config; c.version++; c.auto_mode = true;
    assert(!soil_control_configure(&s, &c, 70002));
    c.calibrated = true; assert(soil_control_configure(&s, &c, 70002));
    soil_control_sample(&s, true, 712, 130000); assert(s.running);
    soil_control_sample(&s, true, 294, 130500); assert(!s.running && s.moisture == 100);
    soil_control_sample(&s, true, 712, 190500); assert(s.running);
    soil_control_sample(&s, false, 0, 191000); assert(!s.running && !s.healthy);
    assert(!soil_control_manual(&s, true, 1, 300000));
    /* Manual starts are valid even at 100% moisture, after safety checks. */
    soil_control_init(&s, 0);
    soil_control_sample(&s, true, 294, 60000);
    assert(s.moisture == 100 && !s.requested);
    assert(soil_control_manual(&s, true, 1, 60000));
    assert(soil_control_cooldown_remaining(&s, 60000) == 0);
    soil_control_tick(&s, 61000);
    assert(soil_control_cooldown_remaining(&s, 61001) == 60);
    assert(!soil_control_manual(&s, true, 1, 61001));
    soil_control_init(&s, UINT32_MAX - 100000);
    soil_control_sample(&s, true, 712, UINT32_MAX - 500);
    assert(soil_control_manual(&s, true, 1, UINT32_MAX - 500));
    soil_control_tick(&s, 600); assert(!s.running);
    puts("soil safety tests passed");
    return 0;
}
