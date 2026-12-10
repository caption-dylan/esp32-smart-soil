#ifndef DEVICE_TRUST_H
#define DEVICE_TRUST_H
#ifdef SMART_SOIL_PROVISIONED
#include <stdbool.h>
#include <stdint.h>
#include "mbedtls/x509_crt.h"
#define DEVICE_CLOUD_CA_CAP 3072
bool device_trust_load(mbedtls_x509_crt *ca);
uint32_t device_trust_version(void);
bool device_trust_update(uint32_t version,const char *pem,const mbedtls_x509_crt *peer);
#endif
#endif
