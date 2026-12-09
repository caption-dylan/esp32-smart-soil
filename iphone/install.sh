#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
configuration=Debug
team="${SMART_HOME_DEVELOPMENT_TEAM:-${DEVELOPMENT_TEAM:-}}"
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
  -t, --team ID        Apple Developer Team ID (or SMART_HOME_DEVELOPMENT_TEAM)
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
for cmd in xcodebuild xcrun xcodegen python3; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd. Install Xcode and run: brew install xcodegen"
done
xcodebuild -version >/dev/null || fail 'Select full Xcode using xcode-select; complete first-launch setup.'
xcrun --find devicectl >/dev/null || fail 'Xcode 15 or newer with devicectl is required.'
[[ -z "$team" || "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'Team ID must contain 10 uppercase letters/digits.'
[[ "$bundle_id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail 'Invalid bundle identifier.'

printf 'Generating SmartHome.xcodeproj...\n'
xcodegen generate --spec project.yml
work="$(mktemp -d "${TMPDIR:-/tmp}/smart-home-install.XXXXXX")"
trap 'rm -rf "$work"' EXIT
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

# Auto-select only an unambiguous installed development signing team.
# The certificate's OU is the Team ID; the common-name suffix is not necessarily the Team ID.
if [[ -z "$team" ]]; then
    team="$(python3 - <<'PY'
import re, subprocess
try:
    identities = subprocess.check_output(['security','find-identity','-v','-p','codesigning'], text=True, stderr=subprocess.DEVNULL)
    hashes = {h.upper() for h in re.findall(r'\b([A-Fa-f0-9]{40})\s+"(?:Apple Development|iPhone Developer):', identities)}
    certificates = subprocess.check_output(['security','find-certificate','-a','-p'], stderr=subprocess.DEVNULL)
    teams = set()
    for pem in re.findall(rb'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', certificates, re.S):
        result = subprocess.run(['openssl','x509','-noout','-fingerprint','-sha1','-subject','-nameopt','RFC2253'], input=pem, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if result.returncode: continue
        info = result.stdout.decode(errors='replace')
        fingerprint = re.search(r'Fingerprint=([A-Fa-f0-9:]+)', info, re.I)
        ou = re.search(r'(?:^|[,=])OU=([A-Z0-9]{10})(?:,|$)', info, re.M)
        if fingerprint and ou and fingerprint.group(1).replace(':','').upper() in hashes:
            teams.add(ou.group(1))
    if len(teams) == 1: print(next(iter(teams)))
except (OSError, subprocess.CalledProcessError):
    pass
PY
)"
fi
if [[ -z "$team" ]]; then
    if [[ -t 0 ]]; then
        printf 'Apple Developer Team ID (Xcode > Settings > Accounts): ' >&2
        read -r team
    else
        fail 'No unique signing team found. Pass --team TEAMID or set SMART_HOME_DEVELOPMENT_TEAM.'
    fi
fi
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'Invalid Team ID. Add your Apple ID in Xcode Settings > Accounts and use its 10-character Team ID.'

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
    fail "Build/signing failed. See $log. For Personal Team use -P; verify team, unique bundle ID, device trust and Developer Mode."
fi
app="$build_dir/Build/Products/$configuration-iphoneos/SmartHome.app"
[[ -d "$app" ]] || fail "Signed app not found: $app"
actual_bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
[[ "$actual_bundle" == "$bundle_id" ]] || fail "Unexpected bundle ID: $actual_bundle"
codesign --verify --strict "$app" || fail 'App signature verification failed.'
printf 'Signed app: %s\n' "$app"
if [[ "$build_only" == 1 ]]; then exit 0; fi
xcrun devicectl device install app --device "$udid" "$app" || fail 'Installation failed. Unlock device, trust Mac, enable Developer Mode and check signing/profile.'
printf 'Installed %s on %s.\n' "$actual_bundle" "$name"
if [[ "$launch" == 1 ]]; then
    xcrun devicectl device process launch --device "$udid" "$actual_bundle" || fail 'App installed, but launch failed. Unlock device and trust developer in Settings if requested; launch manually.'
    printf 'App launched.\n'
fi
