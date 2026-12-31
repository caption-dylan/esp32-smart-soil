#include "soil_control.h"
#include "config.h"
#include <string.h>
#include <math.h>

static uint32_t elapsed(uint32_t now, uint32_t then) { return now - then; }

soil_schedule_t soil_schedule_default(void)
{
    return (soil_schedule_t){
        .morning_start=6*60, .morning_end=10*60,
        .evening_start=17*60, .evening_end=21*60,
        .utc_offset_minutes=480, .enabled=true
    };
}
bool soil_schedule_valid(const soil_schedule_t *s)
{
    return s && s->morning_start<1440 && s->morning_end<1440 &&
        s->evening_start<1440 && s->evening_end<1440 &&
        s->morning_start!=s->morning_end && s->evening_start!=s->evening_end &&
        s->utc_offset_minutes>=-720 && s->utc_offset_minutes<=840;
}
static bool in_window(uint16_t minute,uint16_t begin,uint16_t end)
{
    return begin<end ? minute>=begin && minute<end :
        minute>=begin || minute<end;
}
bool soil_schedule_allowed(const soil_schedule_t *s,uint16_t minute)
{
    if (!soil_schedule_valid(s) || minute>=1440) return false;
    if (!s->enabled) return true;
    return in_window(minute,s->morning_start,s->morning_end) ||
           in_window(minute,s->evening_start,s->evening_end);
}
static bool automatic_allowed(const soil_control_t *s)
{
    return s->schedule_valid && s->clock_valid &&
           soil_schedule_allowed(&s->schedule,s->local_minute);
}

void soil_control_init(soil_control_t *s, uint32_t now)
{
    memset(s, 0, sizeof(*s));
    s->schedule=soil_schedule_default();
    s->schedule_valid=true;
    s->config.version = 1;
    s->config.dry_raw = SOIL_DRY_RAW;
    s->config.wet_raw = SOIL_WET_RAW;
    s->config.threshold = 30;
    s->config.hysteresis = 10;
    s->config.max_seconds = 10;
    s->config.cooldown_seconds = 60;
    s->config.report_seconds = 5;
    s->stopped_ms = now;
}

bool soil_config_valid(const soil_config_t *c)
{
    return c && c->version > 0 && c->dry_raw <= 1023 &&
        c->wet_raw <= 1023 && c->dry_raw >= c->wet_raw + 20 &&
        isfinite(c->threshold) && isfinite(c->hysteresis) &&
        c->threshold >= 0 && c->threshold < 100 && c->hysteresis >= 1 &&
        c->threshold + c->hysteresis <= 100 &&
        c->max_seconds >= 1 && c->max_seconds <= 30 &&
        c->cooldown_seconds >= 30 && c->cooldown_seconds <= 86400 &&
        c->report_seconds >= 2 && c->report_seconds <= 300;
}

void soil_control_stop(soil_control_t *s, uint32_t now)
{
    if (s->running) s->stopped_ms = now;
    s->running = false;
    s->requested = false;
    s->manual = false;
    s->duration_ms = 0;
    s->deadline_ms = 0;
    s->generation++;
}

uint32_t soil_control_deadline_ms(const soil_control_t *s) { return s->deadline_ms; }
uint32_t soil_control_generation(const soil_control_t *s) { return s->generation; }
uint32_t soil_control_start_lock(const soil_control_t *s) { return s->start_lock; }

void soil_control_lock(soil_control_t *s, uint32_t reasons, uint32_t now)
{
    s->start_lock |= reasons;
    soil_control_stop(s, now);
    s->stopped_ms = now; /* Prevent immediate automatic restart after unlock. */
}

void soil_control_unlock(soil_control_t *s, uint32_t reasons)
{
    s->start_lock &= ~reasons;
}

bool soil_control_configure(soil_control_t *s, const soil_config_t *c, uint32_t now)
{
    if (!soil_config_valid(c) || c->version <= s->config.version) return false;
    soil_control_stop(s, now);
    s->config = *c;
    s->requested = false;
    s->healthy = false; /* Require a new sample under the new calibration. */
    return true;
}

