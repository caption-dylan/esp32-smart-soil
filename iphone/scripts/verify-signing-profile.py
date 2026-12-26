#!/usr/bin/env python3
"""Validate an embedded iOS provisioning profile before distributing/installing an app."""
import argparse
import datetime as dt
import fnmatch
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

certificates = profile.get("DeveloperCertificates", [])
if not certificates:
    fail("profile contains no DeveloperCertificates")
valid_certificate_found = False
with tempfile.TemporaryDirectory(prefix="smartsoil-profile-") as temp_dir:
    for index, certificate in enumerate(certificates):
        cert_path = Path(temp_dir) / f"developer-{index}.der"
        cert_path.write_bytes(certificate)
        check = subprocess.run(
            ["openssl", "x509", "-inform", "DER", "-in", str(cert_path), "-checkend", "0", "-noout"],
            capture_output=True, text=True
        )
        if check.returncode == 0:
            valid_certificate_found = True
            break
if not valid_certificate_found:
    fail("all developer certificates embedded in the profile are expired or invalid")

print(f"Profile: {profile.get('Name', '(unnamed)')}")
print(f"Profile expires: {expires.astimezone().isoformat()}")
print(f"Team ID: {args.team}")
print(f"Application identifier: {application_identifier}")
print(f"Provisioned devices: {len(devices)}")
if args.device:
    print(f"Device UDID: {args.device} (included)")
print("Provisioning profile validation: OK")
