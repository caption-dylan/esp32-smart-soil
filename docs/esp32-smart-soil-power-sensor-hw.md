# P6 传感器及硬件节能核查（待实机确认）

日期：2027-01-01 | 对应需求：[esp32-smart-soil-power-optimization.md](esp32-smart-soil-power-optimization.md) 第 5 节

## 1. 当前硬件与代码基线

| 项 | 已知事实 | 来源 |
|---|---|---|
| MCU / 板卡 | ESP8266 NodeMCU V2，4 MB Flash，RTOS SDK v3.4 | `docs/ESP8266_SDK_34.md:3` |
| 土壤湿度采集 | A0 ADC，0–1023，8 次平均，`ADC_READ_TOUT_MODE`，`clk_div=8` | `smart-soil/lib/adc/adc.c`、`smart-soil/include/config.h` |
| 水泵 | GPIO5 IA / GPIO4 IB，默认关闭；无水流传感器 | `smart-soil/include/config.h`、`docs/DEV_HANDOFF.md:26` |
| 物理复位 | GPIO0 FLASH，运行时长按 5 s 后释放清除本地凭证 | `smart-soil/src/main.c` |
| 传感器供电 | 文档未说明独立供电控制、工作电流、上电稳定时间或 ADC 前端限压 | 仓库现有文档均无记录 |

结论：**当前没有可安全复用的传感器负载开关 GPIO，也没有传感器工作电流、稳定时间和 ADC 反向供电数据**。按 P6 约束「不得默认由 GPIO 直接驱动未知负载」，本次不启用任何 GPIO 供电切换代码；按需供电须先完成第 2 节实测，再确定硬件与引脚。

## 2. 启用按需供电前的硬件确认项

1. 确认土壤湿度传感器模块型号、供电电压（3.3 V / 5 V）、峰值与平均工作电流；核对 NodeMCU 板载稳压器与 USB 供电余量。
2. 确认 ESP8266 A0 输入上限（1.0 V 满量程；NodeMCU 板上分压电阻的实际分压比）以及传感器输出在 VCC 关闭时是否会经信号线反向给 ADC 供电。
3. 测量传感器上电至读数稳定所需时间 `t_stable`，并在 `t_stable` 后验证 8 次 ADC 采样方差与常供电读数一致。
4. 选择高边 P 沟道 MOSFET 或专用负载开关（不得由 GPIO 直接给传感器供电）：栅极串阻、必要时下拉、关断漏电、导通压降满足传感器最低工作电压；确认所选 GPIO 在上电/复位/OTA 期间为安全电平（避开 strapping 引脚 GPIO0/2/15 与已占用的 GPIO4/5）。
5. 断开水泵供电，验证 GPIO 开关失效、ADC 读失败时 `soil_control` 按既有规则停泵且输出保持安全。

## 3. 通过硬件确认后的实现方案（尚未实施）

- 仅新增受编译开关保护的传感器电源控制（例如 `SOIL_SENSOR_SWITCH_GPIO` + 高边开关 + `SOIL_SENSOR_STABLE_MS`），默认不定义，避免驱动未知负载。
- 采样时序：上电 → 等待 `t_stable` → `soil_adc_read()`（8 次平均）→ 断电；浇水期间保持传感器供电与原有 200 ms 采样频率，仅在健康空闲（smart 5 s / super 30 s）使用按需供电。
- 异常路径：上电、稳定等待或 ADC 读取任一失败时视为传感器异常，由 `soil_control_sample(..., false, ...)` 按原有安全规则立即停泵并恢复 50 ms 快速检查；无论成败都把负载开关置于关断或预设安全态。
- 验收：相同供电、Wi-Fi 信号和传感器下测量三种模式平均电流与峰值，并验证断电时 ADC 不反向供电、读数稳定、异常停泵无回归。

## 4. 其他 hardware 项

- 开发板电源 LED、LDO 静态电流、电池电压检测与低电量策略：按需求列为后续可选硬件需求，不在 P4/P5/P6 提交内。
- Light Sleep 兼容性研究（不默认启用）：SDK v3.4 `components/esp8266/source/esp_sleep.c` 默认 `ESP_CPU_WAIT`，`CONFIG_PM_ENABLE` 未设置时 `esp_pm_configure()` 返回 `ESP_ERR_NOT_SUPPORTED`；`esp_sleep_start()` 在空闲钩子里调用，但在线 Wi-Fi/TLS 连接、SNTP/控制计时与唤醒可靠性尚未实机验证。启用前需单独评估，不随本阶段默认开启。
- 当前 P6 状态：**硬件核查与设计完成，负载开关实施待硬件确认与实机测量，不声称电流/续航达标**。
