# 智能土壤：本地自动浇水时段（ESP8266 + iPhone + Go）

## 设计目的

正午高温时不自动启动水泵。iPhone 仅负责设置，ESP8266 在本地根据湿度和时段执行，不依赖手机或服务器持续发送浇水指令。

默认 **06:00–10:00 和 17:00–21:00**（两个可编辑的本地时间段），其余时段不会自动启动水泵。每段的开始时间包含、结束时间不包含。设置跨午夜时间段（例如 22:00–02:00）也支持。自动养护总开关仍须主动开启，且传感器必须先校准。

手动浇水不受时间段限制，但依然受设备健康、运行时长与冷却保护约束。若自动浇水过程中到达禁止时段，设备立即停止自动水泵；手动操作不被中断。

## 在 iPhone 中设置

家庭 → 设备详情 → 自动养护 → 编辑养护设置 → 允许自动浇水的时间。

- “限制自动浇水时段”默认打开。
- 分别设置“早间开始/结束”和“晚间开始/结束”，保存后使用原有版本化 CONFIG_SYNC 配置接口。
- “使用手机当前时区”把 iPhone 当前 UTC 偏移保存到设备，后续即使手机离线，设备也按此偏移自行执行。
- 如果设备所在地切换夏令时，需要在切换后重新保存偏移值：固件不内置全球 IANA 时区/DST 规则。
- UI 显示当前已保存的两个时段与 UTC 偏移；配置仍使用原有版本号和状态确认机制。

## 安全与断网

- 开机首次联网需要成功通过 SNTP 获取可靠时间，否则不会自动浇水，避免设备时钟从 1970 年开始时误在中午启动。
- 已成功同步时即使 WSS 或 Wi-Fi 短暂断开，也可以在 **72 小时内**依据单片机持续计时按时段自动控制。超过 72 小时仍未再次校时则暂停自动浇水。
- 在禁止时段，湿度判断仍更新请求状态，但不能启动自动泵；以串口日志的 `pump=ON/OFF` 判断实际水泵状态。
- 时段配置写入独立 NVS `smartsoil/schedule`，与旧版 `smartsoil/binding` 分离；更新配置时同一 NVS 事务提交，保留旧绑定结构和 CRC，不清除 Wi-Fi、设备 ID、配对及阈值校准。
- 旧设备升级新固件后，如 NVS 中没有时间段字段则使用安全默认值；旧服务端配置不包含字段时固件同样使用安全默认。
- 时段 NVS 损坏时保持网络连接以允许修复，但禁用自动启动。

## 接口变更

`PATCH /soil/api/v1/devices/{id}/config` 的 `changes` 新增 `wateringSchedule` 对象，服务端和固件校验数值范围：

```json
{
  "expectedVersion": 3,
  "commandId": "unique-command-id",
  "changes": {
    "wateringSchedule": {
      "enabled": true,
      "utcOffsetMinutes": 480,
      "morningStartMinute": 360,
      "morningEndMinute": 600,
      "eveningStartMinute": 1020,
      "eveningEndMinute": 1260
    }
  }
}
```

字段：`enabled` 表示是否启用自动浇水时段限制；`utcOffsetMinutes` 是设备当地相对 UTC 的固定分钟偏移，范围 -720～840；其他字段为当地 00:00 起的分钟，范围 0～1439；每段起止时间不能相同，支持起始晚于结束（跨午夜）。`wateringSchedule` 独立于 `autoMode`（自动养护总开关）。

固件回复 `CONFIG_REPORT` 的 `wateringSchedule`，`STATE_REPORT.properties.wateringTimeAllowed` 表示当前时段是否开放（也需要已同步时间）。旧服务端尚未升级时，先升级服务端再使用新版 iPhone，避免不认识新字段。

## 部署命令（Mac → Linux Server → ESP8266 → iPhone）

从 Mac 的 esp32-smart-soil 根目录运行；SSH 登录名、后端监听端口、串口需按实际环境核对。不要重新生成已有设备私钥或配对二维码。

