# Maintenance Center（流光维护中心）

本目录包含 **流光 · FLOW 1.1** 的一站式桌面维护与排障工具源码（C# / WPF / .NET Framework 4.8），用于日常健康巡检、无线修复、华为分享双通道切换与安全还原。

## 核心功能

- **状态总览与健康巡检**：检测电脑管家服务、多屏协同链路、无线网卡 P2P/BLE 能力与核心组件状态
- **一键桌面诊断包**：联动 `src/deployment-scripts/diagnostics-perf` 采集日志与环境摘要，便于精准排障
- **协同与华为分享切换**：在原生华为分享与「星河互联」局域网兼容通道之间一键切换
- **流畅度与网络维护**：重置异常 `192.168.137.1` SoftAP、性能调优与一键安全卸载/还原

## 文件说明

- `Program.cs`：WPF 维护中心主程序与界面逻辑
- `app.manifest`：管理员权限与 DPI 感知清单
- `build.cmd`：自动探测 VS 2022 Roslyn `csc.exe` 或系统 `.NET Framework 4.8 csc.exe` 一键编译

## 编译方式

```cmd
cmd /c src\maintenance-center\build.cmd
```

输出：`src\maintenance-center\build\HwPcModMaintenance.exe`。
