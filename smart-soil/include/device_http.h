#ifndef DEVICE_HTTP_H
#define DEVICE_HTTP_H
#include "device_transport.h"
#ifdef SMART_SOIL_PROVISIONED
#define HTTP_LIMIT 4096
typedef struct {
    char method[8], path[180], authorization[150], ws_accept[48];
    int status, length;
    bool chunked, upgrade, connection_upgrade;
} device_http_header_t;
bool device_http_header(device_tls_t *t, device_http_header_t *h, bool response);
bool device_http_body(device_tls_t *t,const device_http_header_t *h,char *body,size_t cap,bool response);
bool device_http_reply(device_tls_t *t,int status,const char *json);
bool device_http_register(device_tls_t *t,const char *json,char *reply,size_t cap,int *status);
bool device_ws_upgrade(device_tls_t *t,const char *id,const char *token,int *status);
bool device_ws_send(device_tls_t *t,const char *text);
int device_ws_read(device_tls_t *t,char *buf,size_t cap);
#endif
#endif
