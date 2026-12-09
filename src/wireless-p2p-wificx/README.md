# Wireless P2P WiFiCx（通用 WiFiCx P2P 虚拟网卡代理）

本目录包含 **流光 · FLOW 1.1** 的**主力无线网卡兼容层**（C++17 应用本地 `RealtekWiFi.dll` 代理），用于解决现代 Windows 11 WiFiCx 架构无线网卡（Intel BE200/BE211/BE213/AX 系列、Qualcomm FastConnect 6900/7800、MediaTek MT7922/MT7925/RZ616、Realtek 主流型号等）在多屏协同与华为分享中的 SoftAP 识别与非白名单厂商回退问题。

## 核心机制

- **全序数安全转发**：通过 `RealtekWiFi.def` 与 `exports_forward.h` 将官方导出序数完整转发至 `RealtekWiFi_orig.dll`，零修改官方签名二进制
- **WiFiCx SoftAP 规范化（`normalize.h`）**：在内存层面识别活跃的 `192.168.137.1` SoftAP 或 LAA 虚拟端口，仅在原生 `Microsoft Wi-Fi Direct Virtual Adapter` 缺失时规范化描述，对原生正常机型保持零干预，并自动跳过 VPN/虚拟网卡
- **Intel BLE 自动回退（`intel_ble_fallback.h`）**：优先走原厂原生路径，仅当原生 HCI 广播失败时自动无缝切换至 Windows WinRT BLE Publisher
- **独立单元测试（`test_proxy.cpp`）**：覆盖多品牌网卡场景、序数转发与 Intel BLE 原生优先/回退测试

## 文件说明

- `proxy_wifi.cpp`：代理 DLL 入口与适配器枚举拦截实现
- `normalize.h`：WiFiCx 虚拟端口识别与描述规范化逻辑
- `intel_ble_fallback.h` / `bth_multi_adv_fd54.h`：Intel BLE 广播回退与广播结构定义
- `exports_forward.h` / `RealtekWiFi.def`：导出表与原厂 DLL 转发声明
- `HwPcModSilentRun.cs`：静默执行辅助工具源码
- `test_proxy.cpp`：单元测试与导出序数转发验证程序
- `build.cmd`：VS 2022 x64 编译并自动运行单元测试

## 编译与测试

需要 Visual Studio 2022（桌面 C++ 工作负载）。若运行导出转发测试，需本机已安装电脑管家以提供原厂 `RealtekWiFi.dll`：

```cmd
cmd /c src\wireless-p2p-wificx\build.cmd
```

输出：`src\wireless-p2p-wificx\build\RealtekWiFi.dll`。
