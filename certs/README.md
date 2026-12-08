# ESP8266 cloud CA

The legacy ESP8266 RTOS SDK uses espconn TLS and loads the trusted CA bundle from flash sector **0x3F7** (address **0x3F7000**). The device firmware refuses the cloud TLS connection if the CA bundle cannot be loaded.

Use a dedicated CA certificate that signs only the Smart Home service certificate. Do not use a general-purpose public root CA when hostname verification is unavailable in the legacy espconn API. The Go service should be exposed on a dedicated host with a certificate signed by this CA. Caddy can terminate TLS using a configured certificate/key:

    smart-home.example.net {
        tls /etc/smart-home/tls/server.crt /etc/smart-home/tls/server.key
        reverse_proxy 127.0.0.1:8766
    }

Keep the CA private key on the server. Only copy the public root certificate to the device build/flash workflow. Install the matching CA certificate on the iOS app later using the platform's normal trust evaluation or a dedicated trust configuration.

Convert and flash the public root CA:

    PORT=/dev/cu.usbserial-120 bash tools/flash_ca.sh /path/to/smart-home-root-ca.pem

This writes only the CA image at 0x3F7000. The firmware reserves:
- 0x3F4–0x3F6: protected application settings
- 0x3F7: espconn trusted CA certificate
- 0x3F8–0x3FA: SDK system parameters
- 0x3FB: RF calibration sector returned by user_rf_cal_sector_set()

This layout assumes a 4 MB flash device such as NodeMCU V2. Do not use the script with a different flash size/layout without reviewing the partition map. The TLS stack validates the configured CA chain; the legacy espconn client does not expose a reliable hostname-verification API. Therefore use a dedicated private CA and a single-purpose certificate, not a broad public CA.
