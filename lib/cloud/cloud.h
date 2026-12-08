#ifndef SMART_SOIL_CLOUD_H
#define SMART_SOIL_CLOUD_H
int cloud_init(void);
int cloud_start_provision(const char *server_url,const char *session_id,const char *claim_token);
void cloud_stop(void);
int cloud_is_connected(void);
void cloud_task(void *arg);
#endif
