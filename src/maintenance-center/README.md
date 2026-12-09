# Maintenance Center（流光维护中心）

本目录包含 **流光 · FLOW 1.1** 的原生瞬启 Fluent WPF 维护中心源码（C# / `.NET Framework 4.8`，版本 `1.1.10.0`，零第三方外部依赖，编译体积约 **60 KB**）。用于统一收口设备健康巡检、多品牌无线模式治理、华为分享双通道切换、流畅度调优与一键排障诊断。

> 维护中心调用的后台运维与诊断脚本位于 [`src/deployment-scripts/diagnostics-perf`](../deployment-scripts/diagnostics-perf) 与 [`src/deployment-scripts/wireless-tools`](../deployment-scripts/wireless-tools)。

---

## 一、架构设计与五页签功能矩阵（`Program.cs`）

```mermaid
flowchart LR
    UI["HwPcModMaintenance.exe\n(WPF + UAC + PerMonitorV2 DPI)"] --> Async["后台异步巡检 Task\n填充 HealthData 快照"]
    Async --> Svc["ServiceController\nHiConnectivity / HwDistributedMain / HwPCCore"]
    Async --> WMI["WMI / NetworkInterface\n无线网卡 / 蓝牙 / 虚拟屏驱动冲突"]
    Async --> Cfg["ProgramData\\HwPcMod\\\nshare-channel/mode.cfg · ble-mode.json · *.flag"]
    UI --> Scripts["按需调用 PowerShell 运维脚本\n诊断包采集 / P2P 修复 / 流畅度优化 / 安全卸载"]
```

| 导航页签 | 控件标识 | 核心能力 |
| :--- | :--- | :--- |
| **状态总览** | `NavOverview` | 展示 `HealthData` 全量快照：管家安装完整性、3 项核心服务状态、无线/蓝牙硬件、脱敏序列号、防火墙放行规则数、第三方虚拟屏冲突检测与日志占用 |
| **协同与分享** | `NavShare` | 华为分享双通道热切换（`auto` / `native` / `compat`，读写 `share-channel\mode.cfg`）、WiFiCx P2P 模式切换与僵尸 SoftAP 修复 |
| **流畅优化** | `NavPerf` | 开关平板独显兼容（`tablet-gpu\disabled.flag`）、物理 LAN IP 解析（`net-guard\no-lan-ip.flag`）、光标瞬移修复（`cursor-fix\disabled.flag`）与后台性能优化 |
| **诊断排障** | `NavDiag` | 一键生成桌面诊断包、开关持续诊断监听与清理运行日志 |
| **高级与关于** | `NavAdv` | 展示产品版本、维护目录、完整免责声明/使用须知与安全卸载入口 |

---

## 二、`HealthData` 核心巡检字段

维护中心在后台线程异步填充 `HealthData` 后切回主线程刷新 UI，确保界面瞬启不卡顿：
- **基础健康**：`PcmInstalled`、`SvcRunning` / `SvcTotal = 3`、`MaskedSn`、`FirewallCount`、`LogSizeText`
- **无线与驱动冲突**：`NicText`、`BtText`、`VddText` / `HasVddConflict`、`P2pMode`、`BleMode`
- **分享与兼容开关状态**：`ShareConfigured` / `ShareEffective` / `ShareReason`、`GpuBypassOn`、`CursorFixOn`、`NoLanIp`、`ContDiagOn`、`PerfOptOn`

---

## 三、文件清单与本地编译

| 文件 | 职责说明 |
| :--- | :--- |
| `Program.cs` | 维护中心单文件完整源码（内嵌 XAML 界面、异步巡检与脚本调度逻辑） |
| `app.manifest` | `requireAdministrator` UAC 提权与高 DPI 感知清单 |
| `build.cmd` | 自动探测 VS 2022 Roslyn `csc.exe` 或系统 `.NET Framework 4.8 csc.exe`，内嵌 `assets/Flow.ico` 与 `FlowBrand.png` 一键编译 |

```cmd
cmd /c src\maintenance-center\build.cmd
```

输出产物：`src\maintenance-center\build\HwPcModMaintenance.exe`。
