#ifndef DEVICE_TRUST_SAN_H
#define DEVICE_TRUST_SAN_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
/* SDK v3.4 mbedTLS 2.16 only parses DNS SAN. Never accept CN/DNS as an IP SAN. */
bool device_parse_ipv4(const char *text, uint8_t out[4]);
bool device_ip_san_matches(const unsigned char *extensions, size_t size, const char *ip);
#endif
