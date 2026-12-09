#ifndef DEVICE_LOCAL_H
#define DEVICE_LOCAL_H
#include "device_protocol.h"
#ifdef SMART_SOIL_PROVISIONED
void device_local_reset_session(void);
bool device_local_handle(device_tls_t *tls,bool ap,const char *registration_error,device_binding_t *binding,bool *reconfigure);
#endif
#endif
