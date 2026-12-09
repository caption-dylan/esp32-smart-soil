#!/usr/bin/env python3
"""Copy ignored device files from the pre-split layout without regenerating them."""
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
names = ("include/device_secrets.h", "device-qr.json")
pairs = [(root.parent / name, root / name) for name in names]

# Check the whole pair before creating files. Refuse differences, never overwrite.
for source, target in pairs:
    if source.is_symlink() or target.is_symlink():
        sys.exit("Refusing symbolic links in credential migration.")
    if target.exists():
        if not target.is_file() or (source.exists() and
                (not source.is_file() or source.read_bytes() != target.read_bytes())):
            sys.exit("Existing credential differs; resolve privately before migration.")
    elif not source.is_file():
        sys.exit("Missing original device header or QR; restore from your private backup first.")

created = []
try:
    for source, target in pairs:
        if target.exists():
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        created.append(target)
        with os.fdopen(fd, "wb") as out:
            out.write(source.read_bytes())
    subprocess.run([sys.executable, str(root / "scripts/test-local-cert.py")], check=True)
except BaseException:
    for target in created:
        target.unlink()
    raise
print("Existing credentials verified in smart-soil/. Original files retained; no regeneration or flash erase.")