### 1. Mac 更新主分支

~~~bash
git switch main
git pull --ff-only origin main
git status -sb
~~~

### 2. Linux 备份 SQLite，检查服务监听

Mac：

~~~bash
ssh root@106.13.14.199
~~~

登录后在 Linux 执行：

~~~bash
sudo systemctl status smart-home --no-pager
sudo grep -E '^(SMART_HOME_ADDR|SMART_HOME_DB|SMART_HOME_PUBLIC_URL)=' /etc/smart-home/server.env

# 按实际 SMART_HOME_DB 路径调整数据库文件；SQLite 在线备份
sudo install -d -m 700 /root/smart-home-backups
sudo sqlite3 /var/lib/smart-home/smart-home.sqlite3 \
  ".backup '/root/smart-home-backups/smart-home-$(date +%Y%m%d-%H%M%S).sqlite3'"

exit
~~~

若没有 sqlite3 CLI，请先安装；不要直接复制正在写入的 WAL 文件。保留现有 enrollment.json、server.env 和数据库。

### 3. Mac 测试、部署 Go Server

~~~bash
(cd server && go test ./...)

# SMART_HOME_ADDR=127.0.0.1:8766 时：
bash server/scripts/deploy.sh \
  --health-url http://127.0.0.1:8766/healthz \
  root@106.13.14.199

# 若实际后端为 8767，改用：
# bash server/scripts/deploy.sh \
#   --health-url http://127.0.0.1:8767/healthz \
#   root@106.13.14.199

curl -fsS https://106.13.14.199/soil/healthz
ssh root@106.13.14.199 'sudo systemctl status smart-home --no-pager'
ssh root@106.13.14.199 'sudo journalctl -u smart-home -n 50 --no-pager'
~~~

日常部署不要附加 --caddy-ip，避免重新调整原有共享 443 的 Caddy 路由。

### 4. Mac 备份 ESP8266 Flash，断开水泵供电后烧录

~~~bash
ls /dev/cu.usbserial*
bash smart-soil/scripts/sdk-build.sh debug backup /dev/cu.usbserial-110
bash smart-soil/scripts/test-firmware-host.sh
bash smart-soil/scripts/sdk-build.sh debug
bash smart-soil/scripts/sdk-build.sh debug flash /dev/cu.usbserial-110
bash smart-soil/scripts/sdk-build.sh debug monitor /dev/cu.usbserial-110
~~~

预期固件版本 2.2.0-watering-hours；串口应出现 Cloud TLS CA and identity OK、Cloud WSS connected。禁止 erase / 擦除 Flash；备份包含私钥，不得提交仓库。若缺少原私有头文件，请从原设备的私有配置备份恢复，不得重新生成绑定身份。

### 5. Mac 安装 iPhone

~~~bash
(cd iphone && swift test)
bash iphone/install.sh --list
bash iphone/install.sh -P
~~~

手机操作：家庭 → 设备详情 → 自动养护 → 编辑养护设置，修改早晚时间、按需点击「使用手机当前时区」，保存后刷新设备状态，确认实际设备配置版本已应用。

### 6. 断开水泵供电进行功能验收

- 正午即使湿度低也不能启动自动泵；早晚窗口内同时满足湿度、传感器及冷却条件才允许自动浇水。
- 自动泵运行到禁止时间边界必须停止；手动控制仍遵循原冷却/最长运行时长安全保护。
- 验证跨午夜（例如 22:00–02:00）、重启无校时、Wi-Fi 中断、恢复联网等行为。
- 检查设备 CONFIG_REPORT 中的 wateringSchedule、STATE_REPORT.properties.wateringTimeAllowed 以及配置版本；不能只凭服务器 HTTP 202 推断硬件已经应用。
- 保留原设备 ID、配对、Wi-Fi、校准与 TLS CA 信任信息，确认无误后才连接真实水泵。

**旧固件不具备本地禁止正午浇水能力，须先完成 ESP8266 升级。**
