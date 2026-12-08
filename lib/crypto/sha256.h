#ifndef SMART_SOIL_SHA256_H
#define SMART_SOIL_SHA256_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t state[8];
    uint64_t bit_length;
    uint8_t block[64];
    size_t block_length;
} sha256_context_t;

void sha256_init(sha256_context_t *ctx);
void sha256_update(sha256_context_t *ctx, const uint8_t *data, size_t length);
void sha256_final(sha256_context_t *ctx, uint8_t digest[32]);
void hmac_sha256(const uint8_t *key, size_t key_length, const uint8_t *data, size_t data_length, uint8_t digest[32]);
void crypto_hex_encode(const uint8_t *input, size_t length, char *output);
int crypto_hex_decode(const char *input, uint8_t *output, size_t output_length);
int crypto_equal(const uint8_t *a, const uint8_t *b, size_t length);

#endif
