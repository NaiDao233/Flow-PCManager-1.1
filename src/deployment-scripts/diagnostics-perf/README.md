# Diagnostics & Performance（诊断采集与休眠重连守护）

本目录包含 **流光 · FLOW 1.1** 的全维度排障采集、无线能力探测、流畅度调优与服务自愈守护脚本（PowerShell 5.1）。

## 一、核心脚本机制

### 1. `Reconnect-Guard.ps1`（服务自愈与僵尸 SoftAP 清理）
- 以 **5 秒**周期监控 `HiConnectivityService`、`HwDistributedMainService`、`HwPCCoreService`，服务异常停止时按序重启并受 **20 秒**冷却期保护。
- **休眠唤醒僵尸 SoftAP 检测**：通过单次轮询间的墙钟跃迁（`gap > 45s`）判断系统刚从睡眠/休眠唤醒；等待 4 秒网卡就绪后，若 `192.168.137.1` 存在且当前无活跃 `HwMirror` / `HwExScreen` 进程，判定为休眠残留的僵尸 SoftAP 并自动重启 `HiConnectivityService` 恢复可发现状态。
- **`installer.lock` 自动退避**：检测到 `C:\ProgramData\HwPcMod\installer.lock`（30 分钟内有效）时自动让出文件锁，绝不干扰安装或补丁替换。

### 2. 诊断与性能脚本
- `Collect-DesktopBundle.ps1` / `Collect-Diag.ps1`：一键采集系统环境、网卡/蓝牙属性、服务状态及各组件日志至桌面诊断包。
- `Get-WirelessCapability.ps1`：探测本机无线网卡驱动模型（WiFiCx / Native）、SoftAP 与 BLE 广播能力。
- `Optimize-PCManagerPerf.ps1`：优化电脑管家与多屏协同运行流畅度。
- `Install-LiveDiagWatcher.ps1` / `Live-Diag.ps1` / `Initialize-BetaDesktop.ps1` / `Update-BetaBundle.ps1`：测试期实时日志监听与诊断包同步工具。

## 二、运行日志案例（`C:\ProgramData\HwPcMod\reconnect-guard\reconnect-guard.log`）

```text
[2026-12-08 09:10:02] guard start (SYSTEM silent, wakeup + zombie-SoftAP enabled)
[2026-12-08 11:42:19] system resume detected (gap=312s); waiting 4s for Wi-Fi/BT settle
[2026-12-08 11:42:23] post-resume zombie 192.168.137.1 SoftAP detected (no HwMirror/HwExScreen); restarting HiConnectivityService
[2026-12-08 11:42:25] post-resume HiConnectivityService restart complete
```
