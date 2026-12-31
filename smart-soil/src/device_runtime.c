#include "device_runtime.h"
#include "device_time.h"
#include "config.h"
#include "adc.h"
#include "pump.h"
#include "esp_system.h"
#include "nvs.h"
#include "nvs_flash.h"
#include <stdio.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#define STORE_MAGIC 0x534f494cU
#define STORE_FORMAT 1U
/* ESP-IDF NVS blob: atomic commit and CRC; no legacy raw flash sector writes. */
#define STORE_NAMESPACE "smartsoil"
#define STORE_KEY "binding"
#define STORE_SCHEDULE_KEY "schedule"
#define STORE_POWER_KEY "power_mode"
/* Keep old NVS binding layout/CRC unchanged; schedule uses an independent key.
 * Changes to both keys are committed together for config updates. */
#define SCHEDULE_MAGIC 0x53434844U
typedef struct {
    uint32_t magic, version;
    soil_schedule_t schedule;
    uint32_t crc;
} schedule_record_t;

typedef struct {
    uint32_t magic, format;
    device_binding_t binding;
    soil_config_t config;
    uint32_t next_start;
    char starts[DEVICE_RECENT][DEVICE_ID_CAP];
    uint32_t crc;
} record_t;
typedef char record_size_check[(sizeof(record_t) % 4 == 0 && sizeof(record_t) < 4096) ? 1 : -1];

typedef struct { char id[DEVICE_ID_CAP]; device_result_t result; } recent_t;
static record_t record;
static soil_control_t soil;
static recent_t recent[DEVICE_RECENT];
static unsigned recent_next;
static SemaphoreHandle_t mutex;
static bool storage_ok;
static device_power_mode_t power_mode=DEVICE_POWER_SMART;
static TaskHandle_t control_task;
static volatile uint32_t last_wake_ms;
static uint32_t max_stop_overrun_ms;

uint32_t device_now_ms(void) { return (uint32_t)xTaskGetTickCount() * portTICK_PERIOD_MS; }

static uint32_t crc32(const void *data, size_t n)
{
    const unsigned char *p = data;
    uint32_t crc = ~0U;
    while (n--) {
        crc ^= *p++;
        for (unsigned i = 0; i < 8; i++) crc = (crc >> 1) ^ (0xedb88320U & (0U - (crc & 1U)));
    }
    return ~crc;
}
 static bool text_ok(const char *s, size_t n) { return memchr(s, 0, n) != NULL; }
