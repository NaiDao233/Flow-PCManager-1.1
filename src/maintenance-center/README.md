# Maintenance Center（流光维护中心）

本目录包含 **流光 · FLOW 1.1** 的原生瞬启 Fluent WPF 维护中心源码（C# / .NET Framework 4.8，零第三方外部依赖，编译产物约 60 KB），用于日常状态巡检、无线模式治理、华为分享双通道切换与一键排障。

## 一、核心模块与交互逻辑（`Program.cs`）

- **异步状态总览（`HealthData`）**：后台异步采集电脑管家安装完整性、3 项核心协同服务运行状态（`HiConnectivityService`、`HwDistributedMainService`、`HwPCCoreService`）、无线网卡/蓝牙型号、脱敏序列号、防火墙放行规则数量以及第三方虚拟屏驱动冲突状态，绝不阻塞 UI 线程。
- **华为分享双通道治理**：支持在 `auto`（原生优先、BLE 失败自动切换星河互联）、`native`（纯原生）、`compat`（强制星河互联）之间一键切换，实时读写 `C:\ProgramData\HwPcMod\share-channel\mode.cfg`。
- **无线与兼容开关管理**：
  - 切换 WiFiCx P2P 模式（`auto` / `native` / `compat`）与实验性 BLE 模式；
  - 实时控制 `tablet-gpu\disabled.flag`、`net-guard\no-lan-ip.flag`、`cursor-fix\disabled.flag` 排障开关；
  - 联动 `src/deployment-scripts/diagnostics-perf` 脚本一键生成桌面诊断包、清理僵尸 `192.168.137.1` SoftAP、优化流畅度或安全卸载还原。

## 二、文件清单

- `Program.cs`：五页签 WPF 界面（状态总览 / 协同与分享 / 流畅优化 / 诊断排障 / 高级与关于）及异步任务调度
- `app.manifest`：`requireAdministrator` UAC 与 PerMonitorV2 DPI 感知清单
- `build.cmd`：自动探测 VS 2022 Roslyn `csc.exe` 或系统 `.NET Framework 4.8 csc.exe` 一键编译

## 三、编译方式

```cmd
cmd /c src\maintenance-center\build.cmd
```

输出：`src\maintenance-center\build\HwPcModMaintenance.exe`。
