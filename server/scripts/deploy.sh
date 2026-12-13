#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Read the effective process environment after restart; never source server.env.
detect_health_url() {
    local pid addr='' line port
    pid="$(systemctl show smart-home -p MainPID --value)"
    if [[ "$pid" =~ ^[1-9][0-9]*$ && -r "/proc/$pid/environ" ]]; then
        while IFS= read -r -d '' line; do
            case "$line" in SMART_HOME_ADDR=*) addr="${line#*=}";; esac
        done < "/proc/$pid/environ"
    elif [[ -r /etc/smart-home/server.env ]]; then
        addr="$(awk '/^[[:space:]]*SMART_HOME_ADDR[[:space:]]*=/ {sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print}' /etc/smart-home/server.env | tail -n 1)"
        case "$addr" in
            \"*\") addr="${addr:1:${#addr}-2}" ;;
            \'*\') addr="${addr:1:${#addr}-2}" ;;
        esac
    fi
    addr="${addr:-127.0.0.1:8766}"
    if [[ "$addr" =~ ^(127\.0\.0\.1|localhost|0\.0\.0\.0|):([1-9][0-9]{0,4})$ ]]; then
        port="${BASH_REMATCH[2]}"
        (( port <= 65535 )) || return 1
        printf 'http://127.0.0.1:%s/healthz\n' "$port"
    elif [[ "$addr" =~ ^(\[::\]|\[::1\]):([1-9][0-9]{0,4})$ ]]; then
        port="${BASH_REMATCH[2]}"
        (( port <= 65535 )) || return 1
        printf 'http://[::1]:%s/healthz\n' "$port"
    else
        return 1
    fi
}

# Internal entry point: invoked on the Linux host after SCP and extraction.
if [[ "${1:-}" == --remote-install ]]; then
    [[ $# == 5 && "$(uname -s)" == Linux && "$(id -u)" == 0 ]] || fail 'Remote installation requires Linux and root.'
    restart="$2"; health_url="$3"; caddy_ip="$4"; caddy_port="$5"
    [[ "$restart" == 0 || "$restart" == 1 ]] || fail 'Invalid restart option.'
    command -v systemctl >/dev/null || fail 'systemd is required.'
    command -v flock >/dev/null || fail 'flock is required.'
    exec 9>/run/lock/smart-home-deploy.lock
    flock -n 9 || fail 'Another deployment is running.'
    was_active=0
    if systemctl is-active --quiet smart-home; then was_active=1; fi
    if [[ "$was_active" == 1 && "$restart" == 1 ]]; then
        command -v curl >/dev/null || fail 'curl is required for the health check.'
    fi
    if [[ -n "$caddy_ip" ]]; then
        command -v caddy >/dev/null || fail 'Install Caddy 2.11+ from https://caddyserver.com/docs/install first.'
        command -v curl >/dev/null || fail 'curl is required for HTTPS verification.'
        command -v ss >/dev/null || fail 'Install iproute2 (ss) to check port conflicts.'
        backend_port="${health_url##*:}"
        backend_port="${backend_port%/healthz}"
        [[ "$was_active" == 0 || "$restart" == 1 ]] || fail 'Caddy configuration of a running service requires restart; omit --no-restart.'
        listeners="$(ss -H -ltnp "sport = :$backend_port")"
        if [[ -n "$listeners" ]]; then
            pid="$(systemctl show smart-home -p MainPID --value 2>/dev/null || true)"
            if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]] ||
                printf '%s\n' "$listeners" | grep -vF "pid=$pid," >/dev/null; then
                fail "Backend port $backend_port is occupied by another service; choose --backend-port."
            fi
        fi
    fi
    bash "$ROOT/scripts/install.sh"
    if [[ -n "$caddy_ip" ]]; then
        bash "$ROOT/scripts/configure-caddy.sh" "$caddy_ip" "$backend_port" "$caddy_port"
    fi
    if [[ "$was_active" == 1 && "$restart" == 1 ]]; then
        if ! systemctl restart smart-home; then
            journalctl -u smart-home -n 30 --no-pager >&2 || true
            fail 'Service restart failed; check logs on the server.'
        fi
        auto_health=0
        if [[ -z "$health_url" ]]; then auto_health=1; fi
        last_error="Service not ready"
        checked_url=""
        for ((attempt=1; attempt<=15; attempt++)); do
            if [[ "$auto_health" == 1 ]]; then
                health_url="$(detect_health_url)" || health_url=""
            fi
            if [[ -n "$health_url" && "$checked_url" != "$health_url" ]]; then
                printf 'Checking health: %s\n' "$health_url"
                checked_url="$health_url"
            fi
            if [[ -z "$health_url" ]]; then
                last_error="Cannot determine SMART_HOME_ADDR; specify --health-url."
            elif ! systemctl is-active --quiet smart-home; then
                last_error="smart-home.service is not active"
            elif last_error="$(curl --noproxy '*' -fsS --max-time 2 -o /dev/null -w 'HTTP %{http_code}' "$health_url" 2>&1)" && [[ "$last_error" == "HTTP 200" ]]; then
                printf 'Deployment healthy: %s\n' "$health_url"
                if [[ -n "$caddy_ip" ]]; then
                    printf 'SMART_HOME_CHECK_PUBLIC_HTTPS\n'
                fi
                exit 0
            fi
            sleep 1
        done
        journalctl -u smart-home -n 30 --no-pager >&2 || true
        printf 'Health URL: %s\nLast check: %s\n' "${health_url:-undetected}" "$last_error" >&2
        fail 'Health check failed; deployment is not verified.'
    elif [[ "$was_active" == 1 ]]; then
        printf 'Installed; restart skipped. The running process may still use the old version.\n'
    else
        printf 'Installed; service was not running and has not been started.\n'
        printf 'Configure /etc/smart-home/server.env and enrollment.json if needed, then run: sudo systemctl enable --now smart-home\n'
    fi
    exit 0
fi

usage() {
    cat <<'HELP'
Usage: bash server/scripts/deploy.sh [options] user@host
  -p, --port PORT       SSH port (default: SSH configuration)
  -i, --identity FILE   SSH private key (default: SSH configuration/agent)
  --public-key          Require SSH public-key authentication; no password fallback
  --batch               Noninteractive SSH/SCP (requires unlocked key or agent)
  --arch amd64|arm64    Target architecture (default: detect on server)
  --health-url URL      Loopback health URL (default: detect server SMART_HOME_ADDR)
  --caddy-ip IP         Configure Caddy with a public IPv4 HTTPS certificate
  --caddy-port PORT     Shared HTTPS port (443 only)
  --backend-port PORT   Smart Home loopback port (default with Caddy: 8767)
  --no-restart          Install files without restarting a running service
  -h, --help            Show help
Example: bash server/scripts/deploy.sh --public-key -i ~/.ssh/id_ed25519 root@host
Example: bash server/scripts/deploy.sh --batch my-ssh-alias
A host alias from ~/.ssh/config is also accepted. First install does not start
an unconfigured service. SSH host key verification remains enabled.
HELP
}
port=""; identity=""; arch=""; target=""; restart=1; caddy_ip=""
public_key=0; batch=0
caddy_port=""; backend_port=""; health_url=""
need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || fail "Missing value for $1"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--port) need_value "$@"; port="$2"; shift 2 ;;
        -i|--identity) need_value "$@"; identity="$2"; shift 2 ;;
        --public-key) public_key=1; shift ;;
        --batch) batch=1; public_key=1; shift ;;
        --arch) need_value "$@"; arch="$2"; shift 2 ;;
        --health-url) need_value "$@"; health_url="$2"; shift 2 ;;
        --caddy-ip) need_value "$@"; caddy_ip="$2"; shift 2 ;;
        --caddy-port) need_value "$@"; caddy_port="$2"; shift 2 ;;
        --backend-port) need_value "$@"; backend_port="$2"; shift 2 ;;
        --no-restart) restart=0; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) fail "Unknown option: $1" ;;
        *) [[ -z "$target" ]] || fail 'Specify exactly one SSH target.'; target="$1"; shift ;;
    esac
