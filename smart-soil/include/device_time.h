#ifndef DEVICE_TIME_H
#define DEVICE_TIME_H
#include <stdbool.h>
#include <stdint.h>
/* Never start a cloud TLS handshake without recently synchronized UTC. */
void device_time_start(void);
bool device_time_ready(void);
/* Called only after authenticated WSS heartbeat. Persists a rollback floor. */
void device_time_authenticated(uint64_t unix_seconds);
#endif
