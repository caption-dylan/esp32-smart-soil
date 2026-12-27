#!/usr/bin/env bash
set -euo pipefail
SERVICE="smart-home"
ENV_FILE="/etc/smart-home/server.env"
BACKUP_ROOT="/var/backups/smart-home-reset"
CONFIRM_REQUIRED="RESET-ALL-SMART-HOME-DATA"

fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
value_from_env(){
  local key="$1" fallback="$2" value
  value="$(sed -n "s/^[[:space:]]*${key}=[[:space:]]*//p" "$ENV_FILE" | tail -n 1)"
  value="${value%\"}"; value="${value#\"}"
  value="${value%\'}"; value="${value#\'}"
  printf '%s' "${value:-$fallback}"
}
[[ "$(id -u)" == 0 ]] || fail "Run through sudo/root."
[[ $# -eq 4 && "$1" == "--enrollment-file" && "$3" == "--confirm" ]] || {
  echo "Usage: $0 --enrollment-file NEW_ENROLLMENT.json --confirm RESET-ALL-SMART-HOME-DATA" >&2
  exit 2
}
NEW_ENROLLMENT="$2"
[[ "$4" == "$CONFIRM_REQUIRED" ]] || fail "Confirmation phrase does not match."
[[ -s "$NEW_ENROLLMENT" ]] || fail "New enrollment file is missing or empty."
command -v sqlite3 >/dev/null 2>&1 || fail "sqlite3 CLI is required."
command -v curl >/dev/null 2>&1 || fail "curl is required."
[[ -f "$ENV_FILE" ]] || fail "Missing $ENV_FILE."

DB_PATH="$(value_from_env SMART_HOME_DB /var/lib/smart-home/smart-home.sqlite3)"
ENROLLMENT_PATH="$(value_from_env SMART_HOME_ENROLLMENT /etc/smart-home/enrollment.json)"
ADDR="$(value_from_env SMART_HOME_ADDR 127.0.0.1:8766)"
[[ "$DB_PATH" == /* ]] || DB_PATH="/var/lib/smart-home/$DB_PATH"
[[ "$ENROLLMENT_PATH" == /* ]] || fail "SMART_HOME_ENROLLMENT must be an absolute path."
[[ -f "$DB_PATH" ]] || fail "Database not found: $DB_PATH"
[[ -f "$ENROLLMENT_PATH" ]] || fail "Current enrollment file not found: $ENROLLMENT_PATH"
python3 - "$NEW_ENROLLMENT" <<'PY'
import json,sys
v=json.load(open(sys.argv[1],encoding="utf-8"))
if not isinstance(v,list) or not v:
    raise SystemExit("New enrollment must be a non-empty JSON array.")
for x in v:
    if not all(isinstance(x.get(k),str) and x[k] for k in ("hardwareId","publicKey","ownershipHash")):
        raise SystemExit("Invalid enrollment entry.")
PY

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP="$BACKUP_ROOT/$STAMP"
install -d -m 0700 "$BACKUP_ROOT" "$BACKUP"
DB_BACKUP="$BACKUP/smart-home.sqlite3"
ENROLLMENT_BACKUP="$BACKUP/enrollment.json"
NEW_TMP="${ENROLLMENT_PATH}.new.$STAMP"
OLD_TMP="${ENROLLMENT_PATH}.old.$STAMP"
SERVICE_WAS_ACTIVE=0
systemctl is-active --quiet "$SERVICE" && SERVICE_WAS_ACTIVE=1 || true

printf 'Stopping %s...\n' "$SERVICE"
systemctl stop "$SERVICE"
rollback(){
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "Reset failed; restoring previous database and enrollment." >&2
    systemctl stop "$SERVICE" 2>/dev/null || true
    if [[ -s "$DB_BACKUP" ]]; then
      rm -f "$DB_PATH-wal" "$DB_PATH-shm"
      cp -a "$DB_BACKUP" "$DB_PATH"
    fi
    if [[ -s "$ENROLLMENT_BACKUP" ]]; then
      cp -a "$ENROLLMENT_BACKUP" "$ENROLLMENT_PATH"
    fi
    chown smart-home:smart-home "$DB_PATH" 2>/dev/null || true
    chown root:smart-home "$ENROLLMENT_PATH" 2>/dev/null || true
    chmod 0640 "$ENROLLMENT_PATH" 2>/dev/null || true
    if [[ "$SERVICE_WAS_ACTIVE" == 1 ]]; then systemctl start "$SERVICE" || true; fi
  fi
  rm -f "$NEW_TMP" "$OLD_TMP"
  exit "$rc"
}
trap rollback EXIT

printf 'Backing up SQLite database...\n'
sqlite3 "$DB_PATH" ".backup '$DB_BACKUP'"
cp -a "$ENROLLMENT_PATH" "$ENROLLMENT_BACKUP"
chmod 0600 "$DB_BACKUP" "$ENROLLMENT_BACKUP"

install -m 0640 -o root -g smart-home "$NEW_ENROLLMENT" "$NEW_TMP"
mv "$ENROLLMENT_PATH" "$OLD_TMP"
mv "$NEW_TMP" "$ENROLLMENT_PATH"
chown root:smart-home "$ENROLLMENT_PATH"
chmod 0640 "$ENROLLMENT_PATH"

printf 'Deleting all server installations, sessions, homes, devices and dependent data...\n'
sqlite3 "$DB_PATH" <<'SQL'
.bail on
PRAGMA foreign_keys=ON;
BEGIN IMMEDIATE;
DELETE FROM automation_execution_logs;
DELETE FROM automation_rules;
DELETE FROM device_history;
DELETE FROM device_commands;
DELETE FROM device_states;
DELETE FROM device_configs;
DELETE FROM device_credentials;
DELETE FROM devices;
DELETE FROM provisioning_sessions;
DELETE FROM rooms;
DELETE FROM home_members;
DELETE FROM homes;
DELETE FROM auth_sessions;
DELETE FROM installations;
COMMIT;
PRAGMA wal_checkpoint(TRUNCATE);
SQL
[[ "$(sqlite3 "$DB_PATH" 'PRAGMA integrity_check;')" == "ok" ]] || fail "SQLite integrity check failed."
chown smart-home:smart-home "$DB_PATH"
chmod 0640 "$DB_PATH"

printf 'Starting %s with the new enrollment...\n' "$SERVICE"
systemctl start "$SERVICE"
for _ in $(seq 1 30); do
  if systemctl is-active --quiet "$SERVICE"; then
    host="${ADDR%:*}"; port="${ADDR##*:}"
    [[ "$host" == "0.0.0.0" || "$host" == "::" ]] && host="127.0.0.1"
    if curl -fsS --max-time 2 "http://$host:$port/healthz" >/dev/null; then break; fi
  fi
  sleep 1
done
systemctl is-active --quiet "$SERVICE" || fail "Service did not become active."
host="${ADDR%:*}"; port="${ADDR##*:}"
[[ "$host" == "0.0.0.0" || "$host" == "::" ]] && host="127.0.0.1"
curl -fsS --max-time 3 "http://$host:$port/healthz" >/dev/null || fail "Health check failed."

trap - EXIT
rm -f "$OLD_TMP"
printf '\nRESET SUCCESSFUL\n'
printf 'Backup directory: %s\n' "$BACKUP"
printf 'Database: all domain tables cleared; SQLite integrity OK.\n'
printf 'Enrollment: replaced with newly generated device public identity.\n'
printf 'Service: active; /healthz passed.\n'
printf 'IMPORTANT: backups contain prior installation/device data and enrollment. Keep them private.\n'
