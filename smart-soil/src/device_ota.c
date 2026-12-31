#include "device_ota.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#ifndef DEVICE_CLOUD_PATH
#define DEVICE_CLOUD_PATH ""
#endif
#include "config.h"
#include "device_protocol.h"
#include "device_runtime.h"
#include "device_transport.h"
#include "device_http.h"
#include "device_time.h"
#include "ota_url.h"
#include "pump.h"
#include "esp_ota_ops.h"
#include "esp_partition.h"
#include "esp_system.h"
#include "nvs.h"
#include "mbedtls/sha256.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define OTA_GUARD_NS "otaguard"
#define OTA_GUARD_PENDING "pending"
#define OTA_GUARD_PREVIOUS "previous"
#define OTA_ROLLBACK_MS 180000U
#define OTA_DOWNLOAD_TIMEOUT_MS 600000U
#define OTA_NO_PROGRESS_TIMEOUT_MS 30000U
#define OTA_PROGRESS_STEP_PCT 10U

static ota_offer_t offer;
static bool available;
static ota_check_result_t last_check = OTA_CHECK_ERROR;

/* Phase contexts live on the heap so the soil_net task never nests a manifest
 * query, HTTP request buffer and TLS handshake in one large stack frame. */
typedef struct {
    ota_offer_t confirmed;
    device_tls_t *tls;
    device_binding_t *binding;
    char *request;
    char *body;
    mbedtls_sha256_context *sha;
    bool tls_ready;
} ota_ctx_t;