done
[[ "$target" =~ ^([A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { usage >&2; fail 'Specify user@host or an SSH host alias.'; }
if [[ -n "$port" ]]; then
    [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || fail 'Invalid SSH port.'
fi
[[ -z "$arch" || "$arch" == amd64 || "$arch" == arm64 ]] || fail 'Unsupported architecture.'
valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }
if [[ -n "$health_url" ]]; then
    [[ "$health_url" =~ ^http://(127\.0\.0\.1|localhost):([1-9][0-9]{0,4})/healthz$ ]] || fail 'Health URL must be a loopback HTTP /healthz URL.'
    health_port="${BASH_REMATCH[2]}"
    [[ -z "$backend_port" || "$backend_port" == "$health_port" ]] || fail '--backend-port and --health-url disagree.'
    if [[ -n "$caddy_ip" ]]; then backend_port="$health_port"; fi
    valid_port "$health_port" || fail 'Invalid health URL port.'
fi
if [[ -n "$caddy_ip" ]]; then
    caddy_port="${caddy_port:-443}"
    backend_port="${backend_port:-8767}"
    valid_port "$caddy_port" && valid_port "$backend_port" || fail 'Invalid HTTPS/backend port.'
    [[ "$caddy_port" == 443 && "$backend_port" != 443 && "$backend_port" != 80 ]] || fail 'Shared IP routing requires HTTPS port 443 and a separate backend port.'
    health_url="http://127.0.0.1:$backend_port/healthz"
    source "$ROOT/scripts/configure-caddy.sh"
    valid_ipv4 "$caddy_ip" || fail 'Use a public IPv4 address for --caddy-ip.'
    command -v curl >/dev/null || fail 'curl is required for external HTTPS verification.'
else
    [[ -z "$caddy_port" && -z "$backend_port" ]] || fail '--caddy-port and --backend-port require --caddy-ip; use --health-url for manual deployments.'
    # Empty URL requests remote detection after restart.
fi
public_origin=""
if [[ -n "$caddy_ip" ]]; then
    public_origin="https://$caddy_ip/soil"
fi
for cmd in go ssh scp tar mktemp; do command -v "$cmd" >/dev/null || fail "Missing $cmd"; done
ssh_opts=(); scp_opts=()
if [[ -n "$port" ]]; then ssh_opts+=(-p "$port"); scp_opts+=(-P "$port"); fi
if [[ -n "$identity" ]]; then
    [[ -f "$identity" ]] || fail "SSH key not found: $identity"
    [[ "$identity" != *.pub ]] || fail "Pass the private key to -i, not the .pub file; install the public key on the server."
    ssh_opts+=(-i "$identity" -o IdentitiesOnly=yes); scp_opts+=(-i "$identity" -o IdentitiesOnly=yes)
fi
# Apply authentication options to all SSH and SCP calls, including cleanup.
if [[ "$public_key" == 1 ]]; then
    auth_opts=(-o PubkeyAuthentication=yes -o PreferredAuthentications=publickey -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no)
    ssh_opts+=("${auth_opts[@]}"); scp_opts+=("${auth_opts[@]}")
fi
if [[ "$batch" == 1 ]]; then
    ssh_opts+=(-o BatchMode=yes); scp_opts+=(-o BatchMode=yes)
fi
# The same options and target are used for both SSH and SCP.
remote_info="$(ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "$target" 'uname -s; uname -m')"
[[ "$(printf '%s\n' "$remote_info" | head -n 1)" == Linux ]] || fail 'Target must be Linux.'
case "$(printf '%s\n' "$remote_info" | tail -n 1)" in
    x86_64|amd64) detected=amd64 ;;
    aarch64|arm64) detected=arm64 ;;
    *) fail 'Unsupported target CPU architecture.' ;;
esac
[[ -z "$arch" || "$arch" == "$detected" ]] || fail 'Requested architecture does not match the server.'
arch="$detected"
printf 'Building Linux/%s for %s...\n' "$arch" "$target"
GOOS=linux GOARCH="$arch" bash "$ROOT/scripts/build.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/smart-home-deploy.XXXXXXXX")"
remote_dir=""
cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$remote_dir" ]]; then
        ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "$target" "rm -rf -- '$remote_dir'" >/dev/null || printf 'Warning: remove remote staging directory %s manually.\n' "$remote_dir" >&2
    fi
    rm -rf -- "$work"
    exit "$status"
}
trap cleanup EXIT
# Use POSIX ustar on macOS/Linux: it omits Apple provenance xattrs and
# libarchive PAX extensions that trigger GNU tar warnings on the Linux host.
# Every packaged path fits within ustar limits.
COPYFILE_DISABLE=1 tar --format=ustar -czf "$work/smart-home.tar.gz" -C "$ROOT" \
    bin/smart-home scripts/install.sh scripts/deploy.sh scripts/configure-caddy.sh scripts/merge-caddy.py deploy/smart-home.service configs/server.env.example
remote_dir="$(ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "$target" 'umask 077; mktemp -d /tmp/smart-home-deploy.XXXXXXXX')"
if [[ ! "$remote_dir" =~ ^/tmp/smart-home-deploy\.[A-Za-z0-9]{8}$ ]]; then
    remote_dir=""
    fail 'Unexpected remote temporary directory.'
fi
printf 'Uploading package with SCP...\n'
scp ${scp_opts[@]+"${scp_opts[@]}"} "$work/smart-home.tar.gz" "$target:$remote_dir/smart-home.tar.gz"
# Allocate a TTY only when interactive sudo can ask for a password.
tty_opts=(); sudo_cmd='sudo -n'
if [[ "$batch" == 0 && -t 0 && -t 1 ]]; then tty_opts=(-t); sudo_cmd=sudo; fi
printf 'Installing on %s...\n' "$target"
ssh ${ssh_opts[@]+"${ssh_opts[@]}"} ${tty_opts[@]+"${tty_opts[@]}"} "$target" \
    "cd '$remote_dir' && tar -xzf smart-home.tar.gz && if [ \"\$(id -u)\" = 0 ]; then bash scripts/deploy.sh --remote-install '$restart' '$health_url' '$caddy_ip' '$caddy_port'; else $sudo_cmd bash scripts/deploy.sh --remote-install '$restart' '$health_url' '$caddy_ip' '$caddy_port'; fi" | tee "$work/install.log"
if [[ -n "$caddy_ip" ]] && grep -q '^SMART_HOME_CHECK_PUBLIC_HTTPS' "$work/install.log"; then
    printf 'Verifying public HTTPS from this machine...\n'
    for ((tls_attempt=1; tls_attempt<=15; tls_attempt++)); do
        if curl --noproxy '*' -fsS --max-time 4 "$public_origin/healthz" >/dev/null 2>&1; then
            printf 'Verified HTTPS: %s/healthz\n' "$public_origin"
            printf 'Deployment completed.\n'
            exit 0
        fi
        sleep 2
    done
    fail 'Backend installed and healthy, but public HTTPS is not verified. Check Caddy ACME logs (journalctl -u caddy), TCP 80/443, the configured public HTTPS port and IP routing.'
fi
printf 'Deployment completed.\n'
