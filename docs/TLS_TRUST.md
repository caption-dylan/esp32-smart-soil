# ESP8266 TLS 长期信任与证书续签

## 背景

原固件把完整服务器叶证书的 SHA-256 指纹编译进私有头文件。Caddy 通过公网 IP 获取的 Let's Encrypt 短期证书正常续签会更换叶证书，导致断电重连时报 `TLS cloud leaf pin mismatch`，不能长期使用。

本方案仍采用 ESP8266 RTOS SDK v3.4 (mbedTLS 2.16.x)，不降级、不跳过证书校验，不生成新的设备密钥或配对二维码。

## 实现

- **证书链**：mbedTLS `VERIFY_REQUIRED`、完整 CA 签名链、密钥用法及有效期检查。私有配置提供一个或多个受信任的自签根 CA（不放入 Git）。
- **服务器身份**：DNS 使用 mbedTLS DNS 名称验证。旧版 mbedTLS 不支持 IP SAN，IPv4 地址单独校验签名证书中的 ASN.1 `iPAddress` SAN，既不接受 DNS SAN 代替，也不回退 CN。IPv6 尚未支持，请勿配置 IPv6 地址。
- **时间**：联网后首先通过 SNTP 校时，只有最近 12 小时同步、时间不早于 2025 且无显著回拨才允许进行云端 TLS 握手。经认证的服务端心跳时间作为 NVS 回拨下限，每天最多持久化一次；无可信时间则拒绝连接，不禁用证书有效期检查。
- **信任配置**：出厂根 CA 版本为 1。可以通过已认证的云端 WSS `TRUST_UPDATE` 命令下发版本号更大的新 CA PEM，NVS 独立命名空间 `cloudtrust` 原子存储，不触及原绑定、Wi-Fi、设备私钥和本地 HTTPS 证书。固件会先用新的根 CA 验证当前 TLS 对端，验证失败绝不覆盖原有信任配置。
- **更新确认**：服务器现有 `COMMAND_ACK`、`COMMAND_RESULT` 和 `GET /api/v1/commands/{id}` 可查询更新是否成功，设备状态 `properties.trustVersion` 报告已用的配置版本。

**限制**：升级 CA 必须在旧信任链仍可成功连接时完成。换 CA 时先下发同时包含**旧根和新根**的 PEM，再切换服务器证书，最后下发仅保留新根的更高版本。服务端在验证时要求根证书自签且仍在有效期内。将根证书预先换成无法验证当前服务器的单一根会被固件拒绝。

该版本不包含固件 OTA：从旧叶证书指纹固件迁移到 CA 验证仍需**一次物理烧录**。未来仅正常续签服务器叶证书无需烧录。如果根 CA 已经完全失效、旧设备离线，仍需物理恢复；请在 CA 到期之前执行滚动更新。NVS 物理防篡改不由此协议保证，具有物理 Flash 访问权的攻击者仍可能更改存储；部署层面应控制物理接入。

## 已绑定设备迁移（保留所有身份）

