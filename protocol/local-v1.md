# Smart Home — common Wi-Fi provisioning and LAN protocol v1

Complements the [common cloud protocol](stage-3.md). This is the reusable local HTTP contract extracted from the implemented Smart Soil profile. Other devices can adopt it if they implement the same pairing, authentication and capability requirements.

## Transport and trust

Use HTTPS with a unique device certificate, verified by exact DER SHA-256 leaf fingerprint from the private pairing QR. Never bypass certificate checks. QR fields: hardwareId, devicePublicKey, ownershipProof, ssid, apPassword, localCertificateSHA256, localPort. The QR does not contain the private signing seed or TLS private key. Cloud requests use trusted certificate pinning; device Wi-Fi passwords remain local and are never sent to the cloud. Hardware-specific certificate algorithms, memory and connection limits belong in device profiles.

## Provisioning (AP HTTPS)

For the current Wi-Fi SoftAP profile, an unbound device opens a unique WPA2 SoftAP for five minutes at boot; connect using QR credentials, https://192.168.4.1:8443. AP listener binds only AP address. Bound device disables AP. If window expires reboot unbound device. App creates Go provisioning session before joining AP. Other device types may define a different transport in their profile; these endpoints describe the existing shared Wi-Fi flow, not a requirement for all possible hardware.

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

Discover _smarthome._tcp.local:8443; manual router-assigned IP fallback. Verify QR leaf pin and authenticate Authorization: Bearer LOCAL_TOKEN. Local online means reachable via LAN, not cloud online.

| Method /local/v1 path | Input | data |
|---|---|---|
| GET /state | none | DeviceState |
| GET /config | none | applied DeviceConfig |
| GET /health | none | healthy |
| GET /commands/challenge | none | one-time challenge, expiresIn=10 |
| POST /commands | commandId,challenge,action,params | id,status,errorCode |
| GET /commands/{id} | none | bounded recent result, 404 unknown |
| PATCH /config | — | 409 CONFIG_SYNC_REQUIRED |

New authenticated command needs fresh challenge, consumed on acceptance. Known ID returns cached result and never restarts output. REQUEST_STATE is read-only. REBOOT cloud-only. Factory reset physical. **Offline local configuration writes intentionally blocked** because the current common cloud protocol lacks bidirectional desired-version reconciliation; use cloud PATCH config while online. This remains a gap in original LAN config scope. Local command history is not yet reconciled to cloud. After uncertain result query actual state. Do not claim these gaps are completed.

Device-specific actions and configuration values follow the relevant [device profile](README.md). The current Smart Soil implementation is described in [its integration contract](../smart-soil/protocol/stage-3b.md).