static void ota_diag(const char *stage)
{
    /* SDK 3.4: StackType_t is uint8_t, so high-water mark is in bytes. */
    printf("OTA DIAG %s: stack_hwm=%u free_heap=%u min_free_heap=%u\r\n",
           stage, (unsigned)uxTaskGetStackHighWaterMark(NULL),
           (unsigned)esp_get_free_heap_size(), (unsigned)esp_get_minimum_free_heap_size());
}
static bool elapsed_since(uint32_t start, uint32_t ms)
{
    return (uint32_t)(device_now_ms() - start) >= ms;
}
static void ota_ctx_free(ota_ctx_t *c);
static bool ota_ctx_alloc(ota_ctx_t *c, bool with_sha)
{
    memset(c, 0, sizeof *c);
    c->tls = calloc(1, sizeof *c->tls);
    c->binding = calloc(1, sizeof *c->binding);
    c->request = calloc(OTA_REQUEST_CAP, 1);
    c->body = calloc(OTA_MANIFEST_CAP, 1);
    if (with_sha) c->sha = calloc(1, sizeof *c->sha);
    if (!c->tls || !c->binding || !c->request || !c->body || (with_sha && !c->sha)) {
        ota_ctx_free(c);
        return false;
    }
    if (c->sha) mbedtls_sha256_init(c->sha);
    return true;
}
static void ota_ctx_close_tls(ota_ctx_t *c)
{
    if (c->tls_ready) {
        device_tls_close(c->tls);
        c->tls_ready = false;
    }
}
static void ota_ctx_free(ota_ctx_t *c)
{
    if (!c) return;
    ota_ctx_close_tls(c);
    if (c->sha) {
        mbedtls_sha256_free(c->sha);
        free(c->sha);
        c->sha = NULL;
    }
    if (c->binding) {
        memset(c->binding, 0, sizeof *c->binding);
        free(c->binding);
        c->binding = NULL;
    }
    if (c->request) {
        memset(c->request, 0, OTA_REQUEST_CAP);
        free(c->request);
        c->request = NULL;
    }
    if (c->body) {
        memset(c->body, 0, OTA_MANIFEST_CAP);
        free(c->body);
        c->body = NULL;
    }
    free(c->tls);
    c->tls = NULL;
}
static bool build_manifest_url(char *out, size_t cap, const device_binding_t *binding)
{
    if (!binding || !binding->device_id[0] || !binding->device_token[0] ||
        !DEVICE_CLOUD_HOST[0] || !DEVICE_CLOUD_CA_PEM[0]) return false;
    int n = snprintf(out, cap, "https://%s:%s%s/api/v1/devices/%s/firmware/manifest",
                     DEVICE_CLOUD_HOST, DEVICE_CLOUD_PORT, DEVICE_CLOUD_PATH, binding->device_id);
    const char *path = NULL;
    return n > 0 && (size_t)n < OTA_URL_CAP &&
           ota_https_cloud_url(out, OTA_URL_CAP, DEVICE_CLOUD_HOST, DEVICE_CLOUD_PORT, &path);
}
static bool ota_open_request(ota_ctx_t *c, const char *url, const char *method,
                             device_http_header_t *response)
{
    const char *path = NULL;
    if (!url || !c->binding || !c->binding->device_id[0] || !c->binding->device_token[0] ||
        !DEVICE_CLOUD_HOST[0] || !DEVICE_CLOUD_CA_PEM[0] ||
        !ota_https_cloud_url(url, OTA_URL_CAP, DEVICE_CLOUD_HOST, DEVICE_CLOUD_PORT, &path))
        return false;
    memset(c->request, 0, OTA_REQUEST_CAP);
    int n = snprintf(c->request, OTA_REQUEST_CAP,
                     "%s %s HTTP/1.1\r\nHost: %s:%s\r\nAuthorization: Bearer %s\r\n"
                     "X-Device-ID: %s\r\nAccept: application/json, application/octet-stream\r\n"
                     "Connection: close\r\n\r\n",
                     method, path, DEVICE_CLOUD_HOST, DEVICE_CLOUD_PORT,
                     c->binding->device_token, c->binding->device_id);
    if (n <= 0 || (size_t)n >= OTA_REQUEST_CAP) {
        memset(c->request, 0, OTA_REQUEST_CAP);
        return false;
    }
    device_tls_init(c->tls);
    c->tls_ready = true;
    bool ok = device_tls_cloud(c->tls) &&
              device_tls_write(c->tls, c->request, (size_t)n) &&
              device_http_header(c->tls, response, true);
    memset(c->request, 0, OTA_REQUEST_CAP);
    if (!ok) {
        printf("OTA request failed: method=%s\r\n", method);
        ota_ctx_close_tls(c);
    }
    return ok;
}
bool device_ota_check(void)
{
    ota_check_result_t result = OTA_CHECK_ERROR;
    ota_ctx_t c;
    if (!ota_ctx_alloc(&c, false)) {
        printf("OTA check allocation failed\r\n");
        ota_diag("check_alloc_fail");
        last_check = result;
        return false;
    }
    device_http_header_t response;
    if (!device_runtime_binding(c.binding) || c.binding->revoked ||
        !build_manifest_url(c.body, OTA_MANIFEST_CAP, c.binding))
        goto done;
    if (!ota_open_request(&c, c.body, "GET", &response)) {
        printf("OTA manifest request failed\r\n");
        goto done;
    }
    bool received = response.status == 200 && response.length >= 0 && !response.chunked &&
                    (size_t)response.length < OTA_MANIFEST_CAP &&
                    device_http_body(c.tls, &response, c.body, OTA_MANIFEST_CAP, true);
    printf("OTA manifest response: status=%d length=%d chunked=%d body=%s\r\n",
           response.status, response.length, response.chunked, received ? "OK" : "REJECTED");
    /* Release the 16 KiB TLS input buffer before cJSON parsing. */
    ota_ctx_close_tls(&c);
    if (!received) goto done;
    cJSON *json = device_json_parse(c.body);
    if (!json) {
        printf("OTA manifest JSON rejected\r\n");
        goto done;
    }
    const char *version = device_json_string(json, "version");
    const char *url = device_json_string(json, "url");
    const char *digest = device_json_string(json, "sha256");
    uint32_t size = 0;
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    unsigned char parsed_digest[32];
    const char *path = NULL;
    ota_offer_t next;
    memset(&next, 0, sizeof next);
    bool fields_ok = version && strlen(version) < sizeof next.version &&
                     url && ota_https_cloud_url(url, OTA_URL_CAP, DEVICE_CLOUD_HOST,
                                                DEVICE_CLOUD_PORT, &path) &&
                     device_json_uint(json, "size", target ? target->size : 0, &size) &&
                     size > 0 && digest && ota_hex_digest(digest, parsed_digest) && target;
    if (!fields_ok) {
        printf("OTA manifest invalid\r\n");
        cJSON_Delete(json);
        goto done;
    }
    if (ota_version_newer(version, SMART_SOIL_FIRMWARE_VERSION)) {
        strcpy(next.version, version);
        strcpy(next.url, url);
        strcpy(next.sha256, digest);
        next.size = size;
        offer = next;
        available = true;
        result = OTA_CHECK_UPDATE;
        printf("OTA available: version=%s size=%lu\r\n", offer.version, (unsigned long)offer.size);
    } else {
        available = false;
        memset(&offer, 0, sizeof offer);
        result = OTA_CHECK_NONE;
        printf("OTA no applicable update\r\n");
    }
    cJSON_Delete(json);
done:
    ota_ctx_free(&c);
    last_check = result;
    ota_diag("check_done");
    return result == OTA_CHECK_UPDATE;
}
bool device_ota_available(void) { return available; }
const char *device_ota_version(void) { return offer.version; }
uint32_t device_ota_size(void) { return offer.size; }
ota_check_result_t device_ota_last_check(void) { return last_check; }

