#!/usr/bin/env python3
"""Create the ESP8266 espconn CA-certificate flash image from one PEM certificate."""
import argparse
import pathlib
import struct
import subprocess
import tempfile


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True, help="Dedicated PEM CA certificate")
    parser.add_argument("--output", default="esp_ca_cert.bin")
    args = parser.parse_args()
    source = pathlib.Path(args.input)
    if not source.is_file():
        raise SystemExit(f"CA certificate not found: {source}")
    with tempfile.TemporaryDirectory() as tmp:
        der_path = pathlib.Path(tmp) / "rootCA.cer"
        subprocess.run(
            ["openssl", "x509", "-in", str(source), "-outform", "DER", "-out", str(der_path)],
            check=True,
        )
        der = der_path.read_bytes()
    if not der or len(der) > 4096 - 34:
        raise SystemExit("CA certificate must fit in one 4 KB flash sector")
    filename = b"rootCA.cer".ljust(32, b"\0")
    image = filename + struct.pack("<H", len(der)) + der
    pathlib.Path(args.output).write_bytes(image)
    print(f"Wrote {args.output}: {len(der)} DER bytes, one CA certificate")


if __name__ == "__main__":
    main()
