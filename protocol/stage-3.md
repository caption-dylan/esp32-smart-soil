# Smart Home — common cloud protocol v1

All REST paths below use /api/v1. JSON field names are camelCase, dates RFC3339 UTC. Response envelope: code, message, data, requestId, timestamp. Access and refresh tokens are opaque; access TTL 15 minutes, refresh TTL 30 days. Refresh rotates both. Send Authorization: Bearer TOKEN. IDs are opaque strings, not MAC addresses.

## Installation identity

POST /auth/installations: installationId, publicKey -> installationId, challengeId, challenge. Sign UTF-8 bytes of these four lines joined by a single LF (no final LF):

    smart-home/install/v1
    INSTALLATION_ID
    CHALLENGE_ID
    CHALLENGE

POST /auth/token: installationId, challengeId, signature -> accessToken, refreshToken, expiresIn. Challenge single-use, expires after 2 minutes.
POST /auth/refresh: refreshToken -> new tokens.
POST /auth/revoke: refreshToken -> revoked.

## Home and room

- GET /homes -> items
- POST /homes: name -> Home
- PATCH /homes/{id}: name -> Home
- DELETE /homes/{id} -> deleted (no remaining rooms or devices)
- GET /homes/{id}/rooms -> items
- POST /homes/{id}/rooms: name, optional icon and sortOrder -> Room
- PATCH /rooms/{id}: optional name, icon, sortOrder -> Room
- DELETE /rooms/{id} -> deleted (no devices or active provisioning)

## Device provisioning

POST /provisioning/sessions: homeId, nullable roomId, hardwareId, ownershipProof -> sessionId, claimToken, expiresAt. Requires pre-enrolled hardwareId, Ed25519 publicKey and SHA-256 ownership proof hash. The ownership proof should contain at least 128 bits of entropy.

GET /provisioning/sessions/{id} -> ProvisioningSession (never returns claim token/hash).
POST /provisioning/sessions/{id}/retry -> new claimToken and expiresAt before device registration.
DELETE /provisioning/sessions/{id} -> cancelled, revokes pending registered device if any.
POST /provisioning/sessions/{id}/complete: deviceId -> device, bindingStatus; requires an authenticated online device.

POST /devices/register: hardwareId, model, firmwareVersion, protocolVersion=1, type, capabilities, registrationProof, devicePublicKey, sessionId, claimToken -> deviceId, deviceToken, heartbeatInterval, wsUrl.

The device signs the four UTF-8 lines:

    smart-home/device/v1
    HARDWARE_ID
    SESSION_ID
    CLAIM_TOKEN

DevicePublicKey must match pre-enrollment. Both signatures and keys use unpadded base64url. The claim token is consumed transactionally and expires in five minutes. Device token is shown only on registration. Store it securely. Wi-Fi credentials must never be sent to this API.

## Device management and commands

- GET /devices?homeId=&roomId=&type= -> items
- GET /devices/{id} -> Device
- PATCH /devices/{id}: optional name, homeId, roomId (null clears it), sortOrder -> Device
- DELETE /devices/{id} -> unbound
- GET /devices/{id}/state -> DeviceState (cloud online flag)
- GET /devices/{id}/capabilities -> items
- GET /devices/{id}/history?startTime=&endTime=&metric=&cursor=&limit= -> items, nextCursor
- GET /devices/{id}/commands?cursor=&limit= -> items, nextCursor
- GET /commands/{id} -> Command
- POST /devices/{id}/commands: commandId, action, params, optional expiresAt -> Command, HTTP 202
- GET /devices/{id}/config -> desired DeviceConfig
- PATCH /devices/{id}/config: expectedVersion, changes, commandId -> desiredConfigVersion, command

REQUEST_STATE and REBOOT use empty params; REBOOT is cloud-only in the current profile. FACTORY_RESET is rejected until physical authorization exists. SET_REPORT_INTERVAL uses versioned config PATCH instead of a raw command. CONFIG_SYNC contains config, expectedVersion and changes. Device reports applied version in state or CONFIG_REPORT. Device-specific commands, properties, configuration fields and physical safety bounds are defined in each device profile. Firmware must enforce its safety rules independently, including on local requests.

