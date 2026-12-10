# 自动化系统：使用与接口说明

> 当前代码分支：main。适用范围：Go 服务端、iPhone/iPad 应用，以及通过通用设备能力协议接入的智能设备。

## 1. 当前功能

- 一个家庭内最多 128 条规则，规则可以启用、停用、编辑、删除。
- 触发器：状态从不满足变为满足（STATE）、指定时刻和星期（TIME）、固定间隔（INTERVAL）、手动场景（MANUAL）、可信客户端上报的事件（EVENT）。
- 可添加最多 12 个 AND 条件，以及最多 12 个动作。
- 动作：SET_PUMP、SET_PROPERTY、REQUEST_STATE、NOTIFY（当前是应用内执行记录，**不是系统推送**）。
- 支持 IANA 时区、跨午夜时间窗口、最短执行间隔、每日次数限制。
- 每个动作独立记录下发、确认、执行完成、超时或失败结果；执行记录保留 90 天。
- iPhone 端支持创建、编辑、启停、左滑删除、场景运行、下拉刷新与执行记录。
- 服务端独立运行，不依赖 iPhone 常驻后台；设备原有本地自动养护仍独立于服务端运行。

**目前尚未接通**天气服务、真实手机地理围栏、日出日落计算服务以及 APNs 推送。EVENT 只是认证后的事件接入接口：没有外部事件提供者时，这几类规则不会自行运行。勿把“事件规则创建成功”当成天气或定位功能已经上线。

## 2. 规则组成

「当触发器发生」→「检查所有条件和运行限制」→「执行每项动作」→「追踪原有设备命令的真实执行结果」。

### 土壤湿度条件触发

```json
{
  "name": "阳台缺水自动浇水",
  "enabled": true,
  "trigger": {
    "type": "STATE",
    "deviceId": "设备 ID",
    "key": "soilMoisture",
    "op": "<=",
    "value": 25
  },
  "conditions": [],
  "actions": [
    {
      "type": "SET_PUMP",
      "deviceId": "设备 ID",
      "params": { "enabled": true, "durationSeconds": 5 }
    }
  ],
  "cooldownSeconds": 600,
  "maxPerDay": 3,
  "window": { "from": "06:00", "to": "20:00" },
  "timezone": "Asia/Singapore"
}
```

STATE 为**边沿触发**：例如湿度从 30% 降至 24% 时触发，随后一直保持 24% 不重复启动。再次触发须先返回不满足状态后重新满足。

### 按星期定时

```json
{
  "name": "工作日晨间查看",
  "enabled": true,
  "trigger": { "type": "TIME", "at": "08:00", "weekdays": [1, 2, 3, 4, 5] },
  "conditions": [],
  "actions": [{ "type": "REQUEST_STATE", "deviceId": "设备 ID", "params": {} }],
  "cooldownSeconds": 60,
  "maxPerDay": 3,
  "timezone": "Asia/Singapore"
}
```

星期编号 0 表示周日，1～6 对应周一～周六；weekdays 为空表示每天。服务端每 5 秒检查一次，不补发已经错过的定时浇水。

### 固定间隔、手动与外部事件

- INTERVAL：`"trigger": {"type":"INTERVAL","intervalSeconds":21600}`（每 6 小时）。
- MANUAL：`"trigger": {"type":"MANUAL"}`；仅通过运行场景按钮或执行接口触发。
- EVENT：`"trigger": {"type":"EVENT","event":"weather.rain"}`。可接入 `weather.rain`、`weather.clear`、`geofence.arrive`、`geofence.leave`、`solar.sunrise`、`solar.sunset`，以及其他合法事件名。事件必须由用户授权的客户端调用上报接口。

### 条件和动作

条件对象：

```json
{"deviceId":"设备 ID","key":"soilMoisture","op":"<","value":30}
```

运算符：==、!=、>、>=、<、<=，布尔/字符串只支持 == 和 !=。可用状态取决于设备可读能力；土壤设备额外支持 online、soilMoisture、sensorHealthy、safetyLocked、pumpEnabled、autoMode、errorCode。

动作 SET_PROPERTY 示例：

```json
{"type":"SET_PROPERTY","deviceId":"设备 ID","params":{"key":"power","value":true}}
```

