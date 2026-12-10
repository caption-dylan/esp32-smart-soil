# Smart Home 常用命令手册

适用于 macOS 开发、ESP8266 智能土壤固件、iPhone/iPad 客户端及 Linux Go 服务端。

除非特别说明，所有命令均从仓库根目录执行。示例中的服务器地址、SSH 用户、串口及设备 ID 必须替换为实际值。命令、参数、路径保留原始英文，标题、注释和说明统一使用中文。

## 一、Git 仓库

```bash
# 切换到主分支并拉取最新代码
git switch main
git pull --ff-only origin main

# 查看当前状态及最近提交
git status -sb
git log -5 --oneline

# 查看最近一次提交的修改
git show --stat HEAD
```

## 二、智能土壤固件（smart-soil）

当前固件为 ESP8266 NodeMCU V2，使用 ESP8266 RTOS SDK v3.4。其他设备固件以后放到独立目录，不共用此设备专属烧录脚本。

### 2.1 安装开发环境、迁移本地配置

```bash
# 首次安装固定版本 SDK、编译器及 Python 环境
bash smart-soil/scripts/sdk-install.sh

# 旧目录迁移后执行一次，保留已有设备身份
python3 smart-soil/scripts/migrate-local-files.py

# 查看串口设备（macOS）
ls /dev/cu.usb*
```

### 2.2 编译、清理与测试

```bash
# 调试版本
bash smart-soil/scripts/sdk-build.sh debug

# 发布版本
bash smart-soil/scripts/sdk-build.sh release

# 清理相应版本编译缓存
bash smart-soil/scripts/sdk-build.sh debug clean
bash smart-soil/scripts/sdk-build.sh release clean

# 固件主机端单元测试
bash smart-soil/scripts/test-firmware-host.sh

# 检查本地 HTTPS 证书与配对信息
python3 smart-soil/scripts/check-local-https.py
```

构建产物位于 `smart-soil/.sdk-build/debug/` 和 `smart-soil/.sdk-build/release/`。

### 2.3 固件烧录与串口日志

先断开水泵供电，确认开发板串口。以下以 `/dev/cu.usbserial-110` 为例。

```bash
# 调试版本：自动编译并烧录
bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110

# 发布版本：自动编译并烧录
bash smart-soil/scripts/sdk-build.sh release flash /dev/cu.usbserial-110

# 查看调试版本串口日志
bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110

# 查看发布版本串口日志
bash smart-soil/scripts/sdk-build.sh release monitor /dev/cu.usbserial-110

# 调试版本烧录成功后立即查看日志
bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110 &&
bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110
```

串口监视器通常使用 Ctrl+] 退出。也可以设置环境变量 `SMART_SOIL_PORT` 指定默认串口。

### 2.4 备份与擦除

```bash
# 备份完整 Flash（含设备凭证，妥善保管）
bash smart-soil/scripts/sdk-build.sh debug backup /dev/cu.usbserial-110
```

备份默认位于 `~/.smart-home/`。

**危险操作：** 下面命令将擦除整个 Flash，包括 Wi-Fi 和设备绑定数据。只有明确需要恢复出厂时才执行；先断开水泵供电、备份 Flash 并处理旧服务端绑定，按提示输入确认文字。正常升级不需要擦除。

```bash
bash smart-soil/scripts/sdk-build.sh debug erase /dev/cu.usbserial-110
```

### 2.5 新设备身份与配对文件

仅适用于新设备，不要为已配对设备重复生成身份。下列身份文件包含敏感内容，请勿提交 Git。

```bash
# 为新设备生成独立注册文件及私有凭证
(
  cd server
  go run ./cmd/enroll -id soil-01 \
    -out /tmp/soil-01-enrollment.json \
    -device /tmp/soil-01-private.json
)

# 生成固件私有头文件及配对二维码 JSON
# 可信 CA 根证书必须来自可信渠道；下面的地址和文件路径需替换
python3 smart-soil/scripts/create-device-header.py \
  --device /tmp/soil-01-private.json \
  --host example.com \
  --port 443 \
  --cloud-path /soil \
  --cloud-ca  "$HOME/.smart-home/tls/ca-roots.pem"
```

