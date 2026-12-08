#ifndef SMART_SOIL_SHA1_H
#define SMART_SOIL_SHA1_H
#include <stddef.h>
#include <stdint.h>
void sha1_digest(const uint8_t *data,size_t length,uint8_t digest[20]);
int base64_encode(const uint8_t *data,size_t length,char *output,size_t capacity);
#endif