static bool id_ok(const char *s)
{
    if (!s || !*s || strlen(s) >= DEVICE_ID_CAP) return false;
    for (; *s; s++) if (!((*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') ||
        (*s >= '0' && *s <= '9') || *s == '-' || *s == '_')) return false;
    return true;
}
static bool binding_ok(const device_binding_t *b)
{
    return text_ok(b->ssid, sizeof b->ssid) && text_ok(b->password, sizeof b->password) &&
        text_ok(b->session_id, sizeof b->session_id) && text_ok(b->claim_token, sizeof b->claim_token) &&
        text_ok(b->device_id, sizeof b->device_id) && text_ok(b->device_token, sizeof b->device_token) &&
        text_ok(b->local_token, sizeof b->local_token);
}
static void lock(void) { xSemaphoreTake(mutex, portMAX_DELAY); }
static void unlock(void) { xSemaphoreGive(mutex); }
/* Notify outside the state mutex to avoid lock-order inversion with the control task. */
static void wake_control(void)
{
    TaskHandle_t task;
    lock();
    task = (control_task && control_task != xTaskGetCurrentTaskHandle()) ? control_task : NULL;
    if (task) last_wake_ms = device_now_ms();
    unlock();
    if (task) (void)xTaskNotify(task, DEVICE_NOTIFY_WAKE, eSetBits);
}
void device_runtime_notify_control(void) { wake_control(); }
void device_runtime_control_attach(TaskHandle_t task)
{
    pump_deadline_attach(task, DEVICE_NOTIFY_DEADLINE);
    lock(); control_task = task; unlock();
}
TaskHandle_t device_runtime_control_task(void) { TaskHandle_t task; lock(); task = control_task; unlock(); return task; }
uint32_t device_runtime_last_wake_ms(void) { return last_wake_ms; }
device_power_mode_t device_runtime_power_mode(void)
{
    lock(); device_power_mode_t mode=power_mode; unlock(); return mode;
}
bool device_runtime_set_power_mode(device_power_mode_t mode)
{
    if(mode!=DEVICE_POWER_NORMAL && mode!=DEVICE_POWER_SMART && mode!=DEVICE_POWER_SUPER)return false;
    lock(); bool ok=false;
    if(storage_ok && !record.binding.revoked){
        if(mode==power_mode)ok=true;
        else {
            nvs_handle handle;
            if(nvs_open(STORE_NAMESPACE,NVS_READWRITE,&handle)==ESP_OK){
                ok=nvs_set_u8(handle,STORE_POWER_KEY,(uint8_t)mode)==ESP_OK && nvs_commit(handle)==ESP_OK;
                nvs_close(handle);
                if(ok)power_mode=mode;
            }
        }
    }
    unlock(); wake_control(); return ok;
}
static uint32_t effective_lock(void)
{
    uint32_t mask = soil.start_lock;
    if (!storage_ok || record.binding.revoked) mask |= SOIL_LOCK_STORAGE;
    if (!pump_guard_ready()) mask |= SOIL_LOCK_GUARD;
    return mask;
}
static void record_stop_overrun(uint32_t now)
{
    if (!soil.running) return;
    int32_t overshoot = (int32_t)(now - soil.deadline_ms);
    if (overshoot > 0 && (uint32_t)overshoot > max_stop_overrun_ms)
        max_stop_overrun_ms = (uint32_t)overshoot;
}
static void apply_output(void)
{
    uint32_t now = device_now_ms();
    record_stop_overrun(now);
    if (soil.running) {
        uint32_t lock_mask = effective_lock();
        if (lock_mask != 0 || !pump_set_running(true, soil.deadline_ms)) {
            soil_control_lock(&soil, lock_mask ? lock_mask : SOIL_LOCK_GUARD, now);
            pump_set_running(false, 0);
        } else if (!pump_is_running()) {
            soil_control_stop(&soil, now);
            soil.stopped_ms = now;
        }
    } else {
        pump_set_running(false, 0);
    }
}
static void stop_locked(void)
{
    uint32_t now = device_now_ms();
    soil_control_stop(&soil, now);
    soil.stopped_ms = now;
    apply_output();
}
void device_runtime_lock(uint32_t reasons)
{
    if (!reasons) return;
    lock();
    uint32_t now = device_now_ms();
    record_stop_overrun(now);
    soil_control_lock(&soil, reasons, now);
    apply_output();
    unlock();
    wake_control();
}
void device_runtime_unlock(uint32_t reasons)
{
    lock(); soil_control_unlock(&soil, reasons); unlock();
    wake_control();
}
uint32_t device_runtime_start_lock(void)
{
    lock(); uint32_t mask = effective_lock(); unlock(); return mask;
}
void device_runtime_deadline_trip(void)
{
    lock();
    uint32_t now = device_now_ms();
    record_stop_overrun(now);
    soil_control_stop(&soil, now);
    soil.stopped_ms = now;
    apply_output();
    unlock();
    wake_control();
}
uint32_t device_runtime_max_stop_overrun_ms(void)
{
    lock(); uint32_t value = max_stop_overrun_ms; max_stop_overrun_ms = 0; unlock(); return value;
}
uint32_t device_runtime_hardware_trips(void) { return pump_guard_trips(); }
static bool persist(record_t *next, const soil_schedule_t *schedule)
{
    nvs_handle handle;
    if (nvs_open(STORE_NAMESPACE, NVS_READWRITE, &handle) != ESP_OK) return false;
    next->magic = STORE_MAGIC;
    next->format = STORE_FORMAT;
    next->crc = crc32(next, offsetof(record_t, crc));
    esp_err_t result=nvs_set_blob(handle,STORE_KEY,next,sizeof *next);
    if(result==ESP_OK && schedule) {
        schedule_record_t entry={0};
        entry.magic=SCHEDULE_MAGIC;
        entry.version=next->config.version;
        entry.schedule=*schedule;
        entry.crc=crc32(&entry,offsetof(schedule_record_t,crc));
        result=nvs_set_blob(handle,STORE_SCHEDULE_KEY,&entry,sizeof entry);
    }
    if(result==ESP_OK && !next->binding.device_id[0]) {
        result=nvs_erase_key(handle,STORE_POWER_KEY);
        if(result==ESP_ERR_NVS_NOT_FOUND)result=ESP_OK;
    }
    if(result==ESP_OK)result=nvs_commit(handle);
    nvs_close(handle);
    if (result != ESP_OK) return false;
    record = *next;
    if(!next->binding.device_id[0])power_mode=DEVICE_POWER_SMART;
    return true;
}
static void load_schedule(nvs_handle handle)
{
    schedule_record_t entry={0};
    size_t size=sizeof entry;
    esp_err_t result=nvs_get_blob(handle,STORE_SCHEDULE_KEY,&entry,&size);
    if(result==ESP_ERR_NVS_NOT_FOUND)return; /* Existing binding keeps safe defaults */
    if(result!=ESP_OK || size!=sizeof entry || entry.magic!=SCHEDULE_MAGIC ||
       entry.crc!=crc32(&entry,offsetof(schedule_record_t,crc)) ||
       !soil_schedule_valid(&entry.schedule) ||
       entry.version>record.config.version) {
        soil.schedule_valid=false; /* Allow connection for repair, block auto starts */
        printf("Watering schedule invalid: automatic pump disabled\r\n");
        return;
    }
    soil.schedule=entry.schedule;
    soil.schedule_valid=true;
}
static void update_clock(uint32_t now)
{
#ifdef SMART_SOIL_PROVISIONED
    uint16_t minute=0;
    bool valid=device_time_local_minute(soil.schedule.utc_offset_minutes,&minute);
    soil_control_set_clock(&soil,valid,minute,now);
#else
    soil_control_set_clock(&soil,false,0,now);
#endif
}
bool device_runtime_init(void)
{
    if (!pump_init()) return false;
    mutex = xSemaphoreCreateMutex();
    if (!mutex) return false;
    soil_control_init(&soil, device_now_ms());
    esp_err_t initialized = nvs_flash_init();
    storage_ok = initialized == ESP_OK;
    /* Never auto-erase NVS on an initialization or schema error. */
    if (storage_ok) {
        nvs_handle handle;
        esp_err_t result = nvs_open(STORE_NAMESPACE, NVS_READWRITE, &handle);
        if (result == ESP_OK) {
            size_t length = sizeof record;
            result = nvs_get_blob(handle, STORE_KEY, &record, &length);
            if (result == ESP_OK) {
                storage_ok = length == sizeof record && record.magic == STORE_MAGIC &&
                    record.format == STORE_FORMAT && record.crc == crc32(&record, offsetof(record_t, crc)) &&
                    binding_ok(&record.binding) && soil_config_valid(&record.config);
                for (unsigned i=0; i<DEVICE_RECENT; i++)
                    storage_ok = storage_ok && text_ok(record.starts[i], sizeof record.starts[i]);
                if (storage_ok) {
                    if(record.binding.device_id[0] && !record.binding.revoked)
                        soil.config=record.config;
                    load_schedule(handle);
                    uint8_t saved_mode;
                    if(record.binding.device_id[0] && !record.binding.revoked &&
                       nvs_get_u8(handle,STORE_POWER_KEY,&saved_mode)==ESP_OK && saved_mode<=DEVICE_POWER_SUPER)
                        power_mode=(device_power_mode_t)saved_mode;
                }
            } else if (result != ESP_ERR_NVS_NOT_FOUND) storage_ok = false;
            nvs_close(handle);
        } else storage_ok = false;
    }
    if (!storage_ok) printf("NVS unavailable or record invalid; networking and pump starts disabled\r\n");
    if (record.magic != STORE_MAGIC || !storage_ok) {
        memset(&record, 0, sizeof record);
        record.config = soil.config;
    }
    if (record.binding.revoked) soil.config.auto_mode = false;
    soil.start_lock = effective_lock();
    apply_output();
    return true;
}
void device_runtime_sample(void)
{
    uint16_t raw = 0;
    bool healthy = soil_adc_read(&raw);
    lock();
    uint32_t now=device_now_ms();
    update_clock(now);
    soil.start_lock = effective_lock();
    soil_control_sample(&soil, healthy, raw, now);
    apply_output();
    unlock();
}
void device_runtime_tick(void)
{
    lock(); uint32_t now=device_now_ms(); update_clock(now);
    soil.start_lock = effective_lock();
    soil_control_tick(&soil,now); apply_output(); unlock();
}
void device_runtime_snapshot(soil_control_t *out) { lock(); *out = soil; unlock(); }
bool device_runtime_binding(device_binding_t *out)
{
    lock(); *out = record.binding; bool ok = storage_ok; unlock(); return ok;
}
bool device_runtime_provision(const device_binding_t *next)
{
    if (!binding_ok(next) || !next->ssid[0] || !id_ok(next->session_id) ||
        strlen(next->claim_token) < 32 || strlen(next->local_token) < 32 ||
        next->device_id[0] || next->device_token[0] || next->revoked) return false;
    lock();
    bool ok = false;
    if (storage_ok && !record.binding.device_id[0] && !record.binding.revoked) {
        stop_locked();
        record_t *n = malloc(sizeof *n);
        if (n) { *n = record; n->binding = *next; ok = persist(n,NULL); memset(n,0,sizeof *n); free(n); }
    }
    unlock(); if (ok) wake_control(); return ok;
}
bool device_runtime_register(const char *id, const char *token)
{
    if (!id_ok(id) || !token || strlen(token) < 32 || strlen(token) >= DEVICE_TOKEN_CAP) return false;
    lock(); bool ok = false;
    if (storage_ok && record.binding.session_id[0] && !record.binding.device_id[0]) {
        stop_locked();
        record_t *n = malloc(sizeof *n);
        if (n) {
            *n = record;
            strcpy(n->binding.device_id, id); strcpy(n->binding.device_token, token);
            memset(n->binding.session_id, 0, sizeof n->binding.session_id);
            memset(n->binding.claim_token, 0, sizeof n->binding.claim_token);
            ok = persist(n,NULL); memset(n,0,sizeof *n); free(n);
        }
    }
    unlock(); if (ok) wake_control(); return ok;
}
static bool clear_binding(bool revoke, bool only_pending)
{
    lock(); bool ok = false;
    if (!only_pending || !record.binding.device_id[0]) {
        stop_locked();
        soil_control_init(&soil, device_now_ms());
        memset(recent,0,sizeof recent); recent_next=0;
        record_t *n = calloc(1,sizeof *n);
        if (n) {
            n->config = soil.config; n->binding.revoked = revoke;
            ok = persist(n,&soil.schedule); memset(n,0,sizeof *n); free(n);
        }
        if (ok) storage_ok = true;
        else {
            storage_ok = false;
            memset(&record.binding,0,sizeof record.binding); record.binding.revoked=true;
            soil_control_lock(&soil, SOIL_LOCK_STORAGE, device_now_ms());
        }
        soil.start_lock = effective_lock();
    }
    unlock(); wake_control(); return ok;
}
bool device_runtime_cancel(void) { return clear_binding(false, true); }
void device_runtime_revoke(void) { (void)clear_binding(true, false); }
bool device_runtime_reset(void) { return clear_binding(false, false); }
void device_runtime_stop(void) { lock(); stop_locked(); unlock(); wake_control(); }

static bool find_locked(const char *id, device_result_t *out)
{
    for (unsigned i=0; i<DEVICE_RECENT; i++)
        if (recent[i].id[0] && strcmp(recent[i].id,id)==0) { *out=recent[i].result; return true; }
    for (unsigned i=0; i<DEVICE_RECENT; i++)
        if (record.starts[i][0] && strcmp(record.starts[i],id)==0) { *out=DEVICE_CONFLICT; return true; }
    return false;
}
static void remember(const char *id, device_result_t result)
{
    recent_t *r=&recent[recent_next++ % DEVICE_RECENT];
    strcpy(r->id,id); r->result=result;
}
bool device_runtime_command_status(const char *id, device_result_t *out)
{
    if (!id_ok(id)) return false;
    lock(); bool found=find_locked(id,out); unlock(); return found;
}
device_result_t device_runtime_pump(const char *id, bool enabled, uint32_t seconds, bool interactive)
{
    if (!id_ok(id)) return DEVICE_INVALID;
    lock(); device_result_t result;
    if (find_locked(id,&result)) { unlock(); return result; }
    if (!storage_ok || record.binding.revoked || !record.binding.device_id[0]) result=DEVICE_STORAGE;
    else if (!enabled) {
        soil_control_manual(&soil,false,0,device_now_ms()); apply_output(); result=DEVICE_OK;
    } else if (effective_lock() != 0) {
        uint32_t lock_mask = effective_lock();
        result = (lock_mask & SOIL_LOCK_STORAGE) ? DEVICE_STORAGE : DEVICE_SAFETY;
    } else {
        soil.start_lock = 0;
        soil_control_t candidate = soil;
        if (!(interactive ? soil_control_interactive(&candidate,true,seconds,device_now_ms()) :
                            soil_control_manual(&candidate,true,seconds,device_now_ms()))) result=DEVICE_SAFETY;
        else {
            /* Persist start identity before activating output, including across reboot. */
            record_t *n = malloc(sizeof *n);
            if (!n) result=DEVICE_STORAGE;
            else {
                *n=record; strcpy(n->starts[n->next_start++ % DEVICE_RECENT],id);
                if (!persist(n,NULL)) result=DEVICE_STORAGE;
                else {
                    soil=candidate; soil.started_ms=device_now_ms();
                    soil.deadline_ms=soil.started_ms+soil.duration_ms;
                    apply_output();
                    result=pump_is_running()?DEVICE_OK:DEVICE_SAFETY;
                }
                memset(n,0,sizeof *n); free(n);
            }
        }
    }
    remember(id,result); unlock(); wake_control(); return result;
}
device_result_t device_runtime_config(const char *id,const soil_config_t *cfg,const soil_schedule_t *schedule)
{
    if (!id_ok(id) || !soil_config_valid(cfg) || !soil_schedule_valid(schedule)) return DEVICE_INVALID;
    lock(); device_result_t result;
    if (find_locked(id,&result)) { unlock(); return result; }
    if (!storage_ok || record.binding.revoked || !record.binding.device_id[0]) result=DEVICE_STORAGE;
    else if (cfg->version <= soil.config.version) result=DEVICE_CONFLICT;
    else {
        stop_locked();
        soil_control_t candidate=soil;
        if (!soil_control_configure(&candidate,cfg,device_now_ms())) result=DEVICE_INVALID;
        else {
            record_t *n=malloc(sizeof *n);
            if (!n) result=DEVICE_STORAGE;
            else {
                *n=record; n->config=*cfg;
                if (!persist(n,schedule)) result=DEVICE_STORAGE;
                else {soil=candidate;soil.schedule=*schedule;soil.schedule_valid=true;result=DEVICE_OK;}
                memset(n,0,sizeof *n); free(n);
            }
        }
    }
    remember(id,result); unlock(); wake_control(); return result;
}
