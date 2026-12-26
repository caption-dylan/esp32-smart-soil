#!/usr/bin/env python3
"""Publish an ESP8266 OTA image and HTTPS manifest to a static firmware host directory."""
import argparse
import hashlib
import json
import re
import shutil
from pathlib import Path
from urllib.parse import urlparse

p = argparse.ArgumentParser()
p.add_argument("--firmware", required=True, help="Built smart-soil.bin image")
p.add_argument("--version", required=True, help="Firmware semantic version, e.g. 2.3.0")
p.add_argument("--base-url", required=True, help="Public HTTPS directory for versioned firmware files")
p.add_argument("--output-dir", required=True, help="Local directory served by the independent HTTPS firmware host")
a = p.parse_args()
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", a.version):
    p.error("--version must be MAJOR.MINOR.PATCH")
u = urlparse(a.base_url.rstrip("/") + "/")
if u.scheme != "https" or not u.hostname or u.username or u.password or u.query or u.fragment:
    p.error("--base-url must be an HTTPS URL without credentials, query or fragment")
firmware = Path(a.firmware).resolve()
if not firmware.is_file():
    p.error("Firmware image does not exist")
size = firmware.stat().st_size
if size <= 0 or size > 0xF0000:
    p.error(f"Firmware image must be 1..{0xF0000} bytes for the 960KB OTA slots")
digest = hashlib.sha256(firmware.read_bytes()).hexdigest()
root = Path(a.output_dir).resolve()
version_dir = root / a.version
version_dir.mkdir(parents=True, exist_ok=True)
target = version_dir / "smart-soil.bin"
shutil.copyfile(firmware, target)
manifest = {
    "version": a.version,
    "url": a.base_url.rstrip("/") + f"/{a.version}/smart-soil.bin",
    "size": size,
    "sha256": digest,
}
tmp = root / "manifest.json.tmp"
tmp.write_text(json.dumps(manifest, separators=(",", ":")) + "\n", encoding="utf-8")
tmp.replace(root / "manifest.json")
print(f"Published {target}")
print(f"Manifest: {root / 'manifest.json'}")
print(f"Version: {a.version}; bytes: {size}; SHA-256: {digest}")
