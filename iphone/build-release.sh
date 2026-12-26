#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
TEAM="${SMART_HOME_DEVELOPMENT_TEAM:-}"
BUNDLE_ID="${SMART_HOME_BUNDLE_ID:-com.captiondylan.smartsoil}"
METHOD=development
HOTSPOT=0
INSTALL=0
DEVICE="${SMART_HOME_DEVICE_ID:-}"
LAUNCH=1
CONFIGURATION=Release

usage() {
    cat <<'HELP'
Usage: bash iphone/build-release.sh [options]
  -t, --team ID        Apple Development Team ID
  -b, --bundle-id ID   App bundle identifier
  --method METHOD      development (default), ad-hoc, or app-store-connect
  --hotspot            Include Hotspot Configuration entitlement
  --install            Install the exported signed IPA on a connected device
  -d, --device UDID    Physical device UDID (required with --install)
  --no-launch          Do not launch after installation
  -h, --help           Show this help

Requires macOS, Xcode 15+, XcodeGen and an Apple Developer account configured in Xcode.
The default development export is intended for installation on registered development devices.
HELP
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || fail "Missing value for $1"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        -t|--team) need_value "$@"; TEAM="$2"; shift 2 ;;
        -b|--bundle-id) need_value "$@"; BUNDLE_ID="$2"; shift 2 ;;
        --method) need_value "$@"; METHOD="$2"; shift 2 ;;
        --hotspot) HOTSPOT=1; shift ;;
        --install) INSTALL=1; shift ;;
        -d|--device) need_value "$@"; DEVICE="$2"; shift 2 ;;
        --no-launch) LAUNCH=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown option: $1 (see --help)" ;;
    esac
done

[[ "$(uname -s)" == Darwin ]] || fail 'macOS with full Xcode is required.'
for cmd in xcodebuild xcrun xcodegen python3 codesign ditto security openssl; do
    command -v "$cmd" >/dev/null || fail "Missing command: $cmd"
