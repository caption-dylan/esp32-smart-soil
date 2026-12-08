# esp32-smart-soil — Development handoff

## Rules for the next chat
- Repository: caption-dylan/esp32-smart-soil, default main. Put the project name first in titles.
- User approved stages 1 and 2, then stage 3 and 3B. Finish 3B and stop for confirmation. Do not start SwiftUI stage 4 automatically.
- Read this file, protocol/stage-3.md, protocol/stage-3b.md (when present), and actual branch files before continuing. For UI tasks read .design-rules/SKILL.md and relevant HIG references from the project's pinned submodule.
- Keep this file current at meaningful checkpoints, before context becomes too long, and after tests. Do not copy secrets here.
- Report actual test results, not assumed success. No automatic merge.

## Confirmed decisions
ESP8266 NodeMCU v2, 4 MB flash, PlatformIO esp8266-rtos-sdk (legacy SDK, user_init and wifi_station_* APIs), Wi-Fi SoftAP provisioning + LAN + remote control, smart irrigation first with extensible capabilities, single-user installation identity without traditional login. Go + SQLite + REST/WSS; iOS/iPadOS 17+, SwiftUI, Smart Home Studio 1.0, Care Range, system navigation and Liquid Glass where available, accessible design. View -> ViewModel -> repository protocol.

Stage 3: PR #1, feat/stage-3-go-server, commit 4186ae9365b140a9a7fd11224220418c15b6edc2; latest push workflow 48135793031 reported success. PR not merged when checked. Stage 3B branch feat/stage-3b-esp8266 based on that commit; create stacked PR to stage 3 branch, not merge main.
Original firmware drivers: lib/adc, lib/pump, lib/gpio. GPIO5 IA/GPIO4 IB. ADC dry 712, wet 294, sample interval 500 ms. Old raw <=500 behavior is wet-triggered; new default automation OFF, threshold 30%, hysteresis 10%, max 10 seconds, hard 30 seconds, cooldown 60 seconds. These are design values, hardware validation still required.

## 3B checkpoint
Added pure C soil_control state machine, host test, example device secrets header, pinned Ed25519 dependency and build configuration. Firmware integration and network modules are still in progress. No ESP build or hardware test yet; do not flash to a connected pump until validated. Current environment has no PlatformIO and cannot resolve github.com; use GitHub CI plus real Mac/ESP testing.
