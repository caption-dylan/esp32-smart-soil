#include "ota_url.h"
#include <stdio.h>
#include <string.h>

static int failures;
static void check(bool condition, const char *name)
{
    if (!condition) {
        printf("FAIL: %s\r\n", name);
        failures++;
    }
}
static bool origin_ok(const char *url, const char *host, const char *port, const char *expect_path)
{
    const char *path = NULL;
    bool ok = ota_https_cloud_url(url, OTA_URL_CAP, host, port, &path);
    return ok && (!expect_path || (path && strcmp(path, expect_path) == 0));
}
int main(void)
{
    const char *host = "cloud.example.com";
    const char *port = "443";
    check(origin_ok("https://cloud.example.com/api/firmware.bin", host, port, "/api/firmware.bin"),
          "omit 443 accepted");
    check(origin_ok("https://cloud.example.com:443/api/firmware.bin", host, port, "/api/firmware.bin"),
          "explicit 443 accepted");
    check(origin_ok("https://CLOUD.EXAMPLE.COM:443/api/firmware.bin?a=1", host, port,
                    "/api/firmware.bin?a=1"), "case-insensitive host and query");
    check(origin_ok("https://192.168.1.10/firmware.bin", "192.168.1.10", port, "/firmware.bin"),
          "IPv4 literal host");
    check(origin_ok("https://192.168.1.10:443/soil/api/v1/devices/dev-1/firmware/manifest",
                    "192.168.1.10", port, "/soil/api/v1/devices/dev-1/firmware/manifest"),
          "configured IPv4 manifest URL");

    check(!origin_ok("http://cloud.example.com/firmware.bin", host, port, NULL), "http rejected");
    check(!origin_ok("https://other.example.com/firmware.bin", host, port, NULL), "other host rejected");
    check(!origin_ok("https://cloud.example.com.evil.com/firmware.bin", host, port, NULL),
          "suffix host rejected");
    check(!origin_ok("https://cloud.example.com:8443/firmware.bin", host, port, NULL),
          "other port rejected");
    check(!origin_ok("https://cloud.example.com:0443/firmware.bin", host, port, NULL),
          "leading zero port rejected");
    check(!origin_ok("https://cloud.example.com:/firmware.bin", host, port, NULL),
          "empty port rejected");
    check(!origin_ok("https://cloud.example.com:443abc/firmware.bin", host, port, NULL),
          "non-numeric port rejected");
    check(!origin_ok("https://user@cloud.example.com/firmware.bin", host, port, NULL),
          "userinfo rejected");
    check(!origin_ok("https://cloud.example.com:443", host, port, NULL), "missing path rejected");
    check(!origin_ok("https://cloud.example.com:443/firmware.bin\r\nX-Injected: 1", host, port, NULL),
          "CRLF injection rejected");
    check(!origin_ok("https://cloud.example.com:443/firmware.bin#frag", host, port, NULL),
          "fragment rejected");
    check(!origin_ok("https://[::1]/firmware.bin", "[::1]", port, NULL), "IPv6 literal rejected");
    check(!origin_ok("https://cloud.example.com:443\\firmware.bin", host, port, NULL),
          "backslash rejected");
    check(!origin_ok("https://cloud.example.com:443/firmware.bin", host, "8443", NULL),
          "omitted port not equal to configured 8443");
    check(origin_ok("https://cloud.example.com:8443/firmware.bin", host, "8443", "/firmware.bin"),
          "explicit configured 8443 accepted");
    check(!origin_ok("https://cloud.example.com:443/firmware.bin", host, "8443", NULL),
          "443 not equal to configured 8443");

    check(ota_version_newer("2.6.1", "2.6.0"), "patch upgrade");
    check(ota_version_newer("3.0.0", "2.9.9"), "major upgrade");
    check(!ota_version_newer("2.6.0", "2.6.0"), "same version");
    check(!ota_version_newer("2.5.9", "2.6.0"), "older version");
    check(!ota_version_newer("2.6.0abc", "2.5.0"), "trailing garbage rejected");
    check(!ota_version_newer(" 2.6.0", "2.5.0"), "leading space rejected");
    check(!ota_version_newer("02.6.0", "2.5.0"), "leading zero rejected");
    check(!ota_version_newer("2.6", "2.5.0"), "missing patch rejected");

    unsigned char digest[32];
    check(ota_hex_digest(
              "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", digest) &&
          digest[0] == 0x01 && digest[31] == 0xef, "valid SHA256 hex");
    check(!ota_hex_digest("0123456789abcdef", digest), "short digest rejected");
    check(!ota_hex_digest(
              "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeg", digest),
          "non-hex digest rejected");

    ota_offer_t a = {.version = "2.6.1", .url = "https://cloud.example.com/a.bin",
                     .sha256 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                     .size = 656752U};
    ota_offer_t b = a;
    check(ota_offer_equal(&a, &b), "identical offers equal");
    b.size = 656753U;
    check(!ota_offer_equal(&a, &b), "size mismatch detected");
    b = a;
    strcpy(b.sha256, "1123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
    check(!ota_offer_equal(&a, &b), "digest mismatch detected");
    b = a;
    strcpy(b.version, "2.6.2");
    check(!ota_offer_equal(&a, &b), "version mismatch detected");

    printf("OTA URL tests: %s (failures=%d)\r\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
