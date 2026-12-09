# Smart Soil — device-specific protocol and ESP8266 integration

> **SDK v3.4 migration:** The legacy SDK-specific build, Flash and TLS implementation details below are historical. Follow [ESP8266 SDK 3.4](../../docs/ESP8266_SDK_34.md) for current build/flash/TLS settings. Protocol and safety constraints remain unchanged.

Extends the [common cloud protocol](../../protocol/stage-3.md) and [common local protocol](../../protocol/local-v1.md). Current target is ESP8266 NodeMCU V2 with RTOS SDK v3.4. The legacy PlatformIO diagnostics below are historical; real-device acceptance remains separate from source CI.

## Device identity and capabilities

Registration type: `SMART_IRRIGATION`; model: `Smart Soil`; protocolVersion: 1.

| Capability key | Type | Writable | Unit |
|---|---|---|---|
| soilMoisture | Percentage | No | % |
| soilRaw | Integer | No | — |
| pump | Boolean | Yes | — |
| autoMode | Boolean | Yes | — |
| moistureThreshold | Percentage | Yes | % |
| wifiRssi | Integer | No | dBm |
| maxPumpDuration | Integer | Yes | s |

All advertised capabilities are readable. Capability `pump` maps to state property `pumpEnabled`; `maxPumpDuration` maps to configuration field `maxPumpDurationSeconds`.

## Device state properties and history

| Property | Type | Meaning |
|---|---|---|
| soilRaw | integer | ADC 0–1023, omitted when unhealthy |
| soilMoisture | number | Relative calibrated moisture 0–100%, omitted when unhealthy; history metric soilMoisture |
| pumpEnabled | boolean | Commanded pump output, not proof of physical water flow |
| wateringRequested | boolean | Automatic watering demand with hysteresis |
| autoMode | boolean | Applied automatic-care setting |
| moistureThreshold | number | Applied start threshold (%) |
| pumpRunningSeconds | integer | Elapsed pump runtime, 0 when stopped |
| sensorHealthy | boolean | Valid sensor status |
| safetyLocked | boolean | Pump disabled, sensor error or active cooldown |
| cooldownRemainingSeconds | integer | Remaining cooldown at report time, rounded up |
| pumpSafetyReason | string or null | PUMP_DISABLED, SENSOR_ERROR, COOLDOWN or null |

An unhealthy sensor reports SENSOR_ERROR. The phone may estimate cooldown countdown from the report observation time for display only; zero does not unlock the pump until a fresh device state confirms safetyLocked=false. Older firmware may omit the two cooldown fields.

## Device configuration and commands

The common versioned config envelope carries the following Smart Soil fields. The server and firmware validate bounds independently.

| Field | Type | Default | Constraints |
|---|---|---|---|
| autoMode | boolean | false | Requires valid calibration to enable |
| moistureThreshold | number | 30 | 0–95 (%) |
| moistureHysteresis | number | 10 | ≥1; threshold + hysteresis ≤100 |
| maxPumpDurationSeconds | integer | 10 | 1–30 seconds |
| pumpCooldownSeconds | integer | 60 | 30–86400 seconds |
| reportIntervalSeconds | integer | 5 | 2–300 seconds |
| dryRaw | integer or null | null | 0–1023; dryRaw ≥ wetRaw + 20 |
| wetRaw | integer or null | null | 0–1023; both calibration values supplied together |

Firmware uses reference ADC values 712/294 before calibration for display; it does not consider these calibrated. The displayed moisture is clamped to 0–100 using (dryRaw − raw) × 100 / (dryRaw − wetRaw). Automatic watering starts at or below the threshold and stops at or above threshold + hysteresis. Manual watering does not depend on moisture thresholds.

`SET_PUMP`: params.enabled boolean; when true durationSeconds is required, within configured maximum. Stop uses enabled=false. `SET_AUTO_MODE`, `SET_MOISTURE_THRESHOLD`, `SET_REPORT_INTERVAL` and `CALIBRATE_SENSOR` must use versioned config PATCH instead of raw cloud commands. `CONFIG_SYNC` applies the full versioned configuration. `REQUEST_STATE` is read-only; `REBOOT` is cloud-only. No remote factory reset. A timeout does not prove the pump is stopped; query the reported state. See safety section for independent hardware limits.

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

## Local provisioning and LAN implementation

The endpoint tables, QR identity fields, challenge/token flow and request limits are defined in the [common local protocol](../../protocol/local-v1.md). Smart Soil implements that Wi-Fi SoftAP profile, using the ESP8266 minimal multicast PTR/SRV/TXT/A responder. A single TLS session is supported; local requests interrupt cloud WSS temporarily. For local SET_PUMP use the parameters and safety rules above. REQUEST_STATE is read-only, REBOOT cloud-only, physical reset only. Offline configuration writes return 409 CONFIG_SYNC_REQUIRED. Local command history reconciliation remains unimplemented.

## WSS

Exact /api/v1/ws/device path; bearer deviceToken and X-Device-ID. Client masks frames, verifies Sec-WebSocket-Accept, handles ping/pong, close, fragmented text, max payload 4096 bytes. HELLO random bootId, increasing sequence, state. Heartbeat 15s; state reports every applied report interval (default 5s) and on pump/sensor/config change. Authenticated HEARTBEAT_ACK establishes short-lived server clock. Unknown/stale time or expired command rejects execution. ACK then RESULT then STATE_REPORT; CONFIG_REPORT on successful CONFIG_SYNC. Full config version may advance past missed version, but version must increase and expectedVersion+1 equal desired version. No automatic expired start replay. Bounded exponential backoff/jitter. Authenticated WSS HTTP 401 revokes local credentials and automation. Offline revocation cannot be instantaneous.

## Safety and storage

Original GPIO5 IA/GPIO4 IB, ADC/pump/GPIO drivers unchanged. Auto default OFF, uncalibrated (712/294 reference for display), start <=30%, stop >=40%, 10s default max, hard 30s, cooldown 60s. Config max duration 1–30s, cooldown 30–86400s. Manual/auto same controller, boot cooldown, ADC failure stops output. pumpEnabled is commanded GPIO state, not measured physical water flow. No water-level, dry-run sensor, hardware cutoff or electrical safety certification. 100ms control task tick, 500ms ADC sample; separate low priority network task. Persist recent start IDs before activation, bounded RAM result cache; after reboot stored start ID is uncertain/conflict. Flash wear, power loss, task watchdog, physical output timing require real testing.

Historical legacy SDK storage used a protected 3-sector record at 0x3F0000–0x3F2FFF. Current SDK v3.4 uses NVS with CRC/schema validation; refer to the SDK guide for partition migration. Never overlap with filesystem/OTA. Verify flash layout before flashing. Hold FLASH/GPIO0 for 5s while running, release to reset local credentials and reboot; never hold at boot. Local reset doesn't remove Go binding: owner must unbind in server. Physical button and flash failure recovery must be verified on actual board.

## Acceptance gates

- CI host safety and RFC8032 tests, configured Debug and Release builds. No test claim without actual output.
- Real ESP8266 with disconnected pump: boot, physical reset, AP auth, scan, bad password, Wi-Fi loss, registration, pin mismatch rejection, local TLS pin, WSS, expiry/duplicates, ADC failure/config, persistent state, mDNS, revocation. Measure heap/stack and TLS latency/interoperability; legacy SDK memory may be insufficient.
- Test water pump only after above gates, with independent power cutoff and supervision. Validate timing, electrical startup behavior, watchdog and failure behavior.
