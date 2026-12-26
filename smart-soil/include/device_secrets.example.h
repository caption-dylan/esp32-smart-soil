#ifndef DEVICE_SECRETS_H
#define DEVICE_SECRETS_H
/* Copy using scripts/create-device-header.py. Never commit generated secrets. */
#define DEVICE_HARDWARE_ID ""
#define DEVICE_PUBLIC_KEY ""
#define DEVICE_PRIVATE_SEED ""
#define DEVICE_OWNERSHIP_PROOF ""
#define DEVICE_AP_PASSWORD ""
#define DEVICE_AP_SSID ""
#define DEVICE_CLOUD_HOST ""
#define DEVICE_CLOUD_PORT "443"
#define DEVICE_CLOUD_PATH "/soil"
#define DEVICE_CLOUD_CA_PEM "" /* trusted CA PEM bundle, not a leaf pin */
#define DEVICE_OTA_MANIFEST_URL "" /* optional HTTPS manifest URL on the independent firmware host */
#define DEVICE_OTA_CA_PEM "" /* trusted CA for the firmware host; may equal DEVICE_CLOUD_CA_PEM */
#define DEVICE_LOCAL_CERT ""
#define DEVICE_LOCAL_KEY ""
#endif