默认输出 `smart-soil/include/device_secrets.h` 和 `smart-soil/device-qr.json`；已有设备应保留原文件，新设备注册记录须安全合并到远端注册文件，不能直接覆盖全部旧设备注册信息。若服务不使用 `/soil` 路由，省略 `--cloud-path /soil`。证书更新由可信 CA 验证自动适配，不要关闭证书链或 IP 身份校验。

## 三、iPhone / iPad 客户端（iphone）

需要完整 Xcode、Swift、XcodeGen。以下命令均不需要修改现有签名配置，除非明确进行真机安装。

### 3.1 开发工具与 Xcode 工程

```bash
# 查看开发环境版本
xcodebuild -version
swift --version

# 安装 XcodeGen
brew install xcodegen

# 生成并打开 Xcode 工程
(cd iphone && xcodegen generate && open SmartHome.xcodeproj)

# 查看模拟器
xcrun simctl list devices available

# 查看可安装的真机
bash iphone/install.sh --list
```

### 3.2 Swift 核心测试

```bash
# 全量测试
(cd iphone && swift test)

# 多设备类型、控制能力、配对测试
(cd iphone && swift test --filter AccessoryProfileTests)

# 局域网权限相关回归测试
(cd iphone && swift test --filter WelcomeStudioTests)
```

### 3.3 模拟器编译

```bash
(
  cd iphone
  xcodegen generate &&
  xcodebuild -project SmartHome.xcodeproj -scheme SmartHome \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO build
)
```

发布版本将 `-configuration Debug` 改为 `-configuration Release`。

### 3.4 模拟器界面验收

先生成 Xcode 工程，再根据需要运行相应设备与外观的验收测试。深色模式脚本同时测试大字体场景。

```bash
(cd iphone && xcodegen generate)

bash iphone/scripts/simulator-acceptance.sh iPhone light
bash iphone/scripts/simulator-acceptance.sh iPhone dark
bash iphone/scripts/simulator-acceptance.sh iPad light
bash iphone/scripts/simulator-acceptance.sh iPad dark
```

结果位于 `iphone/acceptance-results/`。

### 3.5 真机安装（个人免费开发者账号）

```bash
# 默认调试版本，个人团队模式
bash iphone/install.sh -P

# 发布版本
bash iphone/install.sh -P --release

# 指定设备名称（替换为实际设备名）
bash iphone/install.sh -P --device '设备名称'

# 指定开发团队（替换为实际团队 ID）
bash iphone/install.sh -P --team TEAMID1234

# 仅编译签名，不安装
bash iphone/install.sh -P --build-only

# 安装但不自动启动
bash iphone/install.sh -P --no-launch

# 查看全部参数
bash iphone/install.sh --help
```

个人团队默认不启用 Hotspot Configuration entitlement。首次安装需在 Xcode 登录 Apple 账号、完成签名及设备信任设置；不要为个人免费账号强行启用不支持的 entitlement。

## 四、Go 服务端（server）

要求 Go 1.23 或更高版本。默认本地端口为 8766；采用共享 Caddy HTTPS 的部署默认内部端口为 8767。

### 4.1 依赖修复与测试

```bash
(
  cd server
  # 补全 go.mod / go.sum，解决间接依赖校验记录缺失
  go mod tidy &&
  go mod download &&
  go mod verify &&
  # 全量测试及并发检测
  go test -race -count=1 ./... &&
  # 静态检查
  go vet ./...
)

# 单独测试多设备能力规则
(cd server && go test -v -count=1 ./internal/model -run TestAccessory)

# Caddy 配置合并脚本测试
python3 server/scripts/test-merge-caddy.py
```

如果依赖文件发生变化，验证后检查 `git diff -- server/go.mod server/go.sum`，将必要的依赖变更一并提交，不要手工填写未经验证的校验值。

### 4.2 本地启动及构建

```bash
# 本地启动（默认 127.0.0.1:8766）
(cd server && go run ./cmd/server)

# 另一终端检查本地服务
curl -fsS http://127.0.0.1:8766/healthz

# 构建 Linux amd64 程序（默认）
bash server/scripts/build.sh

# 构建 Linux arm64 程序
GOARCH=arm64 bash server/scripts/build.sh

# 构建当前 Mac 架构的本地程序
GOOS=darwin GOARCH="$(go env GOARCH)" bash server/scripts/build.sh
```