NOTIFY 示例（记录在应用内执行日志，不发送 APNs）：

```json
{"type":"NOTIFY","message":"传感器异常，请检查设备"}
```

## 3. 接口

所有自动化接口使用已有的 Bearer Token 身份认证和家庭权限验证，响应格式继承原有通用 API Envelope。

| 方法 | 接口 | 作用 |
|---|---|---|
| GET | /api/v1/homes/{homeId}/automations | 列出家庭规则 |
| POST | /api/v1/homes/{homeId}/automations | 创建规则 |
| PATCH | /api/v1/automations/{id} | 修改规则（支持部分字段） |
| DELETE | /api/v1/automations/{id} | 删除规则 |
| POST | /api/v1/automations/{id}/execute | 执行 MANUAL 场景 |
| GET | /api/v1/homes/{homeId}/automation-statistics?timezone=Asia%2FSingapore | 七日真实执行统计（按一次 executionId 去重） |
| GET | /api/v1/homes/{homeId}/automation-logs?limit=100 | 最近执行记录 |
| POST | /api/v1/homes/{homeId}/automation-events | 接收已认证的外部事件 |

上报外部事件的 JSON 请求体示例：`{"event":"weather.rain"}`。

日志状态包括 SENT、ACKNOWLEDGED、EXECUTING、SUCCESS、FAILED、TIMEOUT 和 SKIPPED。状态只有到设备确认执行结果才算 SUCCESS，发送指令只算 SENT。设备没有实体水流传感器，水泵成功状态不是实际出水量的证明。

### 自动化 Studio 2.0 七日统计

`GET /api/v1/homes/{homeId}/automation-statistics?timezone=Asia%2FSingapore` 返回：

- `lastSevenDays`：按所选时区统计今天及前六天的执行次数。
- `previousSevenDays`：再往前七天的执行次数，用于上周对比。
- `today`：今天执行次数。
- `successful`：近七天全部动作最终成功的执行次数。
- `daily`：七个 `{date: "YYYY-MM-DD", count: N}` 的日分桶。

一次自动化执行可能产生多条动作日志，统计按 `executionId` 去重；若任意动作失败、跳过或未完成，则不算成功。接口从家庭历史日志汇总，不受执行记录列表的分页数量影响。该数据属于 Go 服务端新接口，**升级 iPhone 前需要先重新部署对应服务端版本**。旧服务端没有此接口时，客户端展示统计不可用，而不是显示虚构值。

## 4. 安全与执行约束

1. 新增/编辑规则时核验家庭归属、可读/可写设备能力及动作参数。其他家庭的设备不能参与当前家庭的规则。
2. 水泵启动前检查云端连接、报告时效（45 秒）、传感器健康、安全锁定、水泵是否正在运行、配置版本同步以及是否存在未结束的水泵指令。
3. 自动水泵启动规则最短冷却 60 秒，未设置每日上限时自动限制为每天 3 次；固件仍独立限制单次时长、冷却与硬件安全。
4. 状态边沿触发和定时触发不重复执行；服务端停机期间错过的定时不会补发。
5. 解绑设备时自动停用引用该设备的规则，删除家庭时删除其自动化规则及日志。
6. 执行日志可追溯，但不应认为超时代表水泵已经停止；必须等待设备刷新状态确认。
7. 触发逻辑只运行在服务端。没有服务端连接时，只有固件本地自动养护仍可继续执行。
8. NOTIFY 当前只记录日志，尚无 iOS 后台系统通知；如需远程推送，必须另行部署经授权的通知渠道。

## 5. 部署与验证

升级 Go 服务端后，SQLite 自动创建 `automation_rules`、`automation_execution_logs` 两张表，无需手工迁移；保留原 `device_commands` 和 `device_configs`。不需要重新烧录智能土壤固件。

服务端：`cd server && go test ./...`。

客户端：`cd iphone && swift test`、`xcodegen generate`，再以 Xcode 或 `xcodebuild` 验证 iOS 构建。真机需要连接服务端才能实际创建及运行自动化规则。

测试重点：跨家庭访问拦截、定时去重、状态边沿、离线设备跳过、冷却/限额、命令状态回写以及 iPhone 页面交互。发布前仍需真实水泵断开电源进行端到端验收。
