#!/usr/bin/env python3
"""Verify the generated header and QR contain matching supported TLS material."""
import hashlib
import json
from pathlib import Path

FIRMWARE_ROOT = Path(__file__).resolve().parents[1]
import re
import subprocess
import tempfile

header = (FIRMWARE_ROOT / "include/device_secrets.h").read_text()
qr = json.loads((FIRMWARE_ROOT / "device-qr.json").read_text())

def macro(name):
    match = re.search(r"^#define " + name + r" (.+)$", header, re.MULTILINE)
    if not match:
        raise ValueError("Missing " + name)
    return json.loads(match.group(1))

with tempfile.TemporaryDirectory() as tmp:
    cert = Path(tmp) / "cert.pem"
    key = Path(tmp) / "key.pem"
    cert.write_text(macro("DEVICE_LOCAL_CERT"))
    key.touch(mode=0o600)
    key.write_text(macro("DEVICE_LOCAL_KEY"))
    def openssl(*args):
        return subprocess.check_output(["openssl", *args])
    details = openssl("x509", "-in", str(cert), "-noout", "-text")
    if key.read_text().startswith("-----BEGIN RSA PRIVATE KEY-----"):
        assert b"sha256WithRSAEncryption" in details
        assert b"Public-Key: (2048 bit)" in details
    else:
        assert key.read_text().startswith("-----BEGIN EC PRIVATE KEY-----")
        assert b"ecdsa-with-SHA256" in details
        assert b"prime256v1" in details
    assert openssl("x509", "-in", str(cert), "-pubkey", "-noout") == openssl("pkey", "-in", str(key), "-pubout")
    der = openssl("x509", "-in", str(cert), "-outform", "DER")
    assert hashlib.sha256(der).hexdigest() == qr["localCertificateSHA256"]
    assert macro("DEVICE_HARDWARE_ID") == qr["hardwareId"]
    assert macro("DEVICE_AP_PASSWORD") == qr["apPassword"]
    assert macro("DEVICE_OWNERSHIP_PROOF") == qr["ownershipProof"]
print("Local certificate and pairing pin verified")