static bool set_rollback_guard(uint8_t previous_subtype)
{
    nvs_handle h;
    if (nvs_open(OTA_GUARD_NS, NVS_READWRITE, &h) != ESP_OK) return false;
    esp_err_t r = nvs_set_u8(h, OTA_GUARD_PREVIOUS, previous_subtype);
    if (r == ESP_OK) r = nvs_set_u8(h, OTA_GUARD_PENDING, 1);
    if (r == ESP_OK) r = nvs_commit(h);
    nvs_close(h);
    if (r != ESP_OK) printf("OTA rollback guard save failed: %s\r\n", esp_err_to_name(r));
    return r == ESP_OK;
}
bool device_ota_confirm(void)
{
    nvs_handle h;
    if (nvs_open(OTA_GUARD_NS, NVS_READWRITE, &h) != ESP_OK) {
        printf("OTA confirm failed: NVS open\r\n");
        return false;
    }
    esp_err_t r = nvs_erase_key(h, OTA_GUARD_PENDING);
    if (r == ESP_ERR_NVS_NOT_FOUND) r = ESP_OK;
    if (r == ESP_OK) r = nvs_erase_key(h, OTA_GUARD_PREVIOUS);
    if (r == ESP_ERR_NVS_NOT_FOUND) r = ESP_OK;
    if (r == ESP_OK) r = nvs_commit(h);
    nvs_close(h);
    if (r != ESP_OK) {
        printf("OTA confirm failed: %s\r\n", esp_err_to_name(r));
        return false;
    }
    printf("OTA boot confirmed by cloud connection\r\n");
    return true;
}
static void rollback_task(void *arg)
{
    (void)arg;
    vTaskDelay(pdMS_TO_TICKS(OTA_ROLLBACK_MS));
    nvs_handle h;
    uint8_t pending = 0, previous = 0;
    if (nvs_open(OTA_GUARD_NS, NVS_READONLY, &h) != ESP_OK) {
        printf("OTA rollback guard: NVS open failed\r\n");
        vTaskDelete(NULL);
        return;
    }
    esp_err_t r = nvs_get_u8(h, OTA_GUARD_PENDING, &pending);
    if (r == ESP_OK && pending == 1) r = nvs_get_u8(h, OTA_GUARD_PREVIOUS, &previous);
    nvs_close(h);
    if (r != ESP_OK) {
        printf("OTA rollback guard: NVS read failed: %s\r\n", esp_err_to_name(r));
        vTaskDelete(NULL);
        return;
    }
    if (pending == 1) {
        const esp_partition_t *old = esp_partition_find_first(ESP_PARTITION_TYPE_APP, previous, NULL);
        if (old) {
            esp_err_t rc = esp_ota_set_boot_partition(old);
            if (rc == ESP_OK) {
                device_runtime_lock(SOIL_LOCK_REBOOT);
                printf("OTA health confirmation timed out; rolling back\r\n");
                esp_restart();
            }
            printf("OTA rollback failed to set boot partition: %s\r\n", esp_err_to_name(rc));
        } else printf("OTA rollback partition subtype %u not found\r\n", (unsigned)previous);
    }
    vTaskDelete(NULL);
}
void device_ota_boot_guard(void)
{
    nvs_handle h;
    uint8_t pending = 0;
    if (nvs_open(OTA_GUARD_NS, NVS_READONLY, &h) != ESP_OK) return;
    esp_err_t r = nvs_get_u8(h, OTA_GUARD_PENDING, &pending);
    nvs_close(h);
    if (r == ESP_OK && pending == 1 && xTaskCreate(rollback_task, "ota_guard", 2048, NULL, 2, NULL) != pdPASS)
        printf("OTA rollback guard task could not start\r\n");
}
bool device_ota_install(void)
{
    if (!available) return false;
    ota_ctx_t c;
    if (!ota_ctx_alloc(&c, true)) {
        printf("OTA install allocation failed\r\n");
        ota_diag("install_alloc_fail");
        return false;
    }
    c.confirmed = offer;
    /* OTA-05: keep every start path prohibited and the physical output off. */
    device_runtime_lock(SOIL_LOCK_OTA);
    soil_control_t state;
    device_runtime_snapshot(&state);
    if (!(device_runtime_start_lock() & SOIL_LOCK_OTA) || state.running || pump_is_running()) {
        printf("OTA install aborted: pump not safely stopped\r\n");
        ota_ctx_free(&c);
        return false;
    }
    /* Re-fetch the manifest in a separate phase before allocating TLS for download.
     * Refuse to install if the confirmed version/URL/size/digest changed. */
    (void)device_ota_check();
    if (!available || !ota_offer_equal(&offer, &c.confirmed)) {
        printf("OTA manifest changed after confirmation; re-confirmation required\r\n");
        available = false;
        memset(&offer, 0, sizeof offer);
        ota_ctx_free(&c);
        return false;
    }
    const esp_partition_t *target = esp_ota_get_next_update_partition(NULL);
    const esp_partition_t *running = esp_ota_get_running_partition();
    if (!target || !running || c.confirmed.size == 0 || c.confirmed.size > target->size) {
        printf("OTA target partition rejected: size=%lu\r\n", (unsigned long)c.confirmed.size);
        ota_ctx_free(&c);
        return false;
    }
    if (!device_runtime_binding(c.binding) || c.binding->revoked) {
        ota_ctx_free(&c);
        return false;
    }
    ota_diag("install_start");
    device_http_header_t response;
    if (!ota_open_request(&c, c.confirmed.url, "GET", &response)) {
        ota_ctx_free(&c);
        return false;
    }
    if (response.status != 200 || response.length < 0 ||
        (uint32_t)response.length != c.confirmed.size || response.chunked) {
        printf("OTA download response rejected: status=%d length=%d chunked=%d\r\n",
               response.status, response.length, response.chunked);
        ota_ctx_free(&c);
        return false;
    }
    esp_ota_handle_t handle = 0;
    esp_err_t rc = esp_ota_begin(target, c.confirmed.size, &handle);
    if (rc != ESP_OK) {
        printf("OTA begin failed: %s\r\n", esp_err_to_name(rc));
        ota_ctx_free(&c);
        return false;
    }
    bool begun = true;
    unsigned char expected[32], actual[32];
    if (mbedtls_sha256_starts_ret(c.sha, 0) != 0 ||
        !ota_hex_digest(c.confirmed.sha256, expected)) {
        printf("OTA SHA256 init failed\r\n");
        goto done;
    }
    uint32_t total = 0, started = device_now_ms(), last_progress = started, last_pct = 0;
    while (total < c.confirmed.size) {
        size_t chunk = (c.confirmed.size - total) > OTA_REQUEST_CAP ?
                       OTA_REQUEST_CAP : (size_t)(c.confirmed.size - total);
        int n = device_tls_read(c.tls, c.request, chunk);
        if (n == MBEDTLS_ERR_SSL_WANT_READ || n == MBEDTLS_ERR_SSL_WANT_WRITE ||
            n == MBEDTLS_ERR_SSL_TIMEOUT) {
            if (elapsed_since(last_progress, OTA_NO_PROGRESS_TIMEOUT_MS) ||
                elapsed_since(started, OTA_DOWNLOAD_TIMEOUT_MS)) {
                printf("OTA download timeout: total=%lu/%lu\r\n",
                       (unsigned long)total, (unsigned long)c.confirmed.size);
                goto done;
            }
            continue;
        }
        if (n <= 0 || (size_t)n > chunk) {
            printf("OTA download read failed: rc=%d total=%lu\r\n", n, (unsigned long)total);
            goto done;
        }
        if (mbedtls_sha256_update_ret(c.sha, (const unsigned char *)c.request, (size_t)n) != 0 ||
            esp_ota_write(handle, c.request, (size_t)n) != ESP_OK) {
            printf("OTA hash or flash write failed at %lu/%lu\r\n",
                   (unsigned long)total + (unsigned long)n, (unsigned long)c.confirmed.size);
            goto done;
        }
        total += (uint32_t)n;
        last_progress = device_now_ms();
        uint32_t pct = (uint32_t)(((uint64_t)total * 100U) / c.confirmed.size);
        if (pct >= last_pct + OTA_PROGRESS_STEP_PCT) {
            last_pct = (pct / OTA_PROGRESS_STEP_PCT) * OTA_PROGRESS_STEP_PCT;
            printf("OTA download progress=%u%% total=%lu/%lu\r\n", (unsigned)last_pct,
                   (unsigned long)total, (unsigned long)c.confirmed.size);
            ota_diag("download");
        }
    }
    if (mbedtls_sha256_finish_ret(c.sha, actual) != 0 ||
        memcmp(actual, expected, sizeof actual) != 0) {
        printf("OTA SHA256 verification failed\r\n");
        goto done;
    }
    /* esp_ota_end frees the handle regardless of result (SDK 3.4). */
    rc = esp_ota_end(handle);
    begun = false;
    if (rc != ESP_OK) {
        printf("OTA image validation failed: %s\r\n", esp_err_to_name(rc));
        goto done;
    }
    if (!set_rollback_guard(running->subtype)) goto done;
    rc = esp_ota_set_boot_partition(target);
    if (rc != ESP_OK) {
        printf("OTA boot partition switch failed: %s\r\n", esp_err_to_name(rc));
        (void)device_ota_confirm();
        goto done;
    }
    printf("OTA image verified; switching partition %u -> %u, rebooting\r\n",
           (unsigned)running->subtype, (unsigned)target->subtype);
    ota_diag("switch");
    ota_ctx_free(&c);
    esp_restart();
    return true;
done:
    if (begun) (void)esp_ota_end(handle);
    ota_ctx_free(&c);
    printf("OTA installation failed; current firmware retained\r\n");
    return false;
}

#else
bool device_ota_check(void){return false;}
bool device_ota_available(void){return false;}
const char *device_ota_version(void){return "";}
uint32_t device_ota_size(void){return 0;}
ota_check_result_t device_ota_last_check(void){return OTA_CHECK_ERROR;}
bool device_ota_install(void){return false;}
void device_ota_boot_guard(void){}
bool device_ota_confirm(void){return false;}
#endif
