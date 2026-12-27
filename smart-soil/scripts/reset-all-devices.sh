#!/usr/bin/env bash
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REMOTE_SCRIPT="$ROOT/server/scripts/reset-all-remote.sh"
ENROLL_DIR="$ROOT/server"
FIRMWARE_ROOT="$ROOT/smart-soil"
DEVICE_ID="soil-01"
CLOUD_PORT=443
CLOUD_PATH=""
SSH_PORT=22
LOCAL_KEY_ALGORITHM="rsa"
SERVER=""
CLOUD_HOST=""
CLOUD_CA=""

fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
usage(){
  cat <<'HELP'
Usage:
  bash smart-soil/scripts/reset-all-devices.sh \
    --server root@SERVER_IP \
    --cloud-host CLOUD_HOST \
    --cloud-ca /path/to/trusted-ca-bundle.pem \
    [--hardware-id soil-01] [--port 443] [--cloud-path /soil] \
    [--ssh-port 22] [--local-key-algorithm rsa|p256]

This is destructive. It:
  1. Generates a new device identity and enrollment.
  2. Backs up and clears ALL server installations, sessions, homes,
     rooms, devices, credentials, provisioning and automation data.
  3. Replaces the server enrollment file with the new device identity.
  4. Replaces local device_secrets.h and device-qr.json, preserving backups.

It does NOT erase or flash the ESP8266 automatically. Follow the printed
hardware steps after the server and local identity reset succeeds.
HELP
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --server) SERVER="${2:?missing value}"; shift 2 ;;
    --cloud-host) CLOUD_HOST="${2:?missing value}"; shift 2 ;;
    --cloud-ca) CLOUD_CA="${2:?missing value}"; shift 2 ;;
    --hardware-id) DEVICE_ID="${2:?missing value}"; shift 2 ;;
    --port) CLOUD_PORT="${2:?missing value}"; shift 2 ;;
    --cloud-path) CLOUD_PATH="${2:?missing value}"; shift 2 ;;
    --ssh-port) SSH_PORT="${2:?missing value}"; shift 2 ;;
    --local-key-algorithm) LOCAL_KEY_ALGORITHM="${2:?missing value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "Unknown argument: $1" ;;
  esac
