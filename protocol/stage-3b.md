# ESP8266 stage 3B integration contract

> **SDK v3.4 migration:** The legacy SDK-specific build, Flash and TLS implementation details below are historical. Follow [ESP8266 SDK 3.4](../docs/ESP8266_SDK_34.md) for current build/flash/TLS settings. Protocol and safety constraints remain unchanged.

Extends [stage-3.md](stage-3.md). Target is legacy PlatformIO ESP8266 RTOS SDK / NodeMCU v2. Firmware implementation is a draft pending CI and real-device tests; no SwiftUI changes.

## Build and enrollment

1. From server/: `go run ./cmd/enroll -id soil-01 -out enrollment.json -device /tmp/soil-01-private.json`. Configure Go SMART_HOME_ENROLLMENT with enrollment.json. Keep private files out of Git.
2. From repo root: `python3 smart-soil/scripts/create-device-header.py --device /tmp/soil-01-private.json --host home.example.com --cloud-cert /secure/cloud-leaf.pem`. Obtain cloud certificate through a trusted administrator channel, not unverified TLS.
3. Generates ignored mode-0600 smart-soil/include/device_secrets.h and smart-soil/device-qr.json. QR contains hardwareId, devicePublicKey, ownershipProof, ssid, apPassword, localCertificateSHA256, localPort. Encode privately; seed/TLS private key are never in QR.
4. `bash smart-soil/scripts/test-firmware-host.sh`; `bash smart-soil/scripts/sdk-build.sh debug`; `bash smart-soil/scripts/sdk-build.sh release`. After verification and with pump disconnected: `bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110`; `bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110`. Adjust port as needed.
5. Missing device header disables networking. Configured firmware binaries contain device secrets; do not publish or distribute them. Legacy ESP8266 has no hardware-backed flash encryption in this design.

Local certificate generation uses RSA-2048 with an explicit SHA-256 signature and traditional PKCS#1 PEM to address legacy SDK X509 unknown signature OID errors (-0x262e). To replace a previously generated EC local certificate on an unbound test device: return iPhone to internet access and explicitly cancel the unfinished setup first, securely back up the old header and pairing JSON outside the repository, rerun the generator with the same private device JSON and trusted cloud certificate, reflash, and scan only the newly generated QR. The server enrollment and Ed25519 device identity do not change; the local TLS pin and AP password change. Do not regenerate credentials for a bound device without planned re-enrollment. RSA parsing, handshake and memory usage still require physical verification.

Cloud TLS 1.2 with pinned leaf SHA-256 and SNI; no application data until pin match. No insecure fallback. Certificate renewal changes the pin; trusted rotation/reflashing is required. Production CA/SPKI rotation and a supported TLS stack need further design. Local HTTPS uses a unique self-signed certificate; iOS must pin exact DER leaf SHA-256 from QR, never blindly trust self-signed certificates. Single TLS session on ESP8266: local requests close remote WSS, which reconnects afterward. Frequent local traffic can temporarily starve remote; measure on real board.

## Local HTTPS diagnostics

If TCP 8443 connects but TLS returns EOF before a peer certificate, inspect
the serial output at 74880 baud while attempting a connection. The firmware
logs the failing TLS stage, numeric mbedTLS error and available heap (without
credentials). The cloud receive buffer is allocated only after cloud WSS
connects and is freed before local TLS. TLS 1.2 and certificate checks are
unchanged. The actual board reported -0x7f00 at ssl_setup with 18,856 bytes
free. The legacy SDK's own OpenSSL adapter in ESP8266_RTOS_SDK v1.5.0
(third_party/openssl/mbedtls_ssl.c) uses the max_content_len global and accepts
2048..8192 bytes. Set it to 4096 for both local and cloud TLS and split
application writes to at most 4096 bytes. The shipped library does not export
mbedtls_ssl_conf_max_frag_len despite its header declaration; no MFL negotiation
is requested. This
reduces nominal RX/TX content allocation by 24 KiB relative to 16384.
The actual SDK package, peer TLS fragment support (especially iOS and Caddy),
RSA handshake memory, HTTP requests and WSS operation must still be verified
on the board. Peers that send oversized records may fail to connect; never
disable certificate checks to work around this. This is a compatibility
trade-off, not full 16 KiB TLS record support.

After successful RSA TLS handshake the board reported 5416 bytes free. Local
HTTP now allocates only Content-Length+1 for nonempty bodies, wipes and frees
the raw buffer immediately after parsing, and reuses the network task's
existing binding snapshot. Empty GET/POST requests allocate no body buffer.
Serial diagnostics report fixed request stage, body length, response status
and available heap, never credentials. Confirm info/challenge/verify/scan
on physical hardware; this is not proof of full provisioning or WSS success.

If handshake succeeds but HTTP headers fail, serial logs now distinguish TLS
read result, partial line length, malformed framing and header limits.
On a Mac connected to the AP (disconnect the iPhone first), run
`python3 smart-soil/scripts/check-local-https.py`. It loads the certificate from the
existing generated header, checks the QR pin, trusts only that certificate,
verifies the actual peer leaf before sending a read-only GET /info, and does
not send ownership proof or other credentials. iOS displays a safe stage
(info/challenge/verify) and URLSession/HTTP error code. The local request
timeout is 20 seconds (30 seconds total) to accommodate RSA handshake latency.
No security checks are bypassed. Confirm on physical hardware before claiming
a fix.

## Provisioning (AP HTTPS)

Unbound device opens unique WPA2 SoftAP for five minutes at boot; connect using QR credentials, https://192.168.4.1:8443. AP listener binds only AP address. Bound device disables AP. If window expires reboot unbound device. App creates Go provisioning session before joining AP.

