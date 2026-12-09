#ifndef DEVICE_MDNS_H
#define DEVICE_MDNS_H
#include <stdint.h>
#include <stdbool.h>
#ifdef SMART_SOIL_PROVISIONED
bool device_mdns_start(uint32_t station_ip);
void device_mdns_poll(void);
void device_mdns_stop(void);
#endif
#endif
