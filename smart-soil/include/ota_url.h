#ifndef OTA_URL_H
#define OTA_URL_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define OTA_URL_CAP 256U
#define OTA_MANIFEST_CAP 1024U
#define OTA_REQUEST_CAP 1024U

typedef struct {
    char version[32];
    char url[OTA_URL_CAP];
    char sha256[65];
    uint32_t size;
} ota_offer_t;

typedef enum {
    OTA_CHECK_ERROR = 0,
    OTA_CHECK_NONE = 1,
    OTA_CHECK_UPDATE = 2
} ota_check_result_t;

/* Strict https://authority/path check against the configured cloud origin.
 * Omitted port and explicit ":443" are equivalent; other ports are rejected.
 * Rejects userinfo, control characters, spaces, fragments and IPv6 literals.
 * On success *path_out points inside url at the leading '/'. */
bool ota_https_cloud_url(const char *url, size_t cap, const char *host, const char *port,
                         const char **path_out);
bool ota_version_newer(const char *candidate, const char *current);
bool ota_hex_digest(const char *text, unsigned char out[32]);
bool ota_offer_equal(const ota_offer_t *a, const ota_offer_t *b);
#endif
