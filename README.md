# Smart Home 智能家居

统一管理多种智能设备，共用 Go 服务端及 iPhone/iPad 客户端。

**开发、编译、烧录、真机安装、远程部署和测试命令统一见 [常用命令手册](COMMANDS.md)。**

**ESP8266 TLS 可信 CA、IP 地址校验、时间同步及证书更新见 [TLS 信任与迁移说明](docs/TLS_TRUST.md)。**

**ESP8266 双分区 Wi-Fi OTA、独立固件服务器及首次迁移见 [SDK OTA 使用说明](docs/ESP8266_SDK_34.md)。**

**自动化规则、定时场景、执行日志及安全限制见 [自动化使用与接口说明](docs/AUTOMATION.md)。**

| 目录 | 用途 |
| --- | --- |
| [smart-soil/](smart-soil/) | ESP8266 智能土壤固件、SDK 脚本、凭证工具和主机测试 |
| [server/](server/) | 通用 Go REST/WSS 服务、SQLite 和部署 |
| [iphone/](iphone/) | 通用 SwiftUI 客户端 |
| [docs/](docs/) 与 [protocol/](protocol/) | 公共文档和通信协议 |
| [smart-soil/protocol/](smart-soil/protocol/) | 智能土壤专属能力、指令、状态、配置及硬件集成 |

未来设备固件使用独立的同级目录。设备专属构建产物与私有凭证应保留在对应设备目录中，不应放入公共服务端或客户端源码，也不得提交 Git。

目录调整本身不需要重新烧录或擦除已正常运行的设备。详细操作及安全要求见 [常用命令手册](COMMANDS.md) 和 [SDK 使用说明](docs/ESP8266_SDK_34.md)。