All local responses: {code,message,data}, proper HTTP status. Body <=4096 bytes, Content-Length for body, one request per TLS connection. All provisioning endpoints except GET info require Authorization: Bearer OWNERSHIP_PROOF and certificate pin.

| Method /local/v1 path | Input | data |
|---|---|---|
| GET /info | none | hardwareId, model, bootId, protocolVersion, bound |
| POST /pair/challenge | empty | challenge, expiresIn=30 |
| POST /pair/verify | challenge | verified |
| GET /wifi/scan | none | status SCANNING/COMPLETED/FAILED, items(ssid,rssi,channel,secured,band) |
| POST /wifi/scan | none | force rescan |
| POST /wifi/configure | ssid,password,sessionId,claimToken,localToken | accepted |
| GET /wifi/status | none | status,errorCode |
| POST /wifi/cancel | none | cancelled |

After pair verification, authenticated requests extend a 2-minute verification window. App generates 32 random bytes localToken, unpadded base64url, saves it and pin in Keychain; sends localToken in configure. SSID 1–32 valid UTF-8 bytes; empty password for open network, otherwise 8–63 bytes or 64 hex. Scan returns at most 12 valid SSIDs. Hidden SSIDs can be entered manually. Poll status; 202 not final success. Device persists pending credentials, joins station, signs exact stage-3 registration string with Ed25519 seed, registers over pinned HTTPS, persists deviceId/deviceToken, clears claim token, closes AP, opens WSS. App returns to home network and completes Go provisioning after HELLO. Wi-Fi password never sent to Go. If claim expired or registration response lost, cancel old Go session, start a new one, provision again.

## LAN HTTPS

Discover _smarthome._tcp.local:8443 (minimal multicast PTR/SRV/TXT/A responder); manual router-assigned IP fallback. Verify QR leaf pin and authenticate Authorization: Bearer LOCAL_TOKEN. Local online means reachable via LAN, not cloud online.

| Method /local/v1 path | Input | data |
|---|---|---|
| GET /state | none | DeviceState |
| GET /config | none | applied DeviceConfig |
| GET /health | none | healthy |
| GET /commands/challenge | none | one-time challenge, expiresIn=10 |
| POST /commands | commandId,challenge,action,params | id,status,errorCode |
| GET /commands/{id} | none | bounded recent result, 404 unknown |
| PATCH /config | — | 409 CONFIG_SYNC_REQUIRED |

SET_PUMP same params as Go. New authenticated command needs fresh challenge, consumed on acceptance. Known ID returns cached result and never restarts output. REQUEST_STATE is read-only. REBOOT cloud-only. Factory reset physical. **Offline local configuration writes intentionally blocked** because stage 3 lacks bidirectional desired-version reconciliation; use cloud PATCH config while online. This remains a gap in original LAN config scope. Local command history is not yet reconciled to cloud. After uncertain result query actual state. Do not claim these gaps are completed.

## WSS

Exact /api/v1/ws/device path; bearer deviceToken and X-Device-ID. Client masks frames, verifies Sec-WebSocket-Accept, handles ping/pong, close, fragmented text, max payload 4096 bytes. HELLO random bootId, increasing sequence, state. Heartbeat 15s; state reports every applied report interval (default 5s) and on pump/sensor/config change. Authenticated HEARTBEAT_ACK establishes short-lived server clock. Unknown/stale time or expired command rejects execution. ACK then RESULT then STATE_REPORT; CONFIG_REPORT on successful CONFIG_SYNC. Full config version may advance past missed version, but version must increase and expectedVersion+1 equal desired version. No automatic expired start replay. Bounded exponential backoff/jitter. Authenticated WSS HTTP 401 revokes local credentials and automation. Offline revocation cannot be instantaneous.

## Safety and storage

Original GPIO5 IA/GPIO4 IB, ADC/pump/GPIO drivers unchanged. Auto default OFF, uncalibrated (712/294 reference for display), start <=30%, stop >=40%, 10s default max, hard 30s, cooldown 60s. Config max duration 1–30s, cooldown 30–86400s. Manual/auto same controller, boot cooldown, ADC failure stops output. pumpEnabled is commanded GPIO state, not measured physical water flow. No water-level, dry-run sensor, hardware cutoff or electrical safety certification. 100ms control task tick, 500ms ADC sample; separate low priority network task. Persist recent start IDs before activation, bounded RAM result cache; after reboot stored start ID is uncertain/conflict. Flash wear, power loss, task watchdog, physical output timing require real testing.

SDK protected 3-sector record at 0x3F0000–0x3F2FFF, 4MB non-OTA layout, CRC/schema version. Never overlap with filesystem/OTA. Verify flash layout before flashing. Hold FLASH/GPIO0 for 5s while running, release to reset local credentials and reboot; never hold at boot. Local reset doesn't remove Go binding: owner must unbind in server. Physical button and flash failure recovery must be verified on actual board.

## Acceptance gates

- CI host safety and RFC8032 tests, configured Debug and Release builds. No test claim without actual output.
- Real ESP8266 with disconnected pump: boot, physical reset, AP auth, scan, bad password, Wi-Fi loss, registration, pin mismatch rejection, local TLS pin, WSS, expiry/duplicates, ADC failure/config, persistent state, mDNS, revocation. Measure heap/stack and TLS latency/interoperability; legacy SDK memory may be insufficient.
- Test water pump only after above gates, with independent power cutoff and supervision. Validate timing, electrical startup behavior, watchdog and failure behavior.