构建产物为 `server/bin/smart-home`，每次构建会替换相同路径的文件。

### 4.3 远程一键部署

从 Mac 运行。目标 Linux 服务器需要 SSH、systemd、flock、curl 及 root 或 sudo 权限，无需安装 Go。升级前备份数据库；脚本保留已有环境配置、注册文件和数据库，但没有自动回滚。

```bash
# 先确认依赖完整
(cd server && go mod tidy && go mod verify)

# 已有 Caddy /soil 路由、后端端口 8767：只更新 Go 服务
bash server/scripts/deploy.sh \
  --health-url http://127.0.0.1:8767/healthz \
  root@SERVER_IP

# 后端使用默认 8766 端口
bash server/scripts/deploy.sh root@SERVER_IP

# 指定 SSH 端口和密钥
bash server/scripts/deploy.sh -p 2222 -i ~/.ssh/id_ed25519 \
  --health-url http://127.0.0.1:8767/healthz \
  ubuntu@SERVER_IP

# 使用 SSH 配置中的主机别名
bash server/scripts/deploy.sh \
  --health-url http://127.0.0.1:8767/healthz my-server

# 安装新程序但不重启已有服务
bash server/scripts/deploy.sh --no-restart root@SERVER_IP

# 查看全部部署参数
bash server/scripts/deploy.sh --help
```

### 4.3.1 macOS 打包提示与首次启动

- Linux 解压出现 `LIBARCHIVE.xattr.com.apple.provenance` 表示归档包含 macOS 扩展属性；部署脚本已统一使用 `ustar` 格式，不再带入这些扩展属性，不必关闭 Linux 上的安全检查。
- 安装脚本不再对所有升级无条件提示配置。若部署时提示服务原先未运行，**只安装了程序，没有自动启动**；请先检查配置及设备注册文件，不要把该提示理解为运行成功。
- 已运行的服务部署时会重启并进行后端健康检查；如明确加上 `--no-restart`，需要随后手动重启并验证。

```bash
# 下列命令在 Linux 服务器上执行
sudo systemctl status smart-home --no-pager
sudo grep -E '^(SMART_HOME_ADDR|SMART_HOME_ENROLLMENT|SMART_HOME_PUBLIC_URL)=' /etc/smart-home/server.env
sudo ls -l /etc/smart-home/enrollment.json
sudo journalctl -u smart-home -n 50 --no-pager

# 确认 server.env、设备注册文件已配置完成后才启动
sudo systemctl enable --now smart-home
curl -fsS http://127.0.0.1:8767/healthz  # 有共享 Caddy 的默认端口
```

注意实际健康检查端口以 `SMART_HOME_ADDR` 为准。已绑定设备请保留原注册文件，**不要重新生成或覆盖**；若不存在，请先从安全备份恢复。首次安装时创建空数组 `[]` 只适用于还没有登记任何设备的环境。

只有首次配置或需要调整 Caddy 时才执行下面命令（将 SERVER_IP 替换为真实公网 IPv4）：

```bash
bash server/scripts/deploy.sh --caddy-ip SERVER_IP root@SERVER_IP
```

已有共享 HTTPS 入口默认保留原网站，智能家居使用 `/soil` 路径，内部监听 8767。首次安装未运行的服务不会自动启动，配置完成后再执行启动命令。日常升级优先使用不带 `--caddy-ip` 的命令，避免修改已有 Caddy 配置。

### 4.4 远端服务管理（登录 Linux 后执行）

```bash
# 查看状态
sudo systemctl status smart-home --no-pager

# 启动并设置开机自启
sudo systemctl enable --now smart-home

# 启动、停止、重启
sudo systemctl start smart-home
sudo systemctl stop smart-home
sudo systemctl restart smart-home

# 查看最近日志或实时跟踪
sudo journalctl -u smart-home -n 100 --no-pager
sudo journalctl -u smart-home -f

# 查看本地监听端口
sudo ss -ltnp | grep -E ':(8766|8767)\b'

# 检查本地服务（按实际端口）
curl -fsS http://127.0.0.1:8767/healthz

# 编辑配置（修改后需重启）
sudo nano /etc/smart-home/server.env
sudo systemctl restart smart-home
```

### 4.5 HTTPS / Caddy 检查

