#ifndef APP_CONFIG_H
#define APP_CONFIG_H

/* ADC 配置 */
#define SMART_SOIL_FIRMWARE_VERSION "2.6.0"

#define SOIL_SAMPLE_COUNT       8U
#define SOIL_ADC_MAX         1023U
#define SOIL_INTERVAL_MS      200U

/* 土壤湿度标定 */
#define SOIL_DRY_RAW          712U
#define SOIL_WET_RAW          294U

/* 水泵控制阈值 */
#define SOIL_PUMP_THRESHOLD   500U

/* 水泵控制引脚 */
#define PUMP_IA_PIN             5U
#define PUMP_IB_PIN             4U

/* 水泵开关：0 禁用，1 启用 */
#define PUMP_ENABLED            1

/* SG90 舵机参数，暂时保留 */
#define SG90_PIN               14U
#define SG90_PERIOD_US      20000U
#define SG90_CENTER_US       1500U
#define SG90_MIN_US          1300U
#define SG90_MAX_US          1700U

#endif