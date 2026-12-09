# Setup Studio 1.0 — stage 4D

iOS/iPadOS 17+. Reuses Home Studio palette and solid card styling. Native sheet/navigation, adaptive step rail when width allows; compact and accessibility Dynamic Type use vertical content. The six approved steps are identify, connect SoftAP, select Wi-Fi, password, register, name/room; completion has a separate success view. No View performs network calls: SetupModel invokes SetupService. MockSetupService and LiveSetupService implement the same interface.

## Local certificate trust (iOS 17+)

The fixed provisioning IP 192.168.4.1 has a scoped ATS exception so the
app can evaluate the device's self-signed certificate. The shared client
still rejects non-HTTPS URLs, requires TLS 1.2 or later, refuses redirects,
and requires the fixed provisioning address to use port 8443 and a leaf pin.
The TLS challenge must match the origin host and port and the QR's exact
SHA-256 DER fingerprint before the peer certificate can become the sole
custom trust anchor. The basic X.509 policy deliberately replaces DNS/IP
name validation with the out-of-band leaf identity (older device certificates
have CN=SmartSoil and no IP SAN). No global ATS bypass, trust-all fallback,
system-wide certificate installation, or private key transfer. Public
remote service connections retain default system trust. Verify on a physical
iPhone: matching QR passes, a mismatched pin is rejected, and the public
service remains normally authenticated. A -1202 can also be caused by a
wrong QR pin; first use smart-soil/scripts/check-local-https.py with the same QR/header.

## Run and signing

Default startup is demo mode, with an in-memory MockRepository. Open Add Device and choose Use Demo Device. The sample network Home-2.4G accepts a valid password; wrong-password simulates a device-reported authentication failure. Choose Guest to exercise an open network. No physical network commands in demo.

For an explicitly opted-in **Debug** build, set SMART_HOME_SERVER_URL in Xcode scheme Run > Arguments > Environment Variables to the HTTPS origin of the Go service (no path). Invalid origins show an error; no silent fallback. Do not configure this for a real pump until stage 3B disconnected-pump gates pass. The user-facing live/connection settings remain stage 4F. Create a home if empty. No traditional login; uses the existing per-origin installation identity. QR payload is the private smart-soil/device-qr.json from [the Smart Soil device protocol](../smart-soil/protocol/stage-3b.md), not the seed or TLS key.

Default project has no hotspot entitlement so manual connection is available even when automatic configuration cannot be signed. For a team/provisioning profile that supports Hotspot Configuration, enable capability in Xcode and set build setting SMART_HOME_HOTSPOT_ENTITLEMENTS to Hotspot.entitlements (file in iphone/). Use a suitable signing team and verify actual entitlements. NEHotspotConfiguration joinOnce is temporary and requests system approval. Automatic join is not guaranteed; always verify the pinned device after it. For manual connection, go to system Settings > Wi-Fi, select the QR hotspot, return, then verify. Do not claim that app settings URL opens system Wi-Fi. iOS only prompts camera after explicit Scan action and local network permission on local access. No location permission, no Bluetooth, no general iPhone Wi-Fi scanning. VisionKit requires supported hardware and camera access; secure manual entry of complete compact JSON is the fallback.

## Protocol and state

