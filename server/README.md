# Smart Home Go Server — Stage 3

Single-user installation identity, device provisioning, REST, SQLite, and authenticated WebSocket. The ESP8266 firmware and SwiftUI project are intentionally unchanged. This is a review implementation, not a production security certification.

## Run locally

Requires Go 1.23 or newer. The only direct external dependencies are coder/websocket and modernc.org/sqlite. The first build needs access to the Go module proxy to populate go.sum.

    cd server
    go mod tidy
    go test -race ./...
    go run ./cmd/server

Defaults to loopback 127.0.0.1:8766 and data/smart-home.sqlite3. The health endpoint is unauthenticated:

    curl http://127.0.0.1:8766/healthz

The app and device APIs require authentication. A device cannot be claimed by serial number alone. Generate development enrollment material:

    go run ./cmd/enroll -id soil-01 -out enrollment.json -device /tmp/soil-01-private.json
    SMART_HOME_ENROLLMENT=enrollment.json go run ./cmd/server

Keep the private seed and ownership proof confidential. The server enrollment file contains the public key and SHA-256 hash of the high-entropy ownership proof, not the private key. Production device enrollment and secure credential storage must be implemented in stage 3B. Never commit private material, enrollment files, real Wi-Fi credentials or tokens.

## REST quick start

Create a random installation ID and Ed25519 key pair on the client. Public keys, signatures, challenges and tokens use unpadded base64url. The client signs the UTF-8 challenge message exactly as specified in protocol/stage-3.md.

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

### One-command update and deployment from macOS/Linux

From the repository root, use the update wrapper to fetch and fast-forward the local main branch, cross-compile for the remote Linux architecture, upload, install, restart, and verify health:

    bash server/scripts/update.sh root@your-server
    bash server/scripts/update.sh -p 2222 -i ~/.ssh/id_ed25519 ubuntu@your-server
    bash server/scripts/update.sh my-ssh-alias
    bash server/scripts/update.sh --health-url http://127.0.0.1:8767/healthz root@your-server

The wrapper fetches `origin/main` and creates a detached temporary Git worktree at that revision. It does not switch the current branch, modify the current working tree, or require local changes to be committed/stashed. The temporary worktree is removed after deployment. Use `--no-pull` to deploy the already-fetched `origin/main` without fetching. All other options are forwarded to `deploy.sh`.

The lower-level deployment script remains available when the code has already been updated:

    bash server/scripts/deploy.sh root@your-server
    bash server/scripts/deploy.sh -p 2222 -i ~/.ssh/id_ed25519 ubuntu@your-server
    bash server/scripts/deploy.sh my-ssh-alias

The script detects Linux amd64/arm64 on the target over SSH, cross-compiles using build.sh, packages only the binary and installation files, uploads the archive using SCP, then runs install.sh remotely. Existing server.env, enrollment.json and SQLite data are not copied or overwritten. First installation (or an inactive service) is left stopped for configuration. A running service is restarted and checked at http://127.0.0.1:8766/healthz; failure returns a nonzero exit and prints recent service logs. Use --health-url for a different loopback port and --no-restart to install without restarting. Without --caddy-ip, existing Caddy configuration is not modified. Temporary archives are cleaned up. SSH host verification is not bypassed. Interactive sudo is supported; noninteractive deployment requires root or configured passwordless sudo. IPv4, DNS names and SSH aliases are accepted (use an SSH alias for IPv6). No automatic rollback is performed; back up the database before upgrades.

### Caddy: share the existing public IP and HTTPS port 443

With an existing simple https://IP site, run from the repository root:

    bash server/scripts/deploy.sh --caddy-ip YOUR_PUBLIC_IPV4 root@YOUR_PUBLIC_IPV4