done
xcodebuild -version >/dev/null || fail 'Select full Xcode using xcode-select.'
[[ "$METHOD" == development || "$METHOD" == ad-hoc || "$METHOD" == app-store-connect ]] || fail "Unsupported export method: $METHOD"
[[ -z "$TEAM" || "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail 'Team ID must contain 10 uppercase letters/digits.'
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail 'Invalid bundle identifier.'
if [[ "$INSTALL" == 1 ]]; then
    [[ -n "$DEVICE" ]] || fail '--install requires --device <hardware UDID>.'
    [[ "$METHOD" == development || "$METHOD" == ad-hoc ]] || fail '--install supports development or ad-hoc profiles, not app-store-connect exports.'
    xcrun --find devicectl >/dev/null 2>&1 || fail 'Xcode devicectl is required for device installation.'
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/smart-home-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
BUILD_DIR="$ROOT/.build/release"
DIST_DIR="$ROOT/dist/iphone"
mkdir -p "$BUILD_DIR" "$DIST_DIR"
PROJECT="$ROOT/SmartHome.xcodeproj"
TEAM_FILE="$ROOT/.build/device/team-id"

read_project_team() {
    [[ -d "$PROJECT" ]] || return 0
    xcodebuild -project "$PROJECT" -target SmartHome -configuration "$CONFIGURATION" \
        -sdk iphoneos -showBuildSettings -json > "$WORK/build-settings.json"
    python3 - "$WORK/build-settings.json" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
teams = {item.get("buildSettings", {}).get("DEVELOPMENT_TEAM", "").strip()
         for item in data if item.get("target") == "SmartHome"}
teams = {value for value in teams if re.fullmatch(r"[A-Z0-9]{10}", value)}
if len(teams) > 1:
    sys.exit("Multiple signing teams found for SmartHome.")
print(next(iter(teams), ""))
PY
}

if [[ -z "$TEAM" ]]; then
    TEAM="$(read_project_team)" || fail 'Cannot read existing Xcode signing settings.'
fi
if [[ -z "$TEAM" && -f "$TEAM_FILE" ]]; then
    CACHED_TEAM="$(cat "$TEAM_FILE")"
    [[ ! "$CACHED_TEAM" =~ ^[A-Z0-9]{10}$ ]] || TEAM="$CACHED_TEAM"
fi
if [[ ! -d "$PROJECT" ]]; then
    xcodegen generate --spec project.yml
fi
if [[ -z "$TEAM" ]]; then
    fail 'No signing team selected. Open SmartHome.xcodeproj in Xcode and select your Team, or pass --team TEAM_ID.'
fi

printf 'Generating Xcode project with signing team %s...\n' "$TEAM"
SMART_HOME_GENERATED_TEAM="$TEAM" xcodegen generate --spec project.signing.yml

ARCHIVE="$WORK/SmartHome.xcarchive"
ENTITLEMENTS=""
[[ "$HOTSPOT" == 0 ]] || ENTITLEMENTS=Hotspot.entitlements
BUILD_ARGS=(
    -project "$PROJECT"
    -scheme SmartHome
    -configuration "$CONFIGURATION"
    -destination 'generic/platform=iOS'
    -archivePath "$ARCHIVE"
    -derivedDataPath "$BUILD_DIR/DerivedData"
    -allowProvisioningUpdates
    -allowProvisioningDeviceRegistration
    "DEVELOPMENT_TEAM=$TEAM"
    "PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID"
    CODE_SIGN_STYLE=Automatic
    CODE_SIGN_IDENTITY='Apple Development'
    "SMART_HOME_HOTSPOT_ENTITLEMENTS=$ENTITLEMENTS"
)
printf '[1/4] Archive and sign iOS app...\n'
xcodebuild "${BUILD_ARGS[@]}" archive 2>&1 | tee "$BUILD_DIR/archive.log"

APP="$ARCHIVE/Products/Applications/SmartHome.app"
[[ -d "$APP" ]] || fail "Archive is missing SmartHome.app."
ACTUAL_BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
[[ "$ACTUAL_BUNDLE" == "$BUNDLE_ID" ]] || fail "Unexpected bundle ID: $ACTUAL_BUNDLE"
codesign --verify --deep --strict "$APP" || fail 'Archive signature verification failed.'

OPTIONS="$WORK/ExportOptions.plist"
/usr/bin/plutil -create xml1 "$OPTIONS"
/usr/bin/plutil -insert method -string "$METHOD" "$OPTIONS"
/usr/bin/plutil -insert signingStyle -string automatic "$OPTIONS"
/usr/bin/plutil -insert teamID -string "$TEAM" "$OPTIONS"
/usr/bin/plutil -insert destination -string export "$OPTIONS"
printf '[2/4] Export signed IPA (%s)...\n' "$METHOD"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/export" \
    -exportOptionsPlist "$OPTIONS" -allowProvisioningUpdates 2>&1 | tee "$BUILD_DIR/export.log"

shopt -s nullglob
IPAS=("$WORK/export/"*.ipa)
[[ ${#IPAS[@]} -eq 1 ]] || fail 'Export did not produce exactly one IPA.'
VERIFY="$WORK/verify"
mkdir -p "$VERIFY"
ditto -x -k "${IPAS[0]}" "$VERIFY"
APPS=("$VERIFY/Payload/"*.app)
[[ ${#APPS[@]} -eq 1 ]] || fail 'Exported IPA does not contain exactly one app.'
codesign --verify --deep --strict "${APPS[0]}" || fail 'Exported IPA signature verification failed.'
EXPORTED_BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APPS[0]}/Info.plist")"
[[ "$EXPORTED_BUNDLE" == "$BUNDLE_ID" ]] || fail "Exported IPA bundle ID mismatch: $EXPORTED_BUNDLE"
PROFILE="${APPS[0]}/embedded.mobileprovision"
PROFILE_ARGS=(--profile "$PROFILE" --app "${APPS[0]}" --team "$TEAM" --bundle-id "$BUNDLE_ID" --method "$METHOD")
if [[ -n "$DEVICE" ]]; then PROFILE_ARGS+=(--device "$DEVICE"); fi
python3 "$ROOT/scripts/verify-signing-profile.py" "${PROFILE_ARGS[@]}" || \\
    fail 'Exported IPA provisioning profile is invalid; IPA was not published or installed.'

OUTPUT="$DIST_DIR/SmartHome-$METHOD.ipa"
cp "${IPAS[0]}" "$OUTPUT"
printf '[3/4] Signed IPA ready: %s\n' "$OUTPUT"

if [[ "$INSTALL" == 1 ]]; then
    printf '[4/4] Install signed app on device %s...\n' "$DEVICE"
    xcrun devicectl device install app --device "$DEVICE" "${APPS[0]}"
    if [[ "$LAUNCH" == 1 ]]; then
        xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID"
    fi
    printf 'Installed %s successfully.\n' "$BUNDLE_ID"
else
    printf '[4/4] Installation skipped. Use --install --device <UDID> to install this signed build.\n'
fi

printf '%s\n' "$TEAM" > "$WORK/team-id"
mkdir -p "$(dirname "$TEAM_FILE")"
cp "$WORK/team-id" "$TEAM_FILE"
printf 'Build complete. Signing team: %s; bundle ID: %s\n' "$TEAM" "$BUNDLE_ID"
