# Wireless P2P WiFiCx（主力无线网卡 P2P 规范化与 BLE 自动回退代理）

本目录包含 **流光 · FLOW 1.1** 在多品牌无线网卡环境中实际生效的**主力无线兼容层**（C++17，应用本地 `RealtekWiFi.dll` 代理），用于解决 Windows 11 WiFiCx 架构无线网卡在多屏协同与华为分享中的 SoftAP 识别、非白名单厂商兼容及 BLE 广播回退问题。

## 一、核心技术原理

### 1. WiFiCx SoftAP 虚拟适配器三段式规范化（`normalize.h`）
在 Windows 11 现代 WiFiCx 驱动（Intel BE200/BE211/BE213/AX 系列、Qualcomm FastConnect 6900/7800、MediaTek MT7922/MT7925/RZ616、Realtek 8852BE-VT 等）下，系统创建的 Wi-Fi Direct 虚拟端口描述不再沿用传统的 `"Microsoft Wi-Fi Direct Virtual Adapter"` 前缀，导致连接服务无法匹配 `192.168.137.1` SoftAP 适配器。

`proxy_wifi.cpp` 在通过 `RealtekWiFi.def` / `exports_forward.h` 全序数安全转发至 `RealtekWiFi_orig.dll` 的基础上，在适配器列表返回后执行三段式处理：
- **原生优先放行（`kNativePresent`）**：若枚举结果中已存在原生 `"Microsoft Wi-Fi Direct Virtual Adapter"`，直接透明放行、零干预。
- **IP 精确匹配（`kNormalizedByIp`）**：筛选 `Type == 71 (IF_TYPE_IEEE80211)` 且携带 `WlanSvc\Parameters\EapolKeyIpAddress\LocalAddress`（通常为 `192.168.137.1`）的虚拟端口。
- **LAA 预就绪回退（`kNormalizedByLaa`）**：当虚拟端口刚拉起、IP 尚未分配时，结合本地管理 MAC（`Address[0] & 0x02 != 0`）、同基础描述前缀兄弟网卡或 `192.168.137.`/`192.168.173.` 网段识别目标虚拟端口，并在内存副本中将其描述规范化为 `"Microsoft Wi-Fi Direct Virtual Adapter #9"`；全流程严格跳过 VPN/TUN 等非 `802.11` 适配器。

### 2. BLE 广播原生优先与 WinRT 双层兜底（`intel_ble_fallback.h`）
- 针对部分 Intel/Qualcomm 蓝牙驱动在多实例广播时返回错误（如 `ret=1238`）导致手机搜不到电脑的问题，代理坚持**原生路径优先**。
- 仅当原生广播调用失败时，解析 LTV 格式的 `advData` 与 `scanRspData`（合并并严格控制在 28 字节 Legacy 载荷上限内，避免耗尽 BE211 广播槽位或干扰 GATT/SPP 认证），无缝切换至 Windows 原生 WinRT `BluetoothLEAdvertisementPublisher` 发布，并写入 `C:\ProgramData\HwPcMod\share-channel\runtime-ble-fallback.flag` 联动华为分享通道。

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `proxy_wifi.cpp` | 代理 DLL 入口、日志轮转（2 MB 滚动 `.1`/`.2`）、模式配置读取与适配器枚举处理 |
| `normalize.h` | 三段式 WiFiCx 虚拟端口识别与描述规范化纯头文件实现（可独立单测） |
| `intel_ble_fallback.h` | LTV 广告数据解析、28 字节 Legacy 合并策略与 WinRT BLE Publisher 自动回退 |
| `bth_multi_adv_fd54.h` | 蓝牙多广播扩展结构定义 |
| `exports_forward.h` / `RealtekWiFi.def` | 全序数转发声明与模块定义文件 |
| `HwPcModSilentRun.cs` | 静默启动辅助工具源码 |
| `test_proxy.cpp` | 多品牌网卡场景单元测试与序数转发验证程序 |
| `build.cmd` | VS 2022 x64 编译并自动执行单元测试 |

## 三、运行日志与单测样本

运行日志位于 `C:\ProgramData\HwPcMod\p2p\proxy.log`（重复状态自动去重，传入 `lab` 模式可开启详细日志）：

```text
[2026-12-08 19:12:03.412] [wificx-p2p] universal WiFiCx GetAdaptersInfo IAT hook installed: mode=auto orig=00007FFF...
[2026-12-08 19:12:03.415] [wificx-p2p] Intel BLE adv vtable auto-fallback hook installed (native-first, WinRT on error)
[2026-12-08 19:12:18.104] [wificx-p2p] normalize[ip]: orig="Intel(R) Wi-Fi 7 BE211 320MHz #2" mac=XX-XX-XX-XX-XX-XX ip=192.168.137.1 idx=14 mode=auto -> Microsoft Wi-Fi Direct Virtual Adapter #9
[ble-log] intel-ble-fallback: native SendAdvertise failed (ret=1238, instance=5); switching to Windows WinRT BLE publisher
[ble-log] intel-ble-fallback: WinRT publish OK instance=5 mfr=1 svc=0 bytes=14 status=0
```

## 四、编译与测试

需要 Visual Studio 2022（桌面 C++ 工作负载）。`build.cmd` 会编译 `RealtekWiFi.dll` 与 `test_proxy.exe`，并复制本机已安装的官方 `RealtekWiFi.dll` 为 `RealtekWiFi_orig.dll` 运行完整单测：

```cmd
cmd /c src\wireless-p2p-wificx\build.cmd
```

单元测试输出示例：
```text
PASS: BE200 active SoftAP matched by IP
PASS: BE200 aTrust VPN (Type!=71) untouched
PASS: BE200 STA adapter untouched
PASS: Qualcomm FC6900 2.0.0.1229 matched by IP
PASS: MediaTek MT7925 WFD GO normalized
PASS: BE213 pre-IP fallback matched LAA virtual port
```
