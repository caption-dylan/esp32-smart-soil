#ifndef SMART_SOIL_JSMN_H
#define SMART_SOIL_JSMN_H

#include <stddef.h>

typedef enum { JSON_UNDEFINED=0, JSON_OBJECT, JSON_ARRAY, JSON_STRING, JSON_PRIMITIVE } json_type_t;
typedef struct { json_type_t type; int start; int end; int parent; int size; } json_token_t;

int json_parse(const char *text, json_token_t *tokens, int capacity);
int json_object_get(const char *text, const json_token_t *tokens, int count, int object_index, const char *key);
int json_token_copy(const char *text, const json_token_t *token, char *output, size_t capacity);
int json_token_int(const char *text, const json_token_t *token, int *value);
int json_token_bool(const char *text, const json_token_t *token, int *value);
int json_escape(const char *input, char *output, size_t capacity);

#endif
