# Stage 3B — ESP8266 device firmware

This stage adds the ESP8266 RTOS firmware side of the Smart Home protocol: protected settings, a SoftAP for first setup, local pairing/authentication, Wi-Fi scan and reconnect, sensor safety control, HMAC device registration, TLS WebSocket transport, command handling and physical network reset.

**Hardware output remains disabled by default.** `PUMP_ENABLED=0` in `include/config.h`. The relay is forced OFF by firmware in this build. Do not change this until the relay board, active level, power supply and pump wiring have been checked on the actual hardware.

## 1. First boot

Build and flash the normal firmware first:

    pio run -e debug
    pio run -e release

Open the serial monitor at **115200 baud**. On first boot the firmware prints:

- Device ID, for example `soil-00ABCDEF`
- SoftAP SSID, for example `SmartSoil-ABCDEF`
- Random WPA2 SoftAP password
- One-time 8-digit pairing code
- Local API address `http://192.168.4.1/local/v1`

The SoftAP is always available, including after the device joins the home Wi-Fi network. The password and pairing code are generated from the ESP8266 hardware random source and persisted in protected system-parameter storage.

The NodeMCU V2 FLASH button is GPIO0. Holding it LOW for **8 seconds after boot** clears local ownership, Wi-Fi credentials, cloud credentials and command replay state, creates new AP/pairing credentials and restarts the device. Pressing FLASH while resetting/powering on can enter the ROM download mode; do not hold it during power-on.

## 2. Local pairing

Connect the phone to the device SoftAP. The pairing endpoints accept requests only from the SoftAP subnet (192.168.4.0/24).

1. POST `/local/v1/pair/challenge` with `{"clientId":"<stable-random-installation-id>"}`.
2. The response contains `challengeId`, `challenge`, and `expiresIn=60`.
3. Compute the lowercase-hex HMAC-SHA256 proof using the 8-digit pairing code from the serial output. The exact UTF-8 message is five lines separated by LF, with no trailing LF:

       smart-home/local-pair/v1
       DEVICE_ID
       CHALLENGE_ID
       CHALLENGE
       CLIENT_ID

4. POST `/local/v1/pair/verify` with `{"clientId":"...","proof":"<64-lowercase-hex>"}`.
5. Store the returned 32-byte `localToken` securely in the phone. The pairing code is erased after successful pairing.

Pairing is rate-limited to one challenge per second. Five incorrect proofs lock pairing for five minutes. A physical reset is required to change the owner.

### Local request authentication

`GET /local/v1/info` is public and returns a per-boot `bootNonce`. All other local management endpoints require these headers:

- `X-Local-Client`: paired client ID
- `X-Local-Boot`: bootNonce from the latest info response
- `X-Local-Counter`: monotonically increasing decimal counter (start at 1 for each bootNonce)
- `X-Local-Signature`: lowercase-hex HMAC-SHA256

The signing key is the raw 32-byte localToken (decode its hex form). Hash the exact HTTP request body bytes; GET requests use an empty body. Sign this UTF-8 message, with no trailing LF:

    METHOD
    REQUEST_URI
    CLIENT_ID
    BOOT_NONCE
    COUNTER
    LOWERCASE_HEX_SHA256_OF_RAW_BODY

The signature is `hex(HMAC-SHA256(localTokenBytes, messageBytes))`. Counters must strictly increase. A signature captured in a previous boot is invalid because the bootNonce changes on restart. Send one request at a time and increment the counter only once per request.

## 3. Local API

All paths are prefixed with `/local/v1`. JSON request bodies are limited to 1 KB.

| Method | Path | Purpose |
|---|---|---|
| GET | `/info` | Device ID, AP, pairing and boot information |
| POST | `/pair/challenge` | Start first-owner pairing |
| POST | `/pair/verify` | Verify pairing code and receive local token |
| GET | `/wifi/status` | Station connection status, IP and RSSI |
| POST | `/wifi/scan` | Start an asynchronous scan |
| GET | `/wifi/scan` | Read scan results |
| POST | `/wifi/configure` | Set SSID/password; AP source only |
| GET | `/state` | Sensor and pump state |
| GET | `/config` | Calibration and safety configuration |
| PATCH | `/config` | Update raw calibration and safety limits |
| POST | `/commands` | Local pump/automatic-mode/state commands |
| GET | `/cloud/identity` | Hardware ID and one-time enrollment ownership proof |
| POST | `/cloud/provision` | Register device with Go service |
| GET | `/cloud/status` | Cloud WebSocket state |
| POST | `/cloud/disconnect` | Pause cloud connection until re-enabled/rebooted |

Wi-Fi credentials are accepted only when the TCP peer is connected through the device SoftAP. They are never sent to the Go cloud service. The device keeps the SoftAP enabled after station Wi-Fi connects.

## 4. Device enrollment and cloud binding

The Go server uses Ed25519 for phone installation identity. The ESP8266 RTOS firmware uses a unique per-device HMAC-SHA256 secret because this legacy SDK build does not include the phone-side Ed25519 implementation.

After the first boot, use the printed Device ID to generate a unique device secret and ownership proof:

    cd server
    go run ./cmd/enroll -id soil-00ABCDEF

This creates:

- `server/enrollment.json`: server-side per-device HMAC secret and ownership-proof hash
- `server/device-private.json`: private provisioning material for the device operator
- `include/device_secrets.h`: firmware header containing the device HMAC secret and ownership proof

