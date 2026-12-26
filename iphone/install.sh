#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
configuration=Debug
team="${SMART_HOME_DEVELOPMENT_TEAM:-}"
bundle_id="${SMART_HOME_BUNDLE_ID:-com.captiondylan.smartsoil}"
device="${SMART_HOME_DEVICE_ID:-}"
hotspot=0
launch=1
build_only=0
list_only=0

usage() {
    cat <<'HELP'
Usage: bash iphone/install.sh [options]
  -P, --personal       Personal Team mode (default; no hotspot entitlement)
  --hotspot            Enable Hotspot Configuration (supported team/profile only)
  -t, --team ID        Xcode signing team ID (or SMART_HOME_DEVELOPMENT_TEAM)
                       Defaults to the existing Xcode selection, then the last signed team
  -d, --device ID      Exact device name or hardware UDID (or SMART_HOME_DEVICE_ID)
  -b, --bundle-id ID   Override app bundle ID (or SMART_HOME_BUNDLE_ID)
  -r, --release        Release configuration (default Debug)
  --debug              Debug configuration
  --list               List eligible physical iOS/iPadOS devices and exit
  --build-only         Build and sign without installing
  --no-launch          Install without launching
  -h, --help           Show this help
HELP
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || fail "Missing value for $1"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        -P|--personal) hotspot=0; shift ;;
        --hotspot) hotspot=1; shift ;;
        -t|--team) need_value "$@"; team="$2"; shift 2 ;;
        -d|--device) need_value "$@"; device="$2"; shift 2 ;;
        -b|--bundle-id) need_value "$@"; bundle_id="$2"; shift 2 ;;
        -r|--release) configuration=Release; shift ;;
        --debug) configuration=Debug; shift ;;
        --list) list_only=1; shift ;;
        --build-only) build_only=1; shift ;;
        --no-launch) launch=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown option: $1 (see --help)" ;;
    esac