The default internal Smart Home port is 8767 (--backend-port overrides it).
The installer uses Python 3 to merge a marked handle_path /soil/* into the
existing IP site, wraps the original simple reverse_proxy in a fallback
handle, and validates and backs up the full Caddyfile before reload.
Global options, TLS and other sites are retained. Complex/imported routes
or duplicate sites are rejected; configure such sites manually.
The previous installer-owned standalone HTTPS site is migrated away.
No additional public port or domain is needed. SMART_HOME_PUBLIC_URL
becomes https://YOUR_PUBLIC_IPV4/soil; SMART_HOME_ADDR is 127.0.0.1:8767.
Use that exact URL in iPhone settings. Existing origin-scoped identities
are not automatically migrated. Configure enrollment and start the service
on first installation; check:

    curl -fsS https://YOUR_PUBLIC_IPV4/soil/healthz

Generate ESP credentials using create-device-header.py --host YOUR_PUBLIC_IPV4
--port 443 --cloud-path /soil, with the required device JSON and cloud
certificate. Existing credential headers retain root routing until their
DEVICE_CLOUD_PATH is explicitly set to "/soil" and firmware is rebuilt.
ESP still pins the leaf certificate, so Caddy certificate renewals require
a trusted pin update; path support does not solve automatic TLS trust
rotation. Never bypass certificate verification.

### Manual installation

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


## Full destructive reset (all installations, homes and devices)

**Danger: this permanently removes all server-side app installations/auth sessions, homes, rooms, memberships, devices, device credentials, device states/configs, commands, history, provisioning sessions, and automation data.** It also replaces the server enrollment file with a newly generated device identity. The script makes a private backup first; backups contain sensitive credentials and must be protected. This does not erase the physical ESP8266 flash automatically.

Run on the Mac from the repository root. Use the same cloud host/port/path and trusted CA bundle as the current firmware. For the IP-based deployment described above:

    bash smart-soil/scripts/reset-all-devices.sh \
      --server root@YOUR_SERVER_IP \
      --cloud-host YOUR_SERVER_IP \
      --port 443 \
      --cloud-path /soil \
      --cloud-ca /path/to/trusted-cloud-ca.pem \
      --hardware-id soil-01

If the service is served from the root path rather than /soil, omit `--cloud-path /soil`. The script generates a new Ed25519 enrollment/private device identity, uploads the new enrollment file, runs the guarded remote reset, replaces the local ignored `smart-soil/include/device_secrets.h` and `smart-soil/device-qr.json`, and preserves the previous local files under `~/.smart-home-reset/<timestamp>/previous-local-identity`. It also creates `smart-soil/device-qr.png` when `qrencode` is installed (`brew install qrencode`).

The remote reset helper stops the service, backs up the SQLite database and old enrollment file under `/var/backups/smart-home-reset/<UTC timestamp>/`, clears every application table in one SQLite transaction, installs the new enrollment, restarts the service and checks `/healthz`. If the reset or health check fails, it restores the database and enrollment backup. The script requires root/sudo on the server and the `sqlite3`, `curl`, and `python3` commands there.

After the script succeeds, disconnect pump power and erase the ESP8266's old NVS/binding before flashing the new identity:

    bash smart-soil/scripts/sdk-build.sh release backup /dev/cu.usbserial-110
    bash smart-soil/scripts/sdk-build.sh release erase /dev/cu.usbserial-110
    bash smart-soil/scripts/sdk-build.sh release flash /dev/cu.usbserial-110

The erase command asks for the exact confirmation `ERASE-ESP8266`. Then open SmartHome, authenticate again if prompted, create/select a new home, scan the new QR and complete provisioning. Keep the generated `device-private.json`, `enrollment.json`, `device_secrets.h`, QR payload and server backups private. Do not commit or send them in chat.

## Authenticated ESP8266 firmware OTA

Set `SMART_HOME_FIRMWARE_DIR=/var/lib/smart-home/firmware` in `/etc/smart-home/server.env`. The service user must be able to read the published directory. The deploy service already permits writes beneath `/var/lib/smart-home`; keep firmware files private and do not expose this directory through Caddy as a static file root.

Publish a built image from the firmware project:

```bash
python3 smart-soil/scripts/publish-ota.py \
  --firmware smart-soil/.sdk-build/<build-directory>/smart-soil.bin \
  --version 2.4.0 \
  --output-dir /var/lib/smart-home/firmware
```

The publisher writes `manifest.json` and `<version>/smart-soil.bin`. The authenticated endpoints are:

- `GET /api/v1/devices/{id}/firmware/manifest`
- `GET /api/v1/devices/{id}/firmware/download?version={version}`

Both require the device's existing `Authorization: Bearer <DeviceToken>` and `X-Device-ID: {id}` headers. The token hash must match the credential stored for that exact device, and the device must still be registered as Smart Soil. The manifest is checked against the actual image size and SHA-256 before it is returned; the download is streamed with HTTP range support. Do not put the firmware directory behind a public static route.
