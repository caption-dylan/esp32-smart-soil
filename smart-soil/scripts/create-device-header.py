#!/usr/bin/env python3
"""Prepare device-specific firmware and QR payload without printing secrets."""
import argparse
import base64
import hashlib
import ssl
import json
import os
from pathlib import Path

FIRMWARE_ROOT = Path(__file__).resolve().parents[1]
import re
import secrets
import subprocess
import tempfile

def run(*args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL)

def write_new(path, content):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(content)

def decode(value, size):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", value):
        raise ValueError("Invalid base64url")
    result = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    if len(result) != size:
        raise ValueError("Invalid key length")
    return result

p = argparse.ArgumentParser()
p.add_argument("--device", required=True, help="Private JSON from server/cmd/enroll")
p.add_argument("--host", required=True, help="Cloud DNS hostname or public IP")
p.add_argument("--port", type=int, default=443)
p.add_argument("--cloud-path", choices=["", "/soil"], default="", help="Cloud service path; use /soil for shared HTTPS port")
p.add_argument("--cloud-ca", required=True, help="Trusted CA root PEM bundle; not the rotating leaf certificate")
p.add_argument("--ota-manifest-url", default="", help="Optional HTTPS manifest URL on the independent firmware host")
p.add_argument("--ota-ca", default="", help="Trusted OTA host CA PEM; defaults to --cloud-ca")
p.add_argument("--local-key-algorithm", choices=["rsa", "p256"], default="rsa", help="RSA for existing compatibility, P-256 recommended for new ESP8266 SDK v3.4 identities")
p.add_argument("--out", default=str(FIRMWARE_ROOT / "include/device_secrets.h"))
p.add_argument("--qr", default=str(FIRMWARE_ROOT / "device-qr.json"))
args = p.parse_args()
# Do not accidentally create a different identity when upgrading an existing checkout.
if (Path(args.out).resolve() == FIRMWARE_ROOT / "include/device_secrets.h"
        and Path(args.qr).resolve() == FIRMWARE_ROOT / "device-qr.json"
        and (not Path(args.out).exists() or not Path(args.qr).exists())
        and any((FIRMWARE_ROOT.parent / name).exists()
                for name in ("include/device_secrets.h", "device-qr.json"))):
    p.error("Legacy device credentials found. Run smart-soil/scripts/migrate-local-files.py first.")
d = json.loads(Path(args.device).read_text())
if not re.fullmatch(r"[A-Za-z0-9_-]{1,40}", d["hardwareId"]):
    p.error("hardwareId must be 1–40 ASCII ID characters")
if not re.fullmatch(r"[A-Za-z0-9.-]{1,128}", args.host) or not 1 <= args.port <= 65535:
    p.error("Invalid cloud host or port")
decode(d["publicKey"], 32)
decode(d["privateSeed"], 32)
decode(d["ownershipProof"], 32)
if Path(args.out).exists() or Path(args.qr).exists():
    p.error("Refusing to overwrite existing device credentials")
ca_text = Path(args.cloud_ca).read_text()
if not (100 <= len(ca_text) < 3072):
    p.error("CA bundle must be 100..3071 bytes")
try:
    ssl.create_default_context(cafile=args.cloud_ca)
except ssl.SSLError as exc:
    p.error(f"Invalid CA trust bundle: {exc}")
if "-----BEGIN CERTIFICATE-----" not in ca_text or "-----END CERTIFICATE-----" not in ca_text:
    p.error("Expected PEM CA certificates")
with tempfile.TemporaryDirectory() as tmp:
    key, cert = str(Path(tmp) / "key.pem"), str(Path(tmp) / "cert.pem")
    if args.local_key_algorithm == "p256":
        subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key], check=True)
    else:
        subprocess.run(["openssl", "genrsa", "-out", key, "2048"], check=True)
        if not Path(key).read_text().startswith("-----BEGIN RSA PRIVATE KEY-----"):
            traditional = str(Path(tmp) / "rsa.pem")
            subprocess.run(["openssl", "rsa", "-traditional", "-in", key, "-out", traditional], check=True)
            os.replace(traditional, key)
        if not Path(key).read_text().startswith("-----BEGIN RSA PRIVATE KEY-----"):
            raise ValueError("Expected traditional RSA private key")
    subprocess.run(["openssl", "req", "-new", "-x509", "-sha256", "-key", key, "-out", cert,
                    "-days", "3650", "-subj", "/CN=SmartSoil"], check=True)
    local_pem, local_key = Path(cert).read_text(), Path(key).read_text()
    local_der = run("openssl", "x509", "-in", cert, "-outform", "DER")
ap_password = secrets.token_urlsafe(18)
ap_ssid = "SmartSoil-" + hashlib.sha256(d["hardwareId"].encode()).hexdigest()[:8]
ota_url = args.ota_manifest_url.strip()
ota_ca_text = ""
if ota_url:
    from urllib.parse import urlparse
    parsed = urlparse(ota_url)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
        p.error("--ota-manifest-url must be an HTTPS URL without credentials, query or fragment")
    ota_ca_path = args.ota_ca or args.cloud_ca
    ota_ca_text = Path(ota_ca_path).read_text()
    if not (100 <= len(ota_ca_text) < 3072):
        p.error("OTA CA bundle must be 100..3071 bytes")
    try:
        ssl.create_default_context(cafile=ota_ca_path)
    except ssl.SSLError as exc:
        p.error(f"Invalid OTA CA trust bundle: {exc}")
values = {
    "DEVICE_HARDWARE_ID": d["hardwareId"],
    "DEVICE_PUBLIC_KEY": d["publicKey"],
    "DEVICE_PRIVATE_SEED": d["privateSeed"],
    "DEVICE_OWNERSHIP_PROOF": d["ownershipProof"],
    "DEVICE_AP_PASSWORD": ap_password,
    "DEVICE_AP_SSID": ap_ssid,
    "DEVICE_CLOUD_HOST": args.host,
    "DEVICE_CLOUD_PORT": str(args.port),
    "DEVICE_CLOUD_PATH": args.cloud_path,
    "DEVICE_CLOUD_CA_PEM": ca_text,
    "DEVICE_OTA_MANIFEST_URL": ota_url,
    "DEVICE_OTA_CA_PEM": ota_ca_text,
    "DEVICE_LOCAL_CERT": local_pem,
    "DEVICE_LOCAL_KEY": local_key,
}
header = "#ifndef DEVICE_SECRETS_H\n#define DEVICE_SECRETS_H\n" + "".join(
    "#define " + key + " " + json.dumps(value) + "\n" for key, value in values.items()
) + "#endif\n"
write_new(args.out, header)
write_new(args.qr, json.dumps({
    "hardwareId": d["hardwareId"], "devicePublicKey": d["publicKey"],
    "ownershipProof": d["ownershipProof"], "ssid": ap_ssid,
    "apPassword": ap_password,
    "localCertificateSHA256": hashlib.sha256(local_der).hexdigest(),
    "localPort": 8443
}, indent=2) + "\n")
print("Created private firmware header and pairing payload. Keep both outside version control.")
