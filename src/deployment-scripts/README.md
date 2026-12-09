# Deployment Scripts（全链路部署、编排与运维脚本集）

本目录包含 **流光 · FLOW 1.1** 的全部 **PowerShell 5.1** 编排与运维脚本，零第三方模块依赖。所有写入系统目录的操作均采用事务式备份、安装后哈希校验与异常自动回滚机制。

## 子目录架构

| 子目录 | 定位与核心职责 |
| :--- | :--- |
| [`installer/`](installer) | 主安装/卸载引擎（`Install-V2.ps1`、`Run-Install-V2.ps1`、`Uninstall-V2.ps1`、`Preflight-Check.ps1`）与安装前置兼容脚本（`compat/`） |
| [`mods-orchestration/`](mods-orchestration) | 声明式组件编排中心（`Install.ps1`、`Uninstall.ps1`、`installer-manifest.json`、`post-install-expectations.json`）及 20+ 原子增强组件 |
| [`identity-collab/`](identity-collab) | 硬件身份统一、投屏崩溃修复（`hwmirror-fix`）、Intel `MurocApi` 补齐与平板 GPU 代理独立脚本 |
| [`diagnostics-perf/`](diagnostics-perf) | 一键桌面诊断包采集、无线能力探测、休眠唤醒僵尸 SoftAP 自愈守护（`Reconnect-Guard.ps1`）与流畅度调优 |
| [`wireless-tools/`](wireless-tools) | WiFiCx P2P 模式切换与一键修复（`p2p/`）、星河互联分享通道安装（`share-compat/`）与实验性 BLE 抓包工具（`ble-mode/`） |

> 注：本目录仅包含编排脚本与元数据清单，不包含华为官方安装包或第三方闭源二进制文件。