1. Validate bounded JSON, hardware ID, 32-byte base64url keys/proof, WPA2 AP credentials, SHA-256 leaf pin, port 8443. Create remote claim before AP join, or resume matching Keychain journal. No claim tokens in logs.
2. Join AP automatically or manually. Pinned local HTTPS info must match hardware ID/protocol and be unbound, challenge/verify authenticated with ownership proof.
3. Scan on ESP8266, bounded poll, filter 2.4GHz and deduplicate SSID. Hidden network manual input supported.
4. Secure Wi-Fi password input; validate UTF-8 bytes, open network or WPA2 password, no password persistence. Save pending claim/token/pin to per-server/per-hardware Keychain journal, mark submitted before local POST. No Wi-Fi credentials sent to Go.
5. Query local status; only explicit device WIFI_AUTH_FAILED/WIFI_NOT_FOUND permits returning to password/network and submitting again. Uncertain write -> read-only status recovery; reconnect AP only to read. After device closes AP, user returns to home/internet network and explicitly queries cloud session. Verify matching home/hardware/device/session IDs; registration must be online/fresh, then complete is independently checked by Go. Expired claim: explicit retry only after server confirms no registered device. No automatic re-registration. If first claim response is lost before journal creation, server may hold an active claim until it expires; do not invent a recovery ID.
6. Name and existing room (or unassigned) via deterministic PATCH. Store LAN token/pin by device ID before completing; never save AP address as LAN endpoint. Finish validates remote binding and metadata. Journal removed only after success. Known same-installation pending setup devices excluded from hybrid home snapshot. If metadata save fails after complete, scan the same QR to recover and finish naming; no duplicate registration. Go API itself still lists registered-but-not-completed devices; filtering is client-side and limited to known journal.

Completion optionally validates a private IPv4 address or .local host at HTTPS port 8443 against pinned TLS and authenticated device ID, then saves endpoint. AP address 192.168.4.1 disallowed. No endpoint guessing. Automatic Bonjour endpoint resolution/refresh remains outstanding, so cloud-only control works if optional LAN verification is skipped. For later address changes, provider attachEndpoint exists but settings UI is deferred. No pump command issued by setup.

Close while prepared: explicit preserve progress (release app-managed hotspot, journal retained), or cancel unfinished binding (may revoke pending registration; never delete completed binding). Best-effort AP cancel; physical reset may be needed if device inaccessible. On manual AP join, user must return to home network themselves. Real pending journal resumes with same QR; demo state is in memory only. Clear Wi-Fi password from view on submit/background; AP password reveal explicit and hidden on background. No secret in docs or sample production payloads.

## HIG and accessibility

Read pinned .design-rules/SKILL.md and references accessibility, layout, typography, color, designing-for-ios, designing-for-ipados, onboarding, privacy, entering-data, text-fields, progress-indicators, feedback, sheets, alerts, lists-and-tables. Follow Onboarding / Best practices (interactive, short, contextual), Privacy / Best practices (permissions on explicit action), Entering data and Text fields / Best practices (secure entry), Progress indicators / Best practices (actual step count, indeterminate network operation), Feedback / Best practices (inline issue and targeted recovery), Sheets / Best practices (single setup modal), Layout / Visual hierarchy and Accessibility / Vision (responsive content, scalable text, 44pt controls), Lists and tables / Best practices (selectable Wi-Fi rows). Same approved palette; no new decorative glass or gradients. Native system navigation and controls, solid content surfaces.

## Verification and limitations

Stage 4C latest PR CI succeeded (14 tests, universal iOS simulator build). Stage 4D intermediate commit f1e58d6a69fc783fa3831feb8a6b138727679fa6 CI 48198150024 passed 14 prior tests and simulator build. Six new tests cover QR/Wi-Fi/LAN validation, full demo binding, wrong password, uncertain write no replay, cancel, pending-device filtering. Final source commit f940a41975d3faaca4debfeb716cfc451cb34ad9, push CI https://github.com/caption-dylan/esp32-smart-soil/actions/runs/48198820916 succeeded: 20 tests, 0 failures; XcodeGen and generic iOS Simulator build passed. Only informational AppIntents metadata warning. Subsequent commits up to 24b835d9836f822e022b3932eff95f18acb333e6 change documentation only. PR #7 remains draft; check latest PR-specific CI separately. Mock model tests are not real camera, AP, TLS, registration or Keychain integration tests. No physical iPhone/iPad, firmware or pump was used. Check actual rendering, VoiceOver, maximum Dynamic Type, dark/light, rotation and multitasking, camera denial, signing/hotspot on real board with pump disconnected. Firmware 3B offline config/history reconciliation and physical validation remain open. No stage 4E/4F implementation or automatic merge.
