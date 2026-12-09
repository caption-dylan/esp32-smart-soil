#!/usr/bin/env python3
"""Read-only AP HTTPS probe. Trust the existing local certificate and QR pin."""
import argparse
import hashlib
import http.client
import json
from pathlib import Path

FIRMWARE_ROOT = Path(__file__).resolve().parents[1]
import re
import ssl
import sys

p = argparse.ArgumentParser()
p.add_argument("--header", default=str(FIRMWARE_ROOT / "include/device_secrets.h"))
p.add_argument("--qr", default=str(FIRMWARE_ROOT / "device-qr.json"))
args = p.parse_args()
stage = "local certificate / QR"
conn = None
try:
    header = Path(args.header).read_text()
    qr = json.loads(Path(args.qr).read_text())
    match = re.search(r"^#define DEVICE_LOCAL_CERT (.+)$", header, re.MULTILINE)
    if match is None:
        raise ValueError("missing local certificate")
    pem = json.loads(match.group(1))
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
    if pin != qr["localCertificateSHA256"].lower():
        raise ValueError("header and QR certificate fingerprints differ")
    print("Header / QR pin: OK", flush=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.maximum_version = ssl.TLSVersion.TLSv1_2
    # A unique self-signed device certificate is the sole trust anchor.
    # Hostname validation is replaced by exact leaf pin verification before HTTP.
    context.check_hostname = False
    context.verify_mode = ssl.CERT_REQUIRED
    context.load_verify_locations(cadata=pem)
    stage = "TLS connect"
    conn = http.client.HTTPSConnection("192.168.4.1", 8443, timeout=25, context=context)
    conn.connect()
    peer = conn.sock.getpeercert(binary_form=True)
    if not peer or hashlib.sha256(peer).hexdigest() != pin:
        raise ValueError("device leaf pin mismatch")
    print("TLS / device pin: OK", flush=True)
    stage = "GET /local/v1/info"
    conn.request("GET", "/local/v1/info", headers={"Accept": "application/json", "Connection": "close"})
    response = conn.getresponse()
    print("HTTP status:", response.status, flush=True)
    if response.status != 200:
        raise ValueError("device returned non-200")
    result = json.loads(response.read(4097))
    info = result["data"]
    if result["code"] != "OK" or info["hardwareId"] != qr["hardwareId"] or info["protocolVersion"] != 1:
        raise ValueError("device identity or protocol mismatch")
    if info["bound"]:
        raise ValueError("device already bound")
    print("Device ID / protocol / unbound state: OK")
except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException) as exc:
    # Do not dump the header, pairing JSON, response body, or credentials.
    print(f"FAILED at {stage}: {type(exc).__name__}", file=sys.stderr)
    if isinstance(exc, ssl.SSLError):
        print("TLS reason:", exc.reason, file=sys.stderr)
    elif isinstance(exc, ValueError) and exc.args and isinstance(exc.args[0], str) and type(exc) is ValueError:
        print(exc.args[0], file=sys.stderr)
    sys.exit(1)
finally:
    if conn is not None:
        conn.close()
