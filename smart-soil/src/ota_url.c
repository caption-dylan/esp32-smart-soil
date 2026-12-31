#include "ota_url.h"
#include <string.h>

static bool port_span_value(const char *text, size_t len, uint16_t *out)
{
    if (!text || len == 0U || len > 5U || text[0] == '0') return false;
    uint32_t value = 0;
    for (size_t i = 0; i < len; i++) {
        if (text[i] < '0' || text[i] > '9') return false;
        value = value * 10U + (uint32_t)(text[i] - '0');
    }
    if (value == 0U || value > 65535U) return false;
    *out = (uint16_t)value;
    return true;
}
static bool configured_port_value(const char *port, uint16_t *out)
{
    if (!port || !*port) {
        *out = 443U;
        return true;
    }
    return port_span_value(port, strlen(port), out);
}
static bool host_char(char c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '.' || c == '-';
}
static bool host_equal(const char *url_host, size_t len, const char *configured)
{
    if (!configured || !*configured || len == 0U || len > 128U || strlen(configured) != len)
        return false;
    if (url_host[0] == '.' || url_host[len - 1U] == '.') return false;
    for (size_t i = 0; i < len; i++) {
        char a = url_host[i], b = configured[i];
        if (!host_char(a) || (i > 0U && a == '.' && url_host[i - 1U] == '.')) return false;
        if (a >= 'A' && a <= 'Z') a = (char)(a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = (char)(b - 'A' + 'a');
        if (a != b) return false;
    }
    return true;
}
bool ota_https_cloud_url(const char *url, size_t cap, const char *host, const char *port,
                         const char **path_out)
{
    if (!url || cap == 0U || cap > OTA_URL_CAP) return false;
    size_t len = strlen(url);
    if (len < 10U || len >= cap || strncmp(url, "https://", 8U) != 0) return false;
    const char *authority = url + 8U;
    const char *slash = strchr(authority, '/');
    if (!slash || slash == authority) return false;
    size_t authority_len = (size_t)(slash - authority);
    if (authority_len > 128U) return false;
    for (size_t i = 0; i < authority_len; i++) {
        char c = authority[i];
        if (c <= 0x20 || c == 0x7f || c == '@' || c == '[' || c == ']' || c == '\\') return false;
    }
    const char *colon = memchr(authority, ':', authority_len);
    size_t host_len = colon ? (size_t)(colon - authority) : authority_len;
    uint16_t url_port = 443U, configured_port = 0;
    if (!host_equal(authority, host_len, host) ||
        (colon && !port_span_value(colon + 1, authority_len - host_len - 1U, &url_port)) ||
        !configured_port_value(port, &configured_port) ||
        url_port != configured_port)
        return false;
    for (const char *p = slash; *p; p++) {
        unsigned char c = (unsigned char)*p;
        if (c <= 0x20 || c == 0x7f || c == '#' || c == '\\') return false;
    }
    if (path_out) *path_out = slash;
    return true;
}
static bool version_parts(const char *text, unsigned out[3])
{
    if (!text || !*text) return false;
    const char *p = text;
    for (unsigned i = 0; i < 3; i++) {
        if (i > 0U && *p++ != '.') return false;
        if (*p < '0' || *p > '9' || (*p == '0' && p[1] >= '0' && p[1] <= '9')) return false;
        unsigned v = 0;
        while (*p >= '0' && *p <= '9') {
            unsigned digit = (unsigned)(*p++ - '0');
            if (v > (4294967295U - digit) / 10U) return false;
            v = v * 10U + digit;
        }
        out[i] = v;
    }
    return *p == '\0';
}
bool ota_version_newer(const char *candidate, const char *current)
{
    unsigned a[3], b[3];
    if (!version_parts(candidate, a) || !version_parts(current, b)) return false;
    for (unsigned i = 0; i < 3; i++) {
        if (a[i] > b[i]) return true;
        if (a[i] < b[i]) return false;
    }
    return false;
}
bool ota_hex_digest(const char *text, unsigned char out[32])
{
    if (!text || !out || strlen(text) != 64U) return false;
    for (unsigned i = 0; i < 32U; i++) {
        unsigned a = 0, b = 0;
        char x = text[i * 2U], y = text[i * 2U + 1U];
        if (x >= '0' && x <= '9') a = (unsigned)(x - '0');
        else if (x >= 'a' && x <= 'f') a = (unsigned)(x - 'a' + 10);
        else if (x >= 'A' && x <= 'F') a = (unsigned)(x - 'A' + 10);
        else return false;
        if (y >= '0' && y <= '9') b = (unsigned)(y - '0');
        else if (y >= 'a' && y <= 'f') b = (unsigned)(y - 'a' + 10);
        else if (y >= 'A' && y <= 'F') b = (unsigned)(y - 'A' + 10);
        else return false;
        out[i] = (unsigned char)((a << 4) | b);
    }
    return true;
}
bool ota_offer_equal(const ota_offer_t *a, const ota_offer_t *b)
{
    return a && b && a->size == b->size &&
           strcmp(a->version, b->version) == 0 &&
           strcmp(a->url, b->url) == 0 &&
           strcmp(a->sha256, b->sha256) == 0;
}
