#!/usr/bin/env bash
set -euo pipefail
build="${1:?build directory required}"
firmware_root="$(cd "$(dirname "$0")/.." && pwd)"
[[ -f "$build/sdkconfig" && -f "$build/smart-soil.elf" ]]
grep -Fxq CONFIG_PARTITION_TABLE_TWO_OTA=y "$build/sdkconfig" || { echo "Dual OTA partition table is required" >&2; exit 1; }
if [[ -f "$build/smart-soil.bin" ]]; then
    image_size=$(wc -c < "$build/smart-soil.bin" | tr -d " ")
    (( image_size > 0 && image_size <= 983040 )) || { echo "Firmware image exceeds the 960KB OTA slot: $image_size bytes" >&2; exit 1; }
fi
for option in CONFIG_MBEDTLS_HAVE_TIME_DATE=y CONFIG_MBEDTLS_GCM_C=y CONFIG_MBEDTLS_ECDH_C=y CONFIG_MBEDTLS_ECDSA_C=y CONFIG_MBEDTLS_KEY_EXCHANGE_ECDHE_RSA=y CONFIG_MBEDTLS_KEY_EXCHANGE_ECDHE_ECDSA=y CONFIG_MBEDTLS_ECP_DP_SECP384R1_ENABLED=y CONFIG_MBEDTLS_SSL_IN_CONTENT_LEN=16384 CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN=2048; do
    grep -Fxq "$option" "$build/sdkconfig" || { echo "Missing TLS setting: $option" >&2; exit 1; }
done
if grep -Fxq CONFIG_MBEDTLS_DYNAMIC_BUFFER=y "$build/sdkconfig"; then
    echo "Unsafe SDK dynamic TLS wrappers must be disabled" >&2; exit 1
fi
if grep -Fxq CONFIG_MBEDTLS_DYNAMIC_FREE_PEER_CERT=y "$build/sdkconfig"; then
    echo "Peer certificate must be retained for pin validation" >&2; exit 1
fi
if grep -Fxq CONFIG_NEWLIB_NANO_FORMAT=y "$build/sdkconfig"; then
    echo "Full newlib required for cJSON numeric serialization" >&2; exit 1
fi
symbols="$(mktemp)"
trap 'rm -f "$symbols"' EXIT
xtensa-lx106-elf-nm --defined-only "$build/smart-soil.elf" > "$symbols"
# Assert actual linked algorithms, not just header declarations.
if [[ -f "$firmware_root/include/device_secrets.h" ]]; then
    # The public standalone ECDSA verify API may be garbage-collected.
    for symbol in mbedtls_ecdh_compute_shared mbedtls_gcm_crypt_and_tag mbedtls_ssl_conf_ciphersuites mbedtls_ssl_setup mbedtls_ssl_read mbedtls_ssl_write; do
        grep -Eq "[[:space:]]$symbol$" "$symbols" || { echo "Missing linked TLS function: $symbol" >&2; exit 1; }
    done
    for symbol in esp_ota_begin esp_ota_write esp_ota_end esp_ota_set_boot_partition esp_http_client_perform esp_http_client_read mbedtls_sha256_update_ret; do
        grep -Eq "[[:space:]]$symbol$" "$symbols" || { echo "Missing linked OTA function: $symbol" >&2; exit 1; }
    done
    for operation in read write; do
        if ! grep -Eq "[[:space:]]mbedtls_ecdsa_${operation}_signature(_restartable)?$" "$symbols"; then
            echo "Missing linked ECDSA ${operation} signature implementation" >&2
            exit 1
        fi
    done
fi
if grep -Eq '[[:space:]]__wrap_mbedtls_ssl_(setup|read|write|send_alert_message)$' "$symbols"; then
    echo "Unexpected unsafe dynamic TLS wrapper linked" >&2; exit 1
fi
if grep -Eq '[[:space:]]max_content_len$' "$symbols"; then
    echo "Unexpected legacy max_content_len symbol" >&2; exit 1
fi
echo "SDK v3.4 TLS configuration, dual OTA partition table, image size and linked symbols verified"
