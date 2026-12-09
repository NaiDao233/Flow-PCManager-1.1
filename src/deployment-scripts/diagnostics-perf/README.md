# Diagnostics & Performance（诊断采集与流畅度运维脚本）

本目录包含 **流光 · FLOW 1.1** 的健康巡检、桌面诊断包采集、无线能力探测、休眠唤醒防断连与性能调优脚本（PowerShell 5.1）。

## 文件说明

- `Collect-DesktopBundle.ps1` / `Collect-Diag.ps1`：一键采集系统环境、网络拓扑、组件状态与日志，生成桌面诊断包用于精准排障
- `Get-WirelessCapability.ps1`：探测本机无线网卡型号、Wi-Fi Direct / SoftAP 与 BLE 广播能力
- `Reconnect-Guard.ps1`：休眠唤醒重连守护，自动清理异常残留的 `192.168.137.1` SoftAP，避免唤醒后协同卡死
- `Optimize-PCManagerPerf.ps1`：电脑管家与多屏协同运行流畅度优化脚本
- `Install-LiveDiagWatcher.ps1` / `Live-Diag.ps1`：实时诊断监听安装与运行脚本
- `Initialize-BetaDesktop.ps1` / `Update-BetaBundle.ps1`：测试期持续诊断目录初始化与诊断包更新工具
