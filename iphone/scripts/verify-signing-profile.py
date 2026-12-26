#!/usr/bin/env python3
"""Validate an embedded iOS provisioning profile before distributing/installing an app."""
import argparse
import datetime as dt
import fnmatch
import hashlib
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path

def fail(message: str) -> None:
    print(f"Signing profile error: {message}", file=sys.stderr)
    raise SystemExit(1)

parser = argparse.ArgumentParser()
parser.add_argument("--profile", required=True)
parser.add_argument("--app", required=True, help="Signed .app bundle to inspect")
parser.add_argument("--team", required=True)
parser.add_argument("--bundle-id", required=True)
parser.add_argument("--method", choices=("development", "ad-hoc", "app-store-connect"), default="development")
parser.add_argument("--device", default="")
args = parser.parse_args()

profile_path = Path(args.profile)
if not profile_path.is_file():
    fail(f"embedded.mobileprovision is missing: {profile_path}")

try:
    decoded = subprocess.run(
        ["security", "cms", "-D", "-i", str(profile_path)],
        check=True, capture_output=True
    ).stdout
    profile = plistlib.loads(decoded)
except (subprocess.CalledProcessError, plistlib.InvalidFileException, OSError) as exc:
    fail(f"cannot decode provisioning profile ({exc})")

now = dt.datetime.now(dt.timezone.utc)
expires = profile.get("ExpirationDate")
if not isinstance(expires, dt.datetime):
    fail("profile has no valid ExpirationDate")
if expires.tzinfo is None:
    expires = expires.replace(tzinfo=dt.timezone.utc)
remaining = expires - now
if remaining.total_seconds() <= 0:
    fail(f"profile '{profile.get('Name', '(unnamed)')}' expired at {expires.astimezone().isoformat()}; Xcode did not renew it. Refresh the profile in Xcode/Developer portal and rebuild.")
if remaining <= dt.timedelta(hours=24):
    print(f"WARNING: provisioning profile expires in {remaining}; renew it within 24 hours.")

teams = profile.get("TeamIdentifier", [])
if args.team not in teams:
    fail(f"TeamIdentifier {teams!r} does not contain expected team {args.team}")

entitlements = profile.get("Entitlements", {})
application_identifier = entitlements.get("application-identifier", "")
expected_identifier = f"{args.team}.{args.bundle_id}"
if not application_identifier or not fnmatch.fnmatchcase(expected_identifier, application_identifier):
    fail(f"application-identifier is {application_identifier!r}; expected {expected_identifier!r}")

get_task_allow = entitlements.get("get-task-allow")
if args.method == "development" and get_task_allow is not True:
    fail("development export requires get-task-allow=true; profile is not an iOS Development profile")
if args.method in ("ad-hoc", "app-store-connect") and get_task_allow is not False:
    fail(f"{args.method} export requires get-task-allow=false")

devices = profile.get("ProvisionedDevices", [])
if args.method in ("development", "ad-hoc") and not devices:
    fail(f"{args.method} profile contains no ProvisionedDevices; it cannot be installed on registered devices")
if args.device and args.method in ("development", "ad-hoc") and args.device not in devices:
    fail(f"device {args.device} is not included in this profile; register its UDID and refresh the profile")

# Inspect the entitlements embedded in the actual code signature, not only the profile.
try:
    signed_result = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", args.app],
        check=True, capture_output=True
    )
    signed_entitlements = plistlib.loads(signed_result.stdout)
except (subprocess.CalledProcessError, plistlib.InvalidFileException, OSError) as exc:
    fail(f"cannot read signed app entitlements ({exc})")

if signed_entitlements.get("application-identifier") != expected_identifier:
    fail(f"signed application-identifier is {signed_entitlements.get('application-identifier')!r}; expected {expected_identifier!r}")
if signed_entitlements.get("com.apple.developer.team-identifier") != args.team:
    fail("signed app com.apple.developer.team-identifier does not match the selected Team ID")
if signed_entitlements.get("get-task-allow") is not get_task_allow:
    fail("signed app get-task-allow does not match the provisioning profile")

def entitlement_allowed(actual, allowed):
    if isinstance(actual, dict):
        return isinstance(allowed, dict) and all(
            key in allowed and entitlement_allowed(value, allowed[key])
            for key, value in actual.items()
        )
    if isinstance(actual, list):
        if not isinstance(allowed, list):
            return False
        return all(any(entitlement_allowed(item, candidate) for candidate in allowed) for item in actual)
    if isinstance(actual, str) and isinstance(allowed, str):
        return fnmatch.fnmatchcase(actual, allowed)
    return actual == allowed

for key, value in signed_entitlements.items():
    if key not in entitlements or not entitlement_allowed(value, entitlements[key]):
        fail(f"signed entitlement {key!r} is not authorized by the embedded provisioning profile")

# Ensure the certificate actually used to sign the app is one of the profile's
# developer certificates and that this exact certificate is still time-valid.
certificates = profile.get("DeveloperCertificates", [])
if not certificates:
    fail("profile contains no DeveloperCertificates")
with tempfile.TemporaryDirectory(prefix="smartsoil-profile-") as temp_dir:
    try:
        subprocess.run(
            ["codesign", "-d", "--extract-certificates", args.app],
            cwd=temp_dir, check=True, capture_output=True
        )
    except (subprocess.CalledProcessError, OSError) as exc:
        fail(f"cannot extract the app signing certificate ({exc})")
    signing_certificate = Path(temp_dir) / "codesign0"
    if not signing_certificate.is_file():
        fail("codesign did not expose the app's leaf signing certificate")
    signing_der = signing_certificate.read_bytes()
    signing_digest = hashlib.sha256(signing_der).digest()
    profile_digests = {hashlib.sha256(cert).digest() for cert in certificates}
    if signing_digest not in profile_digests:
        fail("the app signing certificate is not included in this provisioning profile")
    check = subprocess.run(
        ["openssl", "x509", "-inform", "DER", "-in", str(signing_certificate), "-checkend", "0", "-noout"],
        capture_output=True, text=True
    )
    if check.returncode != 0:
        fail("the actual app signing certificate has expired or is not yet valid")

print(f"Profile: {profile.get('Name', '(unnamed)')}")
print(f"Profile expires: {expires.astimezone().isoformat()}")
print(f"Team ID: {args.team}")
print(f"Application identifier: {application_identifier}")
print(f"Provisioned devices: {len(devices)}")
if args.device:
    print(f"Device UDID: {args.device} (included)")
print("Provisioning profile validation: OK")
