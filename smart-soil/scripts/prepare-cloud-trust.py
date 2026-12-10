#!/usr/bin/env python3
"""Move an existing ESP8266 identity from a leaf pin to a CA trust bundle.

CA PEM must originate from a trusted independent source. Check the live cloud
endpoint against the given CA before modifying any device credential file.
"""
import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl

firmware = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser(description="迁移已有固件到可信 CA 验证")
p.add_argument("--ca", required=True, type=Path, help="可信 CA 根证书 PEM（非叶证书）")
p.add_argument("--header", type=Path, default=firmware / "include/device_secrets.h")
p.add_argument("--check-only", action="store_true")
args = p.parse_args()
header = args.header.resolve()
if not header.is_file():
    p.error(
        f"未找到固件私有配置：{header}；请先确认现有设备配置已迁移，"
        "不要重新生成设备身份或配对二维码。"
    )
if not args.ca.is_file():
    p.error(
        f"未找到可信 CA 文件：{args.ca.expanduser()}。"
        "请先按 docs/TLS_TRUST.md 从 Let's Encrypt 官方下载并核对"
        " ISRG Root X1 / X2，然后生成 ~/.smart-home/tls/ca-roots.pem。"
        " --check-only 仅校验已有文件，不会自动下载。"
    )
try:
    body = header.read_text()
except OSError as exc:
    p.error(f"读取现有设备私有配置失败：{exc}")

def macro(name):
    m = re.search(r'^#define ' + re.escape(name) + r' ("(?:\\.|[^"\\])*")\s*$', body, re.M)
    if m is None:
        p.error("缺少宏：" + name)
    return json.loads(m.group(1))

host = macro("DEVICE_CLOUD_HOST")
port = int(macro("DEVICE_CLOUD_PORT"))
try:
    ca = args.ca.read_text()
except (OSError, UnicodeError) as exc:
    p.error(f"读取可信 CA 文件失败：{exc}")
if not (100 <= len(ca) < 3072) or ca.count("-----BEGIN CERTIFICATE-----") != ca.count("-----END CERTIFICATE-----"):
    p.error("CA PEM 长度或结构无效（最多 3071 字节）")
try:
    context = ssl.create_default_context(cafile=str(args.ca))
    with socket.create_connection((host, port), timeout=15) as sock:
        with context.wrap_socket(sock, server_hostname=host) as tls:
            if not tls.getpeercert():
                p.error("未获取有效服务器证书")
except (ssl.SSLError, OSError) as exc:
    p.error("证书链、IP 身份或有效期校验失败，未修改文件：" + str(exc))
print("可信 CA / 服务器身份 / 证书有效期均已验证：", host)
if args.check_only:
    print("仅校验，未修改设备配置")
    raise SystemExit(0)

line = '#define DEVICE_CLOUD_CA_PEM ' + json.dumps(ca) + '\n'
if re.search(r'^#define DEVICE_CLOUD_CA_PEM .*$', body, re.M):
    body = re.sub(r'^#define DEVICE_CLOUD_CA_PEM .*$', lambda _: line.rstrip(), body, flags=re.M)
else:
    m = re.search(r'^#define DEVICE_CLOUD_CERT_SHA256 .*?\n', body, re.M)
    if m is None:
        p.error("不是预期的旧版固件头文件，拒绝修改")
    body = body[:m.end()] + line + body[m.end():]
backup = header.with_name(header.name + "." + datetime.now().strftime("%Y%m%d%H%M%S") + ".bak")
temp = header.with_name("." + header.name + ".cloud-trust-tmp")
if backup.exists() or temp.exists():
    p.error("备份文件或临时文件已存在，请先检查")
shutil.copy2(header, backup)
os.chmod(backup, 0o600)
try:
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as out:
        out.write(body)
    os.replace(temp, header)
finally:
    if temp.exists():
        temp.unlink()
os.chmod(header, 0o600)
print("已更新 CA 配置；设备身份、配对码、本地 TLS 私钥没有变化")
print("私有备份：", backup)