Same commandId and same parameters returns original record; conflicting parameters -> 409. Do not enqueue new commands for offline devices. Default expiry 10 seconds, maximum 60 seconds. SENT means accepted to live outbound path, not an ACK. ACKNOWLEDGED/EXECUTING/SUCCESS/FAILED/TIMEOUT are separately tracked. TIMEOUT is not proof of physical execution or termination; query state.

## WebSocket

Device: GET /ws/device with Authorization: Bearer DEVICE_TOKEN and X-Device-ID. Client: GET /ws/client with installation access token. Both use the same envelope: type, messageId, deviceId, timestamp, payload. Device messages must match authenticated deviceId. Message IDs use ASCII letters, digits, hyphens or underscores.

First message HELLO payload: firmwareVersion, state (DeviceState with correct deviceId, bootId, sequence, configVersion, properties). The service considers the device online after valid HELLO. Device sends HEARTBEAT every 15 seconds; response HEARTBEAT_ACK includes serverTime. 45 seconds of inactivity -> offline. STATE_REPORT payload is DeviceState; sequence strictly increases within bootId. Server sets receivedAt and online. Initial reconnect may repeat the latest sequence in HELLO; no stale state may replace newer state in the same boot.

Server sends COMMAND payload (Command). Device sends COMMAND_ACK payload {commandId,status: ACKNOWLEDGED or EXECUTING or FAILED,errorCode?}; COMMAND_RESULT payload {commandId,status: SUCCESS or FAILED,errorCode?}. CONFIG_REPORT payload DeviceConfig. Send STATE_REPORT after changing physical state. Clients receive STATE_CHANGED, COMMAND_CHANGED, DEVICE_ONLINE, DEVICE_OFFLINE, scoped to owned devices. On reconnect clients re-fetch snapshots. ERROR payload includes code and messageId.

Bounded queue overload disconnects the slow peer. Device must reconnect with randomized exponential backoff; server never replays expired commands. Device must independently deduplicate commandId and reject expired commands.

## Errors

400 INVALID_ARGUMENT; 401 UNAUTHORIZED; 403 FORBIDDEN / INVALID_DEVICE_PROOF; 404 NOT_FOUND; 409 RESOURCE_CONFLICT; 410 SESSION_EXPIRED; 422 UNSUPPORTED_COMMAND / SAFETY_LIMIT_REACHED / FIRMWARE_INCOMPATIBLE; 429 RATE_LIMITED; 503 DEVICE_OFFLINE; 500 STORAGE_ERROR. COMMAND_TIMEOUT and DEVICE_EXECUTION_FAILED are asynchronous command errors. Wi-Fi scan/auth/network errors belong to the later device-local provisioning protocol.

## Shared data model and device profiles

See [server models](../server/internal/model/model.go). The device registration advertises a `type`, `model`, `protocolVersion` and `capabilities`. A capability describes key, type, readable, writable, optional unit, minValue, maxValue and step. These describe supported operations; they do not bypass server validation or firmware safety checks.

`DeviceState` has common identity, online, bootId, sequence, configVersion, wifiRssi, uptimeSeconds, errorCode, reportedAt and receivedAt fields. Its `properties` object carries profile-specific values. History entries use metric, numeric value and recordedAt; metric meaning and range belong to the profile. Do not infer physical state from command acceptance.

Versioned configuration uses common deviceId, version, updatedAt and reportIntervalSeconds fields and profile-specific settings. **Current implementation limitation:** the Go and Swift `DeviceConfig` structs, configuration validation, command dispatch and history handling still include Smart Soil-specific fields. This document separates contracts, not runtime implementations. New device types require explicit server/app profile support; arbitrary capabilities are not automatically executable.

See [protocol index](README.md) for device profiles and [common local protocol](local-v1.md) for Wi-Fi provisioning and authenticated LAN access.

### Update device location

`PATCH /api/v1/devices/{id}` accepts optional `homeId` in addition to `name`, `roomId` and `sortOrder`. Both homes must belong to the authenticated installation. When home changes, the old room is cleared unless a valid target room is explicitly provided. A null room means unassigned. Incomplete provisioning cannot move between homes. Device ID, credentials, config, state, commands and history remain unchanged; the completed binding session is reindexed with the device in the same transaction.
