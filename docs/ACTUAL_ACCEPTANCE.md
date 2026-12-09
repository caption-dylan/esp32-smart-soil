# Actual acceptance — simulator and physical integration

## ESP32-C3 migration acceptance

The current hardware target is ESP32-C3. See [migration and acceptance
checklist](ESP32_C3_MIGRATION.md). The earlier ESP8266 build results below
do not establish C3 build or hardware success. Do not mark physical TLS,
provisioning, Wi-Fi, GPIO, ADC, WSS or NVS gates passed without measured
evidence. Keep the pump disconnected until physical acceptance.

## Evidence baseline (historical)

PR #10 source CI passed all 33 Swift tests, generic iOS Debug/Release builds, Go race/vet/Linux build, and ESP8266 host tests and configured Debug/Release. The previously pending PR-specific runs for f8fefedf1d56577bc9e1d2d25626b5afbd009905 also finished successfully: iOS 48204533957, Go 48204534127, firmware 48204534058. These are build/test results, not a rendered-device certificate.

## Executable simulator acceptance

New SmartHomeUITests scheme test target and iphone/scripts/simulator-acceptance.sh, run on macOS with Xcode and XcodeGen. The workflow .github/workflows/ios-acceptance.yml selects available iPhone and iPad simulator devices and uses real OS appearance and content-size settings. Four combinations: light/normal iPhone and iPad (four test cases each); dark/max Dynamic Type iPhone and iPad (home/device test each). Expected total ten UI test executions across four jobs. iPad tests request landscape, iPhone portrait. Screenshot attachments are saved to .xcresult and uploaded even when a test fails. UI tests are in-memory demo only; a simulator-Debug-only launch environment override prevents accidental use of stored real server configuration. No real device or service credentials in UI artifacts.

Local reproduction from iphone/:
```bash
xcodegen generate
bash scripts/simulator-acceptance.sh iPhone light
bash scripts/simulator-acceptance.sh iPad light
bash scripts/simulator-acceptance.sh iPhone dark
bash scripts/simulator-acceptance.sh iPad dark
```
Inspect acceptance-results/*.xcresult in Xcode (open the result bundle). Check the named attachments and actual test logs, not only the artifact name. Script changes appearance/text size on the selected simulator; restore with xcrun simctl ui UDID appearance light and xcrun simctl ui UDID content_size large. Do not upload screenshots containing real pairing codes, network passwords, or credentials.

Scope: home card navigation, device/config editor and cancel, help screen, six-step open-network demo setup/binding, settings connection page and save gating. Max-text/dark home/detail smoke test is not a complete accessibility audit of every screen. The suite does not exercise real camera, real system permission prompt/denial, physical split view resizing, VoiceOver, Reduce Motion/Transparency or real network. Explicit review of rendered screenshots, all pages, focus order and actual gesture behavior remains necessary.

## Physical acceptance protocol (not performed remotely)

Use a dedicated test enrollment, trusted HTTPS certificate and non-production server. Never expose seed, private key, pairing JSON or real Wi-Fi password in logs/screenshots. Physically disconnect the pump and its load before flashing/powering the board; measure GPIO/driver behavior without energizing the pump. Do not connect a water pump until all safety gates are satisfied. Record actual observed results, board model, SDK build hash, iPhone/iPad OS, network conditions, timestamps, and redacted logs. Mark Fail, Blocked or Not run rather than pass on assumption.

| ID | Procedure | Pass evidence |
|---|---|---|
| P01 | Install signed app on iPhone and iPad; fresh launch | Native home, no forced login or unsolicited permission dialog; signed target runs |
| P02 | Test system dark/light, highest text size, VoiceOver, Reduce Motion, Reduce Transparency, Increase Contrast, iPad rotation and split/multitasking | Visible full labels, operable controls, correct focus and navigation, no clipped critical values; screenshots without secrets |
| P03 | Go server health and identity test from App Settings | HTTPS valid, /healthz and authenticated reads succeed; bad cert/address rejected |
| P04 | Enroll and flash configured ESP8266, pump disconnected, verify actual GPIO inactive on boot and default auto disabled | Serial output and measured output; no unsafe energization |
| P05 | Camera scan and denied permission recovery; local network denial then re-enable via Settings | Explicit system prompts only; manual code remains usable; local access denied until re-enabled |
| P06 | Pair over WPA2 SoftAP, wrong pin/ownership proof, network scan, invalid password, retry, home network join | Pin/proof failures rejected; recover to correct step; Go never receives Wi-Fi password |
| P07 | Register via HTTPS/WSS, bind, reload, verify named device and room | Matching hardware/device/session IDs; online state and recorded firmware/config versions |
| P08 | Authenticated LAN HTTPS using manual verified IP; disconnect Internet; read state, exercise command challenge/replay protection with pump disconnected | LAN read works, expired/duplicate start does not re-energize output; no cross-route replay |
| P09 | Disconnect Wi-Fi, reconnect, restart board and App; expire readings, revoke device | Stale states accurately shown; safe GPIO, persistence/reconnect, known limitations noted |
| P10 | Verify ADC failure, max-duration limit, cooldown, auto disabled until calibrated, reset/flash error behavior with pump disconnected | Recorded GPIO timing and serial traces; independent hardware cutoff available |
| P11 | Only after P01–P10 pass and electrical safety is independently verified, supervise water-pump test with separate cutoff | Measured physical behavior, duration and fault response; stop at any unexpected output |

See protocol/stage-3b.md for exact enrollment/flash commands, pinning, storage and GPIO restrictions. Do not bypass certificate verification. Initial flash must not overwrite reserved storage or assume all board variants match. The pumpEnabled field reflects commanded GPIO state, not measured water flow.

## Open implementation gaps (not acceptance successes)

Automatic Bonjour endpoint resolution/refresh, iOS WSS reconnection/snapshot reconciliation, offline firmware config/history reconciliation, identity recovery and production certificate rotation are not fully implemented. Manual LAN IP path remains available. Separate implementation and validation are required before calling these complete. No automatic merge or deployment.
