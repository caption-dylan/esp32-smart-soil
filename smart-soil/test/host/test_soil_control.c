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
    assert(soil_control_configure(&s, &c, 70002)); /* Factory calibration is sufficient. */
    soil_control_set_clock(&s,true,8*60,130000);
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
    assert(!soil_control_interactive(&s, true, 31, 61001));
    assert(soil_control_interactive(&s, true, 1, 61001));
    assert(!soil_control_interactive(&s, true, 1, 61002));
    soil_control_tick(&s, 62001); assert(!s.running);
    assert(soil_control_interactive(&s, true, 1, 62002));
    soil_control_sample(&s, false, 0, 62003); assert(!s.running);
    assert(!soil_control_interactive(&s, true, 1, 62004));
    soil_control_init(&s, UINT32_MAX - 100000);
    soil_control_sample(&s, true, 712, UINT32_MAX - 500);
    assert(soil_control_manual(&s, true, 1, UINT32_MAX - 500));
    soil_control_tick(&s, 600); assert(!s.running);
    /* Automatic watering must never start at noon, even when dry. */
    soil_control_init(&s,0);
    soil_config_t cfg=s.config;cfg.version++;cfg.auto_mode=true;cfg.calibrated=true;
    assert(soil_control_configure(&s,&cfg,0));
    soil_control_set_clock(&s,true,12*60,61000);
    soil_control_sample(&s,true,712,61000);
    assert(s.requested && !s.running);
    soil_control_set_clock(&s,true,8*60,61001);
    soil_control_sample(&s,true,712,61001);
    assert(s.running);
    /* At the end of the allowed interval stop automatic watering immediately. */
    soil_control_set_clock(&s,true,10*60,62000);
    assert(!s.running);
    /* Manual watering is still allowed outside the schedule. */
    soil_control_sample(&s,true,712,122000);
    assert(soil_control_manual(&s,true,1,122000));
    soil_control_set_clock(&s,false,0,122100);
    assert(s.running); /* A missing clock does not stop manual watering. */
    soil_control_tick(&s,123000);assert(!s.running);
    /* A missing clock must block all automatic starts, including on reboot. */
    soil_control_sample(&s,true,712,200000);
    assert(!s.running);
    soil_schedule_t schedule=soil_schedule_default();
    assert(soil_schedule_allowed(&schedule,6*60));
    assert(!soil_schedule_allowed(&schedule,12*60));
    assert(!soil_schedule_allowed(&schedule,21*60));
    schedule.morning_start=22*60;schedule.morning_end=2*60;
    assert(soil_schedule_allowed(&schedule,23*60));
    assert(soil_schedule_allowed(&schedule,1*60));
    schedule.enabled=false;
    assert(soil_schedule_allowed(&schedule,12*60));
    schedule.enabled=true;schedule.evening_start=schedule.evening_end;
    assert(!soil_schedule_valid(&schedule));
    /* Ideal 90%, tolerance 5 points: use a simple 0..1000 ADC scale. */
    soil_control_init(&s,0);
    soil_config_t band=s.config;band.version++;band.auto_mode=true;
    band.dry_raw=1000;band.wet_raw=0;band.threshold=85;band.hysteresis=10;
    assert(soil_control_configure(&s,&band,0));
    soil_control_set_clock(&s,true,8*60,60000);
    soil_control_sample(&s,true,151,60000);assert(s.running);
    soil_control_sample(&s,true,100,60200);assert(s.running);
    soil_control_sample(&s,true,60,60400);assert(s.running);
    soil_control_sample(&s,true,50,60600);assert(!s.running);
    soil_control_sample(&s,true,100,120600);assert(!s.running);
    soil_control_sample(&s,true,150,120800);assert(s.running);
    /* Regression: ideal 25.6%, tolerance 5 points. A timed stop must not
     * restart inside the band, even if the previous run began below 20.6%. */
    soil_control_init(&s,0);
    band=s.config;band.version++;band.auto_mode=true;
    band.dry_raw=1000;band.wet_raw=0;band.threshold=20.6;band.hysteresis=10;
    assert(soil_control_configure(&s,&band,0));
    soil_control_set_clock(&s,true,8*60,60000);
    soil_control_sample(&s,true,742,60000);assert(!s.running && !s.requested); /* 25.8 */
    soil_control_sample(&s,true,800,60200);assert(s.running && s.requested); /* 20 */
    soil_control_sample(&s,true,742,60400);assert(s.running); /* 25.8 */
    soil_control_tick(&s,70200);assert(!s.running && !s.requested);
    soil_control_sample(&s,true,800,70400);assert(!s.running && s.requested);
    soil_control_sample(&s,true,742,130200);assert(!s.running && !s.requested);
    soil_control_sample(&s,true,800,130400);assert(s.running);
    assert(soil_control_interactive(&s,false,0,130500));
    assert(!s.running && !s.requested);
    soil_control_sample(&s,true,742,190500);assert(!s.running && !s.requested);
    soil_control_sample(&s,true,800,190700);assert(s.running);
    soil_control_sample(&s,true,690,190900);assert(!s.running && !s.requested);
    /* Manual watering remains independent of the moisture band. */
    assert(soil_control_interactive(&s,true,1,191000));
    soil_control_sample(&s,true,690,191200);assert(s.running && s.manual);
    soil_control_tick(&s,192000);assert(!s.running);

    /* Unified deadline: identical cutoff for manual, interactive and auto starts,
     * honoring max_seconds and the 30 s hard limit with wrap-safe arithmetic. */
    soil_control_init(&s,0);
    soil_control_sample(&s,true,712,60000);
    assert(soil_control_manual(&s,true,10,60000));
    uint32_t gen=s.generation,deadline=soil_control_deadline_ms(&s);
    assert(deadline==70000U);
    soil_control_tick(&s,69999);assert(s.running);
    soil_control_tick(&s,70000);assert(!s.running && soil_control_deadline_ms(&s)==0);
    assert(s.generation>gen);
    assert(soil_control_interactive(&s,true,10,130000));
    assert(soil_control_deadline_ms(&s)==140000U);
    soil_control_tick(&s,140000);assert(!s.running);
    /* Maximum allowed duration is 30 s and cannot exceed the hard limit. */
    soil_config_t cap=s.config;cap.version++;cap.max_seconds=30;
    assert(soil_control_configure(&s,&cap,200000));
    soil_control_sample(&s,true,712,260000);
    assert(soil_control_manual(&s,true,30,260000));
    assert(soil_control_deadline_ms(&s)==290000U);
    soil_control_tick(&s,289999);assert(s.running);
    soil_control_tick(&s,290000);assert(!s.running);
    /* Wrap-safe deadline check. */
    soil_control_init(&s,UINT32_MAX-100000);
    soil_control_sample(&s,true,712,UINT32_MAX-500);
    assert(soil_control_manual(&s,true,1,UINT32_MAX-500));
    assert(soil_control_deadline_ms(&s)==499U);
    soil_control_tick(&s,498);assert(s.running);
    soil_control_tick(&s,500);assert(!s.running);

    /* Unified start lock: every start path blocked, stop always allowed,
     * unlock never replays a start or resets cooldown. */
    soil_control_init(&s,0);
    soil_control_sample(&s,true,712,60000);
    soil_control_set_clock(&s,true,8*60,60000);
    soil_control_lock(&s,SOIL_LOCK_RESET,60000);
    assert(soil_control_start_lock(&s)==SOIL_LOCK_RESET);
    assert(!soil_control_manual(&s,true,1,60000));
    assert(!soil_control_interactive(&s,true,1,60000));
    soil_config_t locked_cfg=s.config;locked_cfg.version++;locked_cfg.auto_mode=true;
    assert(soil_control_configure(&s,&locked_cfg,60000));
    assert(soil_control_start_lock(&s)==SOIL_LOCK_RESET);
    soil_control_sample(&s,true,712,130000);
    assert(!s.running);
    soil_control_unlock(&s,SOIL_LOCK_RESET);
    assert(soil_control_start_lock(&s)==0);
    assert(soil_control_interactive(&s,true,1,130000));
    soil_control_lock(&s,SOIL_LOCK_OTA|SOIL_LOCK_REBOOT,130500);
    assert(!s.running);
    assert(soil_control_start_lock(&s)==(SOIL_LOCK_OTA|SOIL_LOCK_REBOOT));
    assert(soil_control_interactive(&s,false,0,131000)); /* stop stays allowed */
    soil_control_unlock(&s,SOIL_LOCK_OTA);
    assert(!soil_control_manual(&s,true,1,131000)); /* REBOOT still locked */
    soil_control_unlock(&s,SOIL_LOCK_REBOOT);
    assert(soil_control_start_lock(&s)==0);
    assert(!soil_control_manual(&s,true,1,131000)); /* cooldown after forced stop */
    puts("soil safety tests passed");
    return 0;
}