done
[[ "$(uname -s)" == Darwin ]] || fail 'macOS with full Xcode is required.'
for cmd in xcodebuild xcrun xcodegen python3 codesign security openssl; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd. Install Xcode and run: brew install xcodegen"
done
xcodebuild -version >/dev/null || fail 'Select full Xcode using xcode-select; complete first-launch setup.'
xcrun --find devicectl >/dev/null || fail 'Xcode 15 or newer with devicectl is required.'
[[ -z "$team" || "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'Team ID must contain 10 uppercase letters/digits.'
[[ "$bundle_id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail 'Invalid bundle identifier.'

work="$(mktemp -d "${TMPDIR:-/tmp}/smart-home-install.XXXXXX")"
trap 'rm -rf "$work"' EXIT
team_file="$ROOT/.build/device/team-id"

# Read the existing app target BEFORE XcodeGen overwrites project.pbxproj.
# Never guess from Keychain certificates or another target's signing identity.
read_project_team() {
    [[ -f SmartHome.xcodeproj/project.pbxproj ]] || return 0
    if ! xcodebuild -project SmartHome.xcodeproj -target SmartHome \
        -configuration "$configuration" -sdk iphoneos -showBuildSettings -json \
        > "$work/build-settings.json" 2>"$work/build-settings.log"; then
        cat "$work/build-settings.log" >&2
        return 1
    fi
    python3 - "$work/build-settings.json" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
teams = {entry.get("buildSettings", {}).get("DEVELOPMENT_TEAM", "").strip()
         for entry in data if entry.get("target") == "SmartHome"}
teams = {team for team in teams if re.fullmatch(r"[A-Z0-9]{10}", team)}
if len(teams) > 1:
    sys.exit("Multiple signing teams found for SmartHome.")
print(next(iter(teams), ""))
PY
}

# --list is read-only for an existing project.
if [[ "$list_only" == 1 ]]; then
    if [[ ! -f SmartHome.xcodeproj/project.pbxproj ]]; then
        xcodegen generate --spec project.yml
    fi
else
    if [[ -z "$team" ]]; then
        team="$(read_project_team)" || fail 'Cannot read the existing Xcode signing settings. Project preserved. Open Xcode or pass --team explicitly.'
        if [[ -n "$team" ]]; then
            printf 'Using Team selected in Xcode: %s\n' "$team"
        fi
    fi
    if [[ -z "$team" && -f "$team_file" ]]; then
        cached_team="$(cat "$team_file")"
        if [[ "$cached_team" =~ ^[A-Z0-9]{10}$ ]]; then
            team="$cached_team"
            printf 'Using previously verified signing team: %s\n' "$team"
        fi
    fi
    if [[ -z "$team" ]]; then
        if [[ ! -f SmartHome.xcodeproj/project.pbxproj ]]; then
            xcodegen generate --spec project.yml
        fi
        if [[ -t 0 ]]; then
            printf '%s\n' 'Open iphone/SmartHome.xcodeproj in Xcode, sign in and select your Personal Team under Signing & Capabilities.' >&2
            printf 'Press Enter to read the selected Team, or enter a 10-character Team ID: ' >&2
            read -r team || fail 'No signing team entered.'
            if [[ -z "$team" ]]; then
                team="$(read_project_team)" || fail 'Cannot read the existing Xcode signing settings. Project preserved.'
            fi
        else
            fail 'No signing team selected. Select a Team in Xcode, pass --team, or set SMART_HOME_DEVELOPMENT_TEAM.'
        fi
    fi
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'No valid Team ID. Select your signed-in team in Xcode or pass --team.'
    # Merge the local team into the generated app target so the Xcode UI also
    # retains it, rather than merely passing a command-line build override.
    printf 'Generating SmartHome.xcodeproj with signing team %s...\n' "$team"
    SMART_HOME_GENERATED_TEAM="$team" xcodegen generate --spec project.signing.yml
fi
# Use Xcode's eligible destinations rather than CoreDevice UUIDs.
xcodebuild -project SmartHome.xcodeproj -scheme SmartHome -showdestinations > "$work/destinations" || fail 'Cannot list destinations. Open Xcode and check Devices and Simulators.'
python3 - "$work/destinations" "$device" "$list_only" > "$work/selection" <<'PY'
import re, sys
path, requested, listing = sys.argv[1:]
devices = {}
for line in open(path, encoding='utf-8'):
    if 'Ineligible destinations' in line:
        break
    if not re.search(r'\bplatform\s*:\s*iOS\s*[,}]', line):
        continue
    identifier = re.search(r'\bid\s*:\s*([0-9A-Fa-f-]+)\s*[,}]', line)
    name = re.search(r'\bname\s*:\s*(.*?)\s*}', line)
    if identifier and name:
        devices.setdefault(identifier.group(1), name.group(1))
if listing == '1':
    for identifier, name in devices.items():
        print(f'{name}\t{identifier}')
    if not devices:
        print('No eligible physical iPhone/iPad. Connect, unlock and trust the Mac.', file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
matched = [(i,n) for i,n in devices.items() if not requested or i.lower() == requested.lower() or n == requested]
if len(matched) != 1:
    print('Select exactly one eligible physical device with --device UDID or exact name.', file=sys.stderr)
    for i,n in devices.items():
        print(f'  {n}  {i}', file=sys.stderr)
    if not devices:
        print('Connect/unlock the device, trust this Mac, enable Developer Mode, and check Xcode device support.', file=sys.stderr)
    sys.exit(1)
print(matched[0][0])
print(matched[0][1])
PY
if [[ "$list_only" == 1 ]]; then cat "$work/selection"; exit 0; fi
udid="$(sed -n '1p' "$work/selection")"
name="$(sed -n '2p' "$work/selection")"

entitlements=""
if [[ "$hotspot" == 1 ]]; then entitlements=Hotspot.entitlements; fi
build_dir="$ROOT/.build/device"
log="$build_dir/install-$configuration.log"
mkdir -p "$build_dir"
printf 'Device: %s (%s)\nConfiguration: %s\nTeam: %s\nBundle ID: %s\nHotspot entitlement: %s\n' "$name" "$udid" "$configuration" "$team" "$bundle_id" "${entitlements:-disabled}"
if ! xcodebuild -project SmartHome.xcodeproj -scheme SmartHome -configuration "$configuration" \
    -destination "platform=iOS,id=$udid" -derivedDataPath "$build_dir" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    "DEVELOPMENT_TEAM=$team" "PRODUCT_BUNDLE_IDENTIFIER=$bundle_id" \
    CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY='Apple Development' \
    "SMART_HOME_HOTSPOT_ENTITLEMENTS=$entitlements" build 2>&1 | tee "$log"; then
    if grep -Fq 'No Account for Team' "$log"; then
        if [[ -f "$team_file" && "$(cat "$team_file")" == "$team" ]]; then rm -f "$team_file"; fi
        printf '%s\n' "Xcode has no valid account for team $team." \
            'Sign in again in Xcode > Settings > Accounts and select the correct Personal Team.' \
            'Retry: bash iphone/install.sh -P --team YOUR_TEAM_ID' >&2
        fail "Account/signing failed. See $log. No app was installed."
    fi
    if grep -Eq 'No profiles for|Failed to register bundle identifier|Provisioning profile' "$log"; then
        printf '%s\n' 'Check that the team is signed in, automatic signing is enabled, and the bundle ID belongs to this team.' \
            'If the identifier is unavailable, choose a unique bundle ID with --bundle-id and keep it stable.' >&2
    fi
    fail "Build/signing failed. See $log. Verify account, team, bundle ID, device trust and Developer Mode."
fi
app="$build_dir/Build/Products/$configuration-iphoneos/SmartHome.app"
[[ -d "$app" ]] || fail "Signed app not found: $app"
actual_bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
[[ "$actual_bundle" == "$bundle_id" ]] || fail "Unexpected bundle ID: $actual_bundle"
profile="$app/embedded.mobileprovision"
python3 "$ROOT/scripts/verify-signing-profile.py" \\
    --profile "$profile" --app "$app" --team "$team" --bundle-id "$bundle_id" \\
    --method development --device "$udid" || \\
    fail 'Provisioning profile validation failed; app was not installed. Check Xcode automatic signing, profile expiry and registered device UDID.'
codesign --verify --deep --strict --verbose=2 "$app" || fail 'App signature verification failed.'
# Remember only after Xcode actually signs successfully. Never persist a guessed team.
if team_tmp="$(mktemp "$build_dir/team-id.XXXXXX")"; then
    if printf '%s\n' "$team" > "$team_tmp" && mv -f "$team_tmp" "$team_file"; then
        printf 'Signing team saved locally for future builds.\n'
    else
        rm -f "$team_tmp"
        printf 'Warning: could not remember signing team.\n' >&2
    fi
else
    printf 'Warning: could not remember signing team.\n' >&2
fi
printf 'Signed app: %s\n' "$app"
if [[ "$build_only" == 1 ]]; then exit 0; fi
xcrun devicectl device install app --device "$udid" "$app" || fail 'Installation failed. Unlock device, trust Mac, enable Developer Mode and check signing/profile.'
printf 'Installed %s on %s.\n' "$actual_bundle" "$name"
if [[ "$launch" == 1 ]]; then
    xcrun devicectl device process launch --device "$udid" "$actual_bundle" || fail 'App installed, but launch failed. Unlock device and trust developer in Settings if requested; launch manually.'
    printf 'App launched.\n'
fi
