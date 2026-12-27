#!/usr/bin/env python3
"""Publish a verified ESP8266 OTA image into the Go server's private firmware directory."""
import argparse
import hashlib
import json
import re
import shutil
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--firmware", required=True, help="Built smart-soil.bin image")
parser.add_argument("--version", required=True, help="Firmware semantic version, e.g. 2.3.1")
parser.add_argument(
    "--output-dir",
    required=True,
    help="SMART_HOME_FIRMWARE_DIR on the Go server (or a staging directory to upload)",
)
args = parser.parse_args()

if not re.fullmatch(r"[0-9]+\\.[0-9]+\\.[0-9]+", args.version):
    parser.error("--version must be MAJOR.MINOR.PATCH")

firmware = Path(args.firmware).resolve()
if not firmware.is_file():
    parser.error("Firmware image does not exist")
size = firmware.stat().st_size
if size <= 0 or size > 0xF0000:
    parser.error(f"Firmware image must be 1..{0xF0000} bytes for the 960KB OTA slots")

digest = hashlib.sha256(firmware.read_bytes()).hexdigest()
root = Path(args.output_dir).resolve()
version_dir = root / args.version
version_dir.mkdir(parents=True, exist_ok=True)
target = version_dir / "smart-soil.bin"
temporary = version_dir / "smart-soil.bin.tmp"
shutil.copyfile(firmware, temporary)
temporary.replace(target)

manifest = {"version": args.version, "size": size, "sha256": digest}
tmp = root / "manifest.json.tmp"
tmp.write_text(json.dumps(manifest, separators=(",", ":")) + "\\n", encoding="utf-8")
tmp.replace(root / "manifest.json")
print(f"Published {target}")
print(f"Manifest: {root / 'manifest.json'}")
print(f"Version: {args.version}; bytes: {size}; SHA-256: {digest}")
