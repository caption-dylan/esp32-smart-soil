# Smart Home

One repository for multiple device types, a shared Go service and an iPhone/iPad app.

| Directory | Purpose |
| --- | --- |
| [smart-soil/](smart-soil/) | ESP8266 smart-soil firmware, SDK scripts, credentials tooling and host tests |
| [server/](server/) | Shared Go REST/WSS service, SQLite and deployment |
| [iphone/](iphone/) | Shared SwiftUI application |
| [docs/](docs/) and [protocol/](protocol/) | Cross-component documentation and common protocol contracts |
| [smart-soil/protocol/](smart-soil/protocol/) | Smart Soil capabilities, commands, state/configuration and hardware integration |

Future device firmware gets its own sibling directory. Keep device-specific build outputs and private credentials in the device directory, not in shared server or app sources.

## Smart soil — from repository root

```bash
# Existing checkout only: copy and validate the existing private header and QR.
python3 smart-soil/scripts/migrate-local-files.py
bash smart-soil/scripts/test-firmware-host.sh
bash smart-soil/scripts/sdk-build.sh debug
# With pump power disconnected:
bash smart-soil/scripts/sdk-build.sh debug flash
bash smart-soil/scripts/sdk-build.sh debug monitor
```

The SDK and toolchain installation are reused. The directory split alone does not require flashing or erasing a working board. See [SDK guide](docs/ESP8266_SDK_34.md) for setup and safety requirements. Server and iPhone commands remain unchanged.
