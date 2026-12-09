#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
valid_ipv4() {
    [[ "$1" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    (( a <= 255 && b <= 255 && c <= 255 && d <= 255 )) || return 1
    # Reject common private, reserved and non-routable ranges; ACME validates public reachability.
    (( a > 0 && a < 224 && a != 10 && a != 127 )) || return 1
    if (( (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168) || (a == 100 && b >= 64 && b <= 127) ||
          (a == 192 && b == 0) || (a == 198 && (b == 18 || b == 19)) ||
          (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113) )); then return 1; fi
    return 0
}
# May be sourced for local input validation without changing any files.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then return 0; fi
[[ $# == 3 ]] || fail 'Usage: configure-caddy.sh PUBLIC_IPV4 BACKEND_PORT HTTPS_PORT'
ip="$1"; port="$2"; https_port="$3"
valid_ipv4 "$ip" || fail 'Use a public IPv4 address for a publicly trusted IP certificate.'
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || fail 'Invalid backend port.'
[[ "$https_port" =~ ^[1-9][0-9]{0,4}$ ]] && (( https_port <= 65535 )) || fail 'Invalid HTTPS port.'
[[ "$https_port" != "$port" && "$https_port" != 80 ]] || fail 'HTTPS port must differ from backend port and port 80.'
origin="https://$ip"
if [[ "$https_port" != 443 ]]; then origin="$origin:$https_port"; fi
[[ "$(uname -s)" == Linux && "$(id -u)" == 0 ]] || fail 'Run on Linux as root.'
command -v caddy >/dev/null || fail 'Install Caddy 2.11+ from https://caddyserver.com/docs/install before deploying.'
version="$(caddy version)"
[[ "$version" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+) ]] || fail "Cannot verify Caddy version: $version"
(( BASH_REMATCH[1] > 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 11) )) || fail "Caddy 2.11+ required for public IP certificates; installed: $version"
config=/etc/caddy/Caddyfile
env=/etc/smart-home/server.env
[[ -f "$config" && ! -L "$config" ]] || fail 'Expected a regular /etc/caddy/Caddyfile. Custom Caddy layouts require manual configuration.'
[[ -f "$env" && ! -L "$env" ]] || fail 'Expected /etc/smart-home/server.env; install the service first.'
systemctl cat caddy >/dev/null 2>&1 || fail 'Caddy systemd service not found.'
# A stock Caddyfile systemd service is required; do not change a JSON/custom service.
exec_start="$(systemctl show caddy -p ExecStart --value)"
[[ "$exec_start" == *'/etc/caddy/Caddyfile'* ]] || fail 'Caddy is not using /etc/caddy/Caddyfile.'
# Keep all other sites and reject malformed or duplicated managed sections.
candidate="$(mktemp /etc/caddy/.smart-home.XXXXXXXX)"
env_candidate="$(mktemp /etc/smart-home/.server.env.XXXXXXXX)"
cleanup() { rm -f -- "$candidate" "$env_candidate"; }
trap cleanup EXIT
awk '
  $0 == "# BEGIN SMART-HOME MANAGED IP" { if (inside || seen++) exit 2; inside=1; next }
  $0 == "# END SMART-HOME MANAGED IP" { if (!inside) exit 2; inside=0; next }
  !inside { print }
  END { if (inside) exit 2 }
' "$config" > "$candidate" || fail 'Invalid managed Caddy section; original configuration preserved.'
# Never change global default_sni or unrelated sites in a shared instance.
# Verify the existing TLS configuration using the public HTTPS health check.
cat >> "$candidate" <<EOF

# BEGIN SMART-HOME MANAGED IP
$origin {
    tls {
        issuer acme {
            dir https://acme-v02.api.letsencrypt.org/directory
            profile shortlived
        }
    }
    reverse_proxy 127.0.0.1:$port
}
# END SMART-HOME MANAGED IP
EOF
# Preserve the original Caddyfile mode and ownership. Validate the entire config
# (including imports relative to /etc/caddy) before replacing it.
chmod --reference="$config" "$candidate"
chown --reference="$config" "$candidate"
caddy validate --config "$candidate" --adapter caddyfile || fail 'Caddy configuration validation failed; existing sites were not changed.'
awk -v origin="$origin" -v addr="127.0.0.1:$port" '
  /^[[:space:]]*SMART_HOME_PUBLIC_URL[[:space:]]*=/ { if (!seen_url++) print "SMART_HOME_PUBLIC_URL=" origin; next }
  /^[[:space:]]*SMART_HOME_ADDR[[:space:]]*=/ { if (!seen_addr++) print "SMART_HOME_ADDR=" addr; next }
  { print }
  END {
    if (!seen_url) print "SMART_HOME_PUBLIC_URL=" origin
    if (!seen_addr) print "SMART_HOME_ADDR=" addr
  }
' "$env" > "$env_candidate"
chmod --reference="$env" "$env_candidate"
chown --reference="$env" "$env_candidate"
install -d -m 0700 /var/backups/smart-home-caddy
backup="$(mktemp /var/backups/smart-home-caddy/Caddyfile.XXXXXXXX)"
cp -p -- "$config" "$backup"
mv -f -- "$candidate" "$config"
if systemctl is-active --quiet caddy; then
    if ! systemctl reload caddy; then
        cp -p -- "$backup" "$config"
        systemctl reload caddy || true
        fail "Caddy reload failed; original file restored from $backup. Check journalctl -u caddy."
    fi
else
    if ! systemctl start caddy; then
        cp -p -- "$backup" "$config"
        fail "Caddy start failed; original file restored from $backup. Check listener port conflicts and journalctl -u caddy."
    fi
fi
systemctl enable caddy
mv -f -- "$env_candidate" "$env"
printf 'Caddy configured: %s -> http://127.0.0.1:%s\n' "$origin" "$port"
printf 'Previous Caddyfile: %s\n' "$backup"
printf 'ACME issuance is asynchronous; keep TCP 80/443 and the configured HTTPS port reachable. No TLS verification bypass is enabled.\n'