/* Remaining cooldown in whole seconds, rounded up. A running pump is not cooling down. */
uint32_t soil_control_cooldown_remaining(const soil_control_t *s, uint32_t now)
{
    uint32_t limit = s->config.cooldown_seconds * 1000U;
    uint32_t passed = elapsed(now, s->stopped_ms);
    return s->running || passed >= limit ? 0U : (limit - passed + 999U) / 1000U;
}

static bool can_start(const soil_control_t *s, uint32_t now)
{
    return PUMP_ENABLED && s->start_lock == 0 && s->healthy && !s->running &&
        soil_control_cooldown_remaining(s, now) == 0;
}

static bool deadline_reached(const soil_control_t *s, uint32_t now)
{
    return (int32_t)(now - s->deadline_ms) >= 0;
}

static void start(soil_control_t *s, uint32_t seconds, bool manual, uint32_t now)
{
    uint32_t limit = s->config.max_seconds;
    if (limit > SOIL_PUMP_HARD_LIMIT_MS / 1000U) limit = SOIL_PUMP_HARD_LIMIT_MS / 1000U;
    if (seconds < 1U || seconds > limit) return;
    s->started_ms = now;
    s->duration_ms = seconds * 1000U;
    s->deadline_ms = now + s->duration_ms;
    s->generation++;
    s->manual = manual;
    s->running = true;
}

static bool command_pump(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now, bool interactive)
{
    if (!enabled) {
        soil_control_stop(s, now);
        s->stopped_ms = now; /* Prevent immediate automatic restart. */
        return true;
    }
    if (!PUMP_ENABLED || s->start_lock != 0 || !s->healthy || s->running ||
        (!interactive && !can_start(s, now)) || seconds < 1 || seconds > s->config.max_seconds) return false;
    start(s, seconds, true, now);
    return s->running;
}

bool soil_control_manual(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now)
{
    return command_pump(s, enabled, seconds, now, false);
}
bool soil_control_interactive(soil_control_t *s, bool enabled, uint32_t seconds, uint32_t now)
{
    return command_pump(s, enabled, seconds, now, true);
}
void soil_control_set_clock(soil_control_t *s, bool valid, uint16_t minute, uint32_t now)
{
    s->clock_valid=valid && minute<1440;
    if (s->clock_valid) s->local_minute=minute;
    if (s->running && (s->start_lock != 0 || (!s->manual && !automatic_allowed(s)))) soil_control_stop(s,now);
}
void soil_control_tick(soil_control_t *s, uint32_t now)
{
    if (s->running && (s->start_lock != 0 || !s->healthy || (!s->manual && !automatic_allowed(s)) ||
        deadline_reached(s, now))) soil_control_stop(s, now);
}

void soil_control_sample(soil_control_t *s, bool healthy, uint16_t raw, uint32_t now)
{
    s->healthy = healthy && raw <= 1023;
    if (!s->healthy) {
        s->requested = false;
        soil_control_stop(s, now);
        return;
    }
    s->raw = raw;
    if (raw >= s->config.dry_raw) s->moisture = 0;
    else if (raw <= s->config.wet_raw) s->moisture = 100;
    else s->moisture = (s->config.dry_raw - raw) * 100.0 /
                                      (s->config.dry_raw - s->config.wet_raw);
    /* Apply time and safety stops before deciding whether a fresh start is needed.
     * Hysteresis holds only during an actual automatic run, never across cooldown. */
    soil_control_tick(s, now);
    if (s->running && !s->manual)
        s->requested = s->moisture < s->config.threshold + s->config.hysteresis;
    else
        s->requested = s->moisture <= s->config.threshold;
    if (!s->config.auto_mode || !s->requested || !automatic_allowed(s)) {
        if (s->running && !s->manual) soil_control_stop(s, now);
    } else if (can_start(s, now)) start(s, s->config.max_seconds, false, now);
}
