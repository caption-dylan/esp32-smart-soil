# Smart Home Go Server — Stage 3

Single-user installation identity, device provisioning, REST, SQLite, and authenticated WebSocket. The ESP8266 implementation is in [docs/stage-3b-esp8266.md](../docs/stage-3b-esp8266.md); the SwiftUI client is not implemented in this stage. This is a review implementation, not a production security certification.

## Run locally

Requires Go 1.23 or newer. The only direct external dependencies are coder/websocket and modernc.org/sqlite. The first build needs access to the Go module proxy to populate go.sum.

    cd server
    go mod tidy
    go test -race ./...
    go run ./cmd/server

Defaults to loopback 127.0.0.1:8766 and data/smart-home.sqlite3. The health endpoint is unauthenticated:

    curl http://127.0.0.1:8766/healthz

The app API uses Ed25519 installation signatures. Device enrollment uses a per-device HMAC-SHA256 secret because the legacy ESP8266 RTOS SDK firmware does not provide the Ed25519 primitive used by the phone app. A device cannot be claimed by serial number alone. Generate development enrollment material:

    go run ./cmd/enroll -id soil-00ABCDEF -out enrollment.json -device /tmp/soil-private.json -header ../include/device_secrets.h
    SMART_HOME_ENROLLMENT=enrollment.json go run ./cmd/server

Use the exact hardwareId reported by the device's local info endpoint. The enrollment file stores a per-device HMAC-SHA256 secret and SHA-256 hash of the high-entropy ownership proof. The generated firmware header is ignored by Git and must be compiled into the matching physical device. Keep device-private.json, enrollment.json and include/device_secrets.h confidential; never commit them or real Wi-Fi credentials/tokens. Do not reuse one device secret across devices.

## REST quick start

Create a random installation ID and Ed25519 key pair on the client. App public keys, signatures, challenges and tokens use unpadded base64url. Device registration proof is a 32-byte HMAC-SHA256 digest encoded as lowercase hex. The client signs the UTF-8 challenge message exactly as specified in protocol/stage-3.md.

    BASE=http://127.0.0.1:8766/api/v1
    curl -X POST "$BASE/auth/installations" -H 'Content-Type: application/json' -d '{"installationId":"example-installation","publicKey":"REPLACE_WITH_BASE64URL_PUBLIC_KEY"}'

After signing the challenge:

    curl -X POST "$BASE/auth/token" -H 'Content-Type: application/json' -d '{"installationId":"example-installation","challengeId":"REPLACE","signature":"REPLACE"}'

Use the returned token (placeholders are not real credentials):

    read -r TOKEN
    curl "$BASE/homes" -H "Authorization: Bearer $TOKEN"
    curl -X POST "$BASE/homes" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d '{"name":"My home"}'
    curl "$BASE/devices" -H "Authorization: Bearer $TOKEN"
    curl "$BASE/devices/DEVICE_ID/state" -H "Authorization: Bearer $TOKEN"
    curl -X POST "$BASE/devices/DEVICE_ID/commands" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d '{"commandId":"unique-client-generated-id","action":"SET_PUMP","params":{"enabled":true,"durationSeconds":10}}'
    unset TOKEN

A pump start requires an enrolled, online device advertising the pump capability. HTTP 202 only indicates acceptance, not physical success. The integration test simulates a device and signs challenges using generated test keys.

## Build and deploy

    bash scripts/build.sh
    # Copy the Linux binary and server deployment files to the server.
    sudo bash scripts/install.sh

The installation script creates a non-root service user. Copy enrollment.json to /etc/smart-home/enrollment.json (owner root, group smart-home, mode 0640), set SMART_HOME_PUBLIC_URL to the actual HTTPS origin and start:

    sudo systemctl enable --now smart-home
    sudo journalctl -u smart-home -f

Terminate TLS at Caddy or an equivalent trusted reverse proxy. See deploy/Caddyfile.example. Do not expose the plain HTTP listener publicly. The IP rate limiter uses the immediate peer address, so traffic through one proxy shares a bucket; configure ingress rate limits and review this before multi-user deployment. Back up the database with SQLite backup facilities, not by copying a live WAL database arbitrarily.

## Scope and known limitations

- SQLite creates the domain tables and indexes automatically on startup; JSON records preserve cross-platform fields. Home sharing is not enabled.
- The service uses a serialized transactional REST path, bounded WebSocket queues and periodic expiry. Capacity, TLS memory on ESP8266, and performance targets have not been benchmarked.
- Configuration commands use PATCH /devices/{id}/config with expectedVersion, not unversioned command actions. GET config is desired state; device state configVersion is reported state. On timeout the desired configuration is retained; clients must show the version mismatch and retry explicitly. No automatic replay of pump starts.
- Factory reset is intentionally rejected until a physical authorization protocol exists. Removing a device revokes its cloud credential, not its offline local credential; stage 3B must implement physical reset and local ownership revocation.
- If registration succeeds but its response is lost, cancel the pending provisioning session and create a new one. Do not reuse a consumed claim token.
- Installation recovery, APNs, device-local authentication and local-to-cloud command reconciliation require later design/implementation. Losing the installation key can make existing bindings inaccessible. Do not deploy to end users until recovery is solved.
- The current service stores latest sensor state and minute-bucket moisture history, retained for 30 days. Other metric history is not yet implemented.
- Existing firmware does not yet implement networking or independent safe pump state machine. Never assume cloud checks alone provide hardware safety. Test on a disconnected pump or simulated device first.

See [protocol/stage-3.md](../protocol/stage-3.md) for exact payloads, endpoint inventory and device message format.