done
[[ -n "$SERVER" && -n "$CLOUD_HOST" && -n "$CLOUD_CA" ]] || { usage >&2; fail "--server, --cloud-host and --cloud-ca are required."; }
[[ -f "$REMOTE_SCRIPT" ]] || fail "Missing $REMOTE_SCRIPT; update the repository first."
[[ -f "$CLOUD_CA" ]] || fail "Cloud CA bundle not found: $CLOUD_CA"
[[ "$DEVICE_ID" =~ ^[A-Za-z0-9_-]{1,40}$ ]] || fail "Invalid hardware ID."
[[ "$CLOUD_PORT" =~ ^[0-9]+$ ]] && (( CLOUD_PORT >= 1 && CLOUD_PORT <= 65535 )) || fail "Invalid cloud port."
[[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || fail "Invalid SSH port."
[[ "$CLOUD_PATH" == "" || "$CLOUD_PATH" == "/soil" ]] || fail "--cloud-path must be empty or /soil."
[[ "$LOCAL_KEY_ALGORITHM" == "rsa" || "$LOCAL_KEY_ALGORITHM" == "p256" ]] || fail "Invalid local key algorithm."
command -v go >/dev/null 2>&1 || fail "Go is required."
command -v python3 >/dev/null 2>&1 || fail "Python 3 is required."
command -v ssh >/dev/null 2>&1 || fail "ssh is required."
command -v scp >/dev/null 2>&1 || fail "scp is required."

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
WORK="$HOME/.smart-home-reset/$STAMP"
mkdir -p "$WORK"
chmod 0700 "$HOME/.smart-home-reset" "$WORK"
mkdir -p "$WORK/generated"
printf 'Generating a fresh device identity for hardware ID %s...\n' "$DEVICE_ID"
(
  cd "$ENROLL_DIR"
  go run ./cmd/enroll -id "$DEVICE_ID" -out "$WORK/generated/enrollment.json" -device "$WORK/generated/device-private.json"
)
python3 "$FIRMWARE_ROOT/scripts/create-device-header.py" \
  --device "$WORK/generated/device-private.json" \
  --host "$CLOUD_HOST" --port "$CLOUD_PORT" --cloud-path "$CLOUD_PATH" \
  --cloud-ca "$CLOUD_CA" --local-key-algorithm "$LOCAL_KEY_ALGORITHM" \
  --out "$WORK/generated/device_secrets.h" \
  --qr "$WORK/generated/device-qr.json"
chmod 0600 "$WORK/generated/"*

SSH_ARGS=(-p "$SSH_PORT")
SCP_ARGS=(-P "$SSH_PORT")
REMOTE_TMP="/tmp/smart-home-reset-$STAMP-$"
cleanup_remote() {
  ssh "${SSH_ARGS[@]}" "$SERVER" "rm -rf '$REMOTE_TMP'" >/dev/null 2>&1 || true
}
printf '\nUploading reset helper and new enrollment to %s...\n' "$SERVER"
ssh "${SSH_ARGS[@]}" "$SERVER" "umask 077; mkdir -p '$REMOTE_TMP'"
trap cleanup_remote EXIT
scp "${SCP_ARGS[@]}" "$REMOTE_SCRIPT" "$SERVER:$REMOTE_TMP/reset-all-remote.sh"
scp "${SCP_ARGS[@]}" "$WORK/generated/enrollment.json" "$SERVER:$REMOTE_TMP/enrollment.json"

printf '\nWARNING: this permanently removes all server-side installations, homes, devices, credentials, history, commands, provisioning sessions and automation data. A private backup will be retained on the server.\n'
read -r -p 'Type RESET-ALL-SMART-HOME-DATA to continue: ' CONFIRM
[[ "$CONFIRM" == "RESET-ALL-SMART-HOME-DATA" ]] || fail "Cancelled. No server data was changed."

ssh -t "${SSH_ARGS[@]}" "$SERVER" "sudo bash '$REMOTE_TMP/reset-all-remote.sh' --enrollment-file '$REMOTE_TMP/enrollment.json' --confirm RESET-ALL-SMART-HOME-DATA"
cleanup_remote
trap - EXIT

BACKUP="$WORK/previous-local-identity"
mkdir -p "$BACKUP"
[[ ! -f "$FIRMWARE_ROOT/include/device_secrets.h" ]] || cp -p "$FIRMWARE_ROOT/include/device_secrets.h" "$BACKUP/device_secrets.h"
[[ ! -f "$FIRMWARE_ROOT/device-qr.json" ]] || cp -p "$FIRMWARE_ROOT/device-qr.json" "$BACKUP/device-qr.json"
[[ ! -f "$FIRMWARE_ROOT/device-qr.png" ]] || cp -p "$FIRMWARE_ROOT/device-qr.png" "$BACKUP/device-qr.png"
install -m 0600 "$WORK/generated/device_secrets.h" "$FIRMWARE_ROOT/include/device_secrets.h"
install -m 0600 "$WORK/generated/device-qr.json" "$FIRMWARE_ROOT/device-qr.json"
if command -v qrencode >/dev/null 2>&1; then
  qrencode -o "$FIRMWARE_ROOT/device-qr.png" -s 8 -m 2 < "$FIRMWARE_ROOT/device-qr.json"
  chmod 0600 "$FIRMWARE_ROOT/device-qr.png"
  echo "New QR image: $FIRMWARE_ROOT/device-qr.png"
else
  echo "QR image not generated: install it with 'brew install qrencode', then run:"
  echo "  qrencode -o smart-soil/device-qr.png -s 8 -m 2 < smart-soil/device-qr.json"
fi

printf '\nFULL RESET COMPLETED\n'
printf 'New private identity and enrollment: %s/generated/\n' "$WORK"
printf 'Previous local firmware header/QR backup: %s\n' "$BACKUP"
printf 'New QR payload: %s/device-qr.json\n' "$FIRMWARE_ROOT"
printf '\nNEXT STEPS (device flash is deliberately not automatic):\n'
printf '1. Disconnect pump power. Back up the current ESP8266 flash if desired:\n'
printf '   bash smart-soil/scripts/sdk-build.sh release backup /dev/cu.usbserial-110\n'
printf '2. Erase old NVS/device binding (interactive confirmation required):\n'
printf '   bash smart-soil/scripts/sdk-build.sh release erase /dev/cu.usbserial-110\n'
printf '3. Build and flash the firmware with the newly generated identity:\n'
printf '   bash smart-soil/scripts/sdk-build.sh release flash /dev/cu.usbserial-110\n'
printf '4. Render a new QR image from smart-soil/device-qr.json using the existing QR workflow.\n'
printf '5. Open SmartHome on iPhone, authenticate again if prompted, create/select a new home, scan the new QR and complete provisioning.\n'
printf '\nKeep %s private. It contains the new private seed, ownership proof and previous identity backups.\n' "$WORK"