1. 先从 [Let's Encrypt 官方证书列表](https://letsencrypt.org/certificates/) 下载 **ISRG Root X1** 和 **ISRG Root X2** 的自签根证书。不能把服务器叶证书或中间证书当成根信任锚。使用 TLS 正常校验官方 HTTPS，不要通过 `curl -k` 跳过验证：

   ```bash
   mkdir -p "$HOME/.smart-home/tls"
   chmod 700 "$HOME/.smart-home/tls"
   curl -fLsS https://letsencrypt.org/certs/isrgrootx1.pem -o "$HOME/.smart-home/tls/isrgrootx1.pem"
   curl -fLsS https://letsencrypt.org/certs/isrg-root-x2.pem -o "$HOME/.smart-home/tls/isrg-root-x2.pem"
   cat "$HOME/.smart-home/tls/isrgrootx1.pem" "$HOME/.smart-home/tls/isrg-root-x2.pem" > "$HOME/.smart-home/tls/ca-roots.pem"
   openssl x509 -in "$HOME/.smart-home/tls/isrgrootx1.pem" -noout -subject -fingerprint -sha256
   openssl x509 -in "$HOME/.smart-home/tls/isrg-root-x2.pem" -noout -subject -fingerprint -sha256
   wc -c "$HOME/.smart-home/tls/ca-roots.pem"
   ```

   必须从 Let’s Encrypt 官方页面核对证书主体和 SHA-256 指纹；两个 PEM 拼接后的总字节数必须小于 3072。服务器如果切换到其他 CA，不能直接套用这个根证书包。

2. 用 Mac 的系统 CA、IP 身份及证书链验证当前公网服务，随后修改**现有**私有固件头文件：

   ```bash
   # 项目根目录；示例 root-ca.pem 必须事先通过可信渠道下载和核对
   python3 smart-soil/scripts/prepare-cloud-trust.py --ca $HOME/.smart-home/tls/ca-roots.pem --check-only
   python3 smart-soil/scripts/prepare-cloud-trust.py --ca $HOME/.smart-home/tls/ca-roots.pem
   ```

3. 先备份 Flash 和忽略的私有头文件；断开水泵供电，再编译/烧录，绝对不要执行 `erase`：

   ```bash
   bash smart-soil/scripts/sdk-build.sh debug
   bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110
   bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110
   ```

4. 串口须观察到 `Cloud UTC synchronization started`、`Cloud TLS CA and identity OK`、`Cloud WSS connected`。确认 iPhone 中已上线，并进行多轮断电启动、Wi-Fi 中断及证书续签测试（断开水泵电源）。
5. 保管好 `device_secrets.h.*.bak`，它含设备私钥；确认后清理多余本地私有备份，不得上传 Git。

## 新设备制作

`create-device-header.py` 不再接受 `--cloud-cert`，改为 `--cloud-ca $HOME/.smart-home/tls/ca-roots.pem`。除该参数外，生成身份的过程不变；已有设备请使用上面的迁移脚本，不得重新生成身份。

## 远程根 CA 更新

认证用户需要持有**设备所属家庭的现有登录 Bearer Token**。此 Token 不应写入 shell 历史、日志或文档。以下命令仅为服务接口使用示例：

```bash
# 在 shell 中安全输入访问 Token 和设备 ID
read -rs 'SMART_HOME_TOKEN?访问 Token: '
echo
export SMART_HOME_TOKEN
read -r 'DEVICE_ID?设备 ID: '
export DEVICE_ID
export CA_FILE=/secure/new-ca-bundle.pem
export VERSION=2

# 需要 python3 生成合法 JSON，请勿在终端直接打印包含 Token 的信息
python3 - <<'PY'
import json, os, subprocess, uuid
url=f"https://106.13.14.199/soil/api/v1/devices/{os.environ['DEVICE_ID']}/commands"
body={"commandId":str(uuid.uuid4()),"action":"TRUST_UPDATE","params":{
    "version":int(os.environ["VERSION"]),
    "caPem":open(os.environ["CA_FILE"]).read()
}}
subprocess.run(["curl","--fail-with-body","-sS","-X","POST",url,
    "-H","Authorization: Bearer "+os.environ["SMART_HOME_TOKEN"],
    "-H","Content-Type: application/json",
    "--data-binary","@-"],input=json.dumps(body).encode(),check=True)
PY
unset SMART_HOME_TOKEN
```

接口返回 HTTP 202 仅表示命令已排队；**必须**通过返回的 `command.id`（如实际 JSON 为命令对象，则取 `data.id`）轮询：

`GET /soil/api/v1/commands/{commandId}`

确认状态 `SUCCESS` 后再通过设备状态确认 `properties.trustVersion`。更新失败不要重复使用相同 version；首先排查服务端证书链、CA 是否同时涵盖当前签发链、时间和设备状态。

注意：正在使用的短期公网 IP 证书可能更换签发链，根 CA 库必须包含实际可信的完整根链。ESP8266 SDK 及 mbedTLS 2.16.x 本身仍较旧，生产设备建议规划硬件升级与可信固件更新机制。
