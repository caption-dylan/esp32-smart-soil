# esp32-smart-soil

Smart irrigation firmware for ESP32-C3 (ESP-IDF), Go remote service and
native iPhone/iPad app. The default board is ESP32-C3-DevKitM-1.

- [ESP32-C3 wiring, build, migration and validation](docs/ESP32_C3_MIGRATION.md)
- [Server setup](server/README.md)
- [iPhone setup](iphone/README.md)
- [Wire protocol](protocol/stage-3.md)

Build: `pio run -e debug` or `pio run -e release`.
Never publish configured firmware or pairing credentials.
