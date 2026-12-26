# Smart soil firmware

ESP8266 NodeMCU V2 / RTOS SDK v3.4. This directory is a standalone firmware project root. All source, headers, drivers, build configuration, scripts and host tests live here. From this directory run `bash scripts/sdk-build.sh debug`, `bash scripts/test-firmware-host.sh` or `python3 scripts/check-local-https.py`. Scripts also work by their full repository-relative paths. Python credential tools resolve default files relative to this directory; explicitly passed paths remain relative to the caller.

The ignored `include/device_secrets.h` and `device-qr.json` must never be committed. Existing users should run `python3 scripts/migrate-local-files.py` once to copy and validate their old local files. No new device identity is generated. Builds are placed in `.sdk-build/`. See [SDK guide](../docs/ESP8266_SDK_34.md).

Device-specific protocol: [Smart Soil integration contract](protocol/stage-3b.md). Shared cloud and local contracts: [protocol index](../protocol/README.md).

云端不再固定叶证书 SHA-256，升级前必须给现有私有头文件添加可信 CA：参见 [TLS 信任与迁移说明](../docs/TLS_TRUST.md)。原有身份文件和配对二维码不能重新生成。


## Wi-Fi OTA

4MB devices use the SDK two-OTA partition layout. Firmware releases are published to an independent HTTPS static host using `python3 scripts/publish-ota.py`; see [SDK guide](../docs/ESP8266_SDK_34.md) for host setup, CA configuration and the one-time USB partition migration. Existing private `include/device_secrets.h` files need `DEVICE_OTA_MANIFEST_URL` and `DEVICE_OTA_CA_PEM`; builds without those macros remain OTA-disabled. The device checks for releases periodically, but installation only starts after the user confirms in the iPhone device details.