```bash
# 在 Mac 或服务器检查公网 HTTPS
curl -fsS https://SERVER_IP/soil/healthz

# 以下在服务器执行
sudo systemctl status caddy --no-pager
sudo caddy validate --config /etc/caddy/Caddyfile
sudo journalctl -u caddy -n 100 --no-pager

# 仅在配置校验成功后重新加载
sudo caddy validate --config /etc/caddy/Caddyfile &&
sudo systemctl reload caddy
```

iPhone 配置的远程服务地址应与实际 HTTPS 入口一致，如 `https://SERVER_IP/soil`。不要将内部明文 HTTP 端口直接暴露公网，也不要使用跳过证书验证的参数。

### 4.6 数据库备份与文件位置

在远端 Linux 执行，需要已安装 sqlite3 命令行工具。使用 SQLite 在线备份，不直接复制正在写入的 WAL 数据库。

```bash
sudo bash -c '
set -e
umask 077
mkdir -p /root/smart-home-backups
backup="/root/smart-home-backups/smart-home-$(date +%Y%m%d-%H%M%S).sqlite3"
sqlite3 /var/lib/smart-home/smart-home.sqlite3 ".backup $backup"
sqlite3 "$backup" "PRAGMA quick_check;"
printf "备份位置：%s\n" "$backup"
'
```

| 内容 | 路径 |
| --- | --- |
| 服务程序 | `/usr/local/bin/smart-home` |
| 服务配置 | `/etc/smart-home/server.env` |
| 设备注册文件 | `/etc/smart-home/enrollment.json` |
| SQLite 数据库 | `/var/lib/smart-home/smart-home.sqlite3` |
| systemd 服务 | `/etc/systemd/system/smart-home.service` |
| Caddy 配置 | `/etc/caddy/Caddyfile` |

以上是项目默认路径，实际路径以服务器配置为准。

## 五、日常一键验证

以下命令在仓库根目录执行，任一步失败即停止，不烧录固件、不安装真机、不部署远程服务器。

```bash
bash -e -o pipefail <<'VERIFY'
echo '========== Go 服务端 =========='
(
  cd server
  go mod tidy
  go mod verify
  go test -race -count=1 ./...
  go vet ./...
  bash scripts/build.sh
)

echo '========== iPhone 核心及模拟器编译 =========='
(
  cd iphone
  swift test
  xcodegen generate
  xcodebuild -project SmartHome.xcodeproj -scheme SmartHome \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO build
)

echo '========== 智能土壤固件测试 =========='
bash smart-soil/scripts/test-firmware-host.sh

echo '========== 上述自动验证全部通过 =========='
VERIFY
```

此命令不代表实际硬件验收完成。需要进一步验证时，运行模拟器 UI 验收、固件编译、真机安装及真实设备配对/控制测试。水泵测试必须遵守设备安全要求。

## 六、常用文档

- [公共通信协议](protocol/README.md)
- [多类型设备协议](protocol/accessory-v1.md)
- [ESP8266 SDK 使用说明](docs/ESP8266_SDK_34.md)
- [Go 服务端说明](server/README.md)
- [iPhone 客户端说明](iphone/README.md)


## 七、TLS 证书续签免烧录

新版本固件通过可信根 CA、证书链、IP SAN 与 SNTP 自动校时验证远端，正常 Caddy 证书续签无需再次烧录。已有设备迁移须先从 [Let's Encrypt 官方证书列表](https://letsencrypt.org/certificates/) 获取并核对可信 CA 根证书，建议参考 [TLS 迁移指南](docs/TLS_TRUST.md) 生成 `$HOME/.smart-home/tls/ca-roots.pem`。只更新现有头文件，不重新生成二维码或设备私钥：

```bash
python3 smart-soil/scripts/prepare-cloud-trust.py --ca  "$HOME/.smart-home/tls/ca-roots.pem" --check-only
python3 smart-soil/scripts/prepare-cloud-trust.py --ca  "$HOME/.smart-home/tls/ca-roots.pem"
bash smart-soil/scripts/sdk-build.sh debug
# 断开水泵供电后再执行烧录
bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110
bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110
```

更换根 CA 前通过已有的受认证 WSS 通道更新版本化信任配置，详见 [TLS 信任与迁移说明](docs/TLS_TRUST.md)。
