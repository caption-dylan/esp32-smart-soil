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

### One-command deployment from macOS/Linux

From the repository root (requires local Go, SSH, SCP and tar; target Linux with systemd, root or sudo access, flock, and curl for health checks):

    bash server/scripts/deploy.sh root@your-server
    bash server/scripts/deploy.sh -p 2222 -i ~/.ssh/id_ed25519 ubuntu@your-server
    bash server/scripts/deploy.sh my-ssh-alias

The script detects Linux amd64/arm64 on the target over SSH, cross-compiles using build.sh, packages only the binary and installation files, uploads the archive using SCP, then runs install.sh remotely. Existing server.env, enrollment.json and SQLite data are not copied or overwritten. First installation (or an inactive service) is left stopped for configuration. A running service is restarted and checked at http://127.0.0.1:8766/healthz; failure returns a nonzero exit and prints recent service logs. Use --health-url for a different loopback port and --no-restart to install without restarting. Without --caddy-ip, existing Caddy configuration is not modified. Temporary archives are cleaned up. SSH host verification is not bypassed. Interactive sudo is supported; noninteractive deployment requires root or configured passwordless sudo. IPv4, DNS names and SSH aliases are accepted (use an SSH alias for IPv6). No automatic rollback is performed; back up the database before upgrades.

### Caddy: shared server with public IPv4 HTTPS

Use the existing Caddy instance (2.11+). No second Caddy instance or domain
is required. Smart Home defaults to separate public HTTPS port 8443 and
loopback backend port 8767, leaving an existing 443 -> 8766 service alone.

    bash server/scripts/deploy.sh --caddy-ip YOUR_PUBLIC_IPV4 root@YOUR_PUBLIC_IPV4
    bash server/scripts/deploy.sh --caddy-ip YOUR_PUBLIC_IPV4 --caddy-port 9443 --backend-port 8768 my-ssh-alias

The deployment only replaces its own marked site in /etc/caddy/Caddyfile,
preserves global settings and other sites, validates the entire candidate,
backs up the old file under /var/backups/smart-home-caddy and reloads Caddy.
An occupied backend port belonging to another process is rejected before
installation. A conflicting Caddy site or listener must be resolved manually;
no existing service is stopped. The script synchronizes SMART_HOME_ADDR
and SMART_HOME_PUBLIC_URL in the Smart Home environment file. The database,
enrollment and unrelated settings are retained. Existing installations that
change origin may need to reconnect/re-enroll: iPhone identities are scoped
to the origin. Keep TCP 80/443 available for ACME and open the chosen public
HTTPS port in the firewall/security group. Caddy's Let's Encrypt shortlived
public IP certificate is renewed automatically. TLS verification stays enabled.

    curl -fsS https://YOUR_PUBLIC_IPV4:8443/healthz

First install remains stopped until enrollment is configured; start the
service manually before checking HTTPS. Running-service updates restart
the service and check the backend and external HTTPS. Global default_sni
is deliberately never modified; if it names a different IP, clients
without SNI may fail certificate selection. Review it manually with the
administrator and verify both existing and new sites. Actual firmware TLS
trust and IP SAN support must be tested on the board.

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