All three files are ignored by Git. Keep them private. The generated firmware header is compiled into the matching physical device; do not share one header between devices. Rebuild and flash firmware after generating it. The device ID and local settings are stored in reserved flash sectors, so a normal application-only firmware upload should preserve them. Do not run a full-chip erase unless you intend to reset the device.

Copy `server/enrollment.json` to the Go server and set `SMART_HOME_ENROLLMENT` to its path. Restart the Go service to load the enrollment list.

On the phone, use the authenticated local endpoint `GET /local/v1/cloud/identity` to obtain `hardwareId` and `ownershipProof`. Create a provisioning session on the Go server with `homeId`, optional `roomId`, `hardwareId`, and `ownershipProof`. Send the returned `sessionId` and `claimToken` to the device using `POST /local/v1/cloud/provision` with:

    {
      "serverUrl": "https://smart-home.example.net",
      "sessionId": "<one-time-session-id>",
      "claimToken": "<one-time-claim-token>"
    }

The server URL must be an HTTPS origin, without an API path. The firmware resolves DNS, validates the TLS chain using the dedicated CA flashed to sector 0x3F7, registers with HMAC-SHA256, stores the returned device token, and upgrades the same TLS connection to WSS at `/api/v1/ws/device`.

The registration HMAC message is four UTF-8 lines separated by LF, with no trailing LF:

    smart-home/device/v1
    HARDWARE_ID
    SESSION_ID
    CLAIM_TOKEN

The digest is lowercase hex. The server verifies it against the unique per-device secret. The claim token is one-time and expires after five minutes. If the registration response is lost after the server consumes the claim token, create a new provisioning session and remove any orphaned server-side device record before retrying.

## 5. TLS CA certificate

The firmware uses the legacy ESP8266 `espconn` TLS client. It loads the trusted CA certificate image from flash sector **0x3F7** (address **0x3F7000**). Build and flash the dedicated public root CA:

    PORT=/dev/cu.usbserial-120 bash tools/flash_ca.sh /path/to/smart-home-root-ca.pem

Use a dedicated private CA that signs only the Smart Home server certificate. The legacy `espconn` API does not expose reliable hostname verification; do not trust a broad public root CA. The Caddy example should use the matching certificate/key:

    smart-home.example.net {
        tls /etc/smart-home/tls/server.crt /etc/smart-home/tls/server.key
        reverse_proxy 127.0.0.1:8766
    }

The CA private key stays on the server. Only its public certificate is flashed to the ESP8266. The later iOS client must also be configured to trust the chosen CA.

Reserved 4 MB flash sectors:

- `0x3F4–0x3F6`: protected application settings
- `0x3F7`: espconn CA certificate
- `0x3F8–0x3FA`: SDK system parameters
- `0x3FB`: RF calibration sector

Do not use this flash map on a different flash size/layout without reviewing it.

## 6. Irrigation safety

- Sensor sampling remains 500 ms and averages eight ADC samples.
- The sensor must report valid data within 1.5 seconds; stale/error data forces the pump OFF.
- Manual pump runs require a duration and are limited to 1–30 seconds (default 10).
- Pump cooldown is 30–3600 seconds (default 60).
- Automatic mode defaults OFF and requires valid sensor data, calibration and non-zero hysteresis. This stage preserves the existing firmware's raw threshold direction: it requests the pump when `raw <= thresholdRaw` and releases when `raw >= thresholdRaw + hysteresisRaw`. With the current dry-high / wet-low calibration this means a higher moisture percentage triggers the request. Confirm that this is the intended pump behavior before ever enabling the output; do not assume it is the usual dry-soil watering direction.
- The controller is the only code path that changes pump output. Sensor sampling and network callbacks never drive the GPIO directly.
- Command IDs and last command result are persisted before execution. A duplicate command is not executed again. A command interrupted by reboot is reported as failed.
- Cloud commands are checked against server time learned from the HTTPS/WSS response and heartbeat acknowledgements. If the clock is not synchronized or the command is expired, the device rejects it.
- `PUMP_ENABLED=0` by default. Capabilities advertise pump/auto-mode writes as unavailable in this build. Local and cloud pump-start commands are rejected. The GPIO is held low.

**Do not enable the pump output remotely.** First verify the relay module's active level, boot-time pin state, flyback/driver circuit, supply isolation and pump power path with the pump disconnected. Only after bench testing should `PUMP_ENABLED` be changed to 1 in a reviewed firmware build. The software limits do not replace independent hardware protection.

## 7. Build and verification

    pio run -e debug
    pio run -e release

The GitHub Actions workflow builds both environments. This implementation has not yet been flashed or tested on a physical ESP8266 in this stage. CI results and hardware verification must be checked before marking the stage production-ready.

## 8. Security and limitations

- `system_param_save_with_protect` provides protected writes/CRC recovery; it does **not** encrypt secrets at rest. A physical flash dump can recover local tokens and device HMAC secrets compiled into firmware.
- The legacy espconn TLS API validates a configured CA chain but does not provide dependable hostname verification. The dedicated private CA restriction is important.
- Local HTTP is restricted to the device SoftAP and authenticated with HMAC, but is not itself TLS.
- No secure boot, flash encryption, secure element, OTA update, certificate rotation or key recovery is implemented.
- Factory reset is physical-only. It clears local owner, Wi-Fi and cloud credentials; it does not automatically delete the old cloud-side device record.
- If a local token is lost, the physical reset button is required. If the device HMAC secret is lost, re-enrollment requires replacing the device enrollment and firmware header.
- Wi-Fi connection, TLS interoperability, scan behavior, memory use, relay polarity, sensor safety and reconnection behavior still require real-board testing.
