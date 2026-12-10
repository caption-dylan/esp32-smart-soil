#ifndef DEVICE_TRANSPORT_H
#define DEVICE_TRANSPORT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef SMART_SOIL_PROVISIONED
#include "mbedtls/ssl.h"
#include "mbedtls/net_sockets.h"
#include "mbedtls/x509_crt.h"
#include "mbedtls/pk.h"

typedef struct {
    mbedtls_net_context net;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config config;
    mbedtls_x509_crt certificate;
    mbedtls_x509_crt trust;
    mbedtls_pk_context key;
} device_tls_t;

void device_tls_init(device_tls_t *t);
void device_tls_close(device_tls_t *t);
bool device_tls_cloud(device_tls_t *t);
bool device_tls_local(device_tls_t *t, mbedtls_net_context *accepted);
int device_tls_read(device_tls_t *t, void *buf, size_t len);
bool device_tls_write(device_tls_t *t, const void *buf, size_t len);
void device_tls_timeout(device_tls_t *t, uint32_t ms);
bool device_random(unsigned char *buf, size_t n);
bool device_encode64(const unsigned char *buf, size_t len, char *out, size_t cap);
bool device_decode64(const char *text, unsigned char *out, size_t expected);
bool device_equal(const char *a, const char *b);
bool device_id_valid(const char *s);
bool device_sign_registration(const char *session, const char *claim, char out[87]);
#endif
#endif
