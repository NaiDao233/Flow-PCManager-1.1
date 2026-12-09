# Wireless P2P WiFiCx（主力无线网卡 P2P 规范化与 BLE 自动回退代理）

本目录包含 **流光 · FLOW 1.1** 在多品牌无线网卡环境中实际生效的**主力无线兼容层**（C++17，静态 CRT `/MT`，应用本地 `RealtekWiFi.dll` 代理），用于解决 Windows 11 WiFiCx 架构无线网卡在多屏协同与华为分享中的 SoftAP 匹配失败、非白名单厂商阻塞以及部分蓝牙驱动多实例 BLE 广播失败问题。

---

## 一、问题背景与核心机制

### 1. WiFiCx 驱动模型导致的 SoftAP 匹配断链
传统 NDIS 驱动创建 Wi-Fi Direct 热点时，虚拟网卡描述固定包含 `"Microsoft Wi-Fi Direct Virtual Adapter"`；而 Windows 11 现代 **WiFiCx** 驱动（Intel BE200/BE211/BE213/AX 系列、Qualcomm FastConnect 6900/7800、MediaTek MT7922/MT7925/RZ616、Realtek 8852BE-VT 等）生成的虚拟端口描述与主网卡同名（仅带 `#2` / `#3` 后缀）。当连接服务按硬编码描述匹配 `192.168.137.1` SoftAP 时，会在适配器枚举阶段直接失败。

### 2. 三段式适配器规范化决策树（`normalize.h`）
`proxy_wifi.cpp` 在全序数转发官方 `RealtekWiFi_orig.dll` 的同时，在 `IPHLPAPI.DLL!GetAdaptersInfo` 返回后执行纯内存规范化（不修改驱动与注册表）：

```mermaid
flowchart TD
    A["GetAdaptersInfo() 返回链表"] --> B{"已存在原生 Microsoft Wi-Fi Direct\nVirtual Adapter?"}
    B -->|是| C["kNativePresent: 零干预直接放行"]
    B -->|否| D{"存在 Type=71 (802.11) 且\nIP == EapolKeyIpAddress (192.168.137.1)?"}
    D -->|是| E["kNormalizedByIp: 内存改写 Description 为\nMicrosoft Wi-Fi Direct Virtual Adapter #9"]
    D -->|否| F{"存在 LAA MAC (Address[0] & 0x02)\n且有同前缀兄弟网卡或 192.168.137/173 网段?"}
    F -->|是| G["kNormalizedByLaa: 预就绪阶段规范化虚拟端口"]
    F -->|否| H["kNone: 保持原样"]
```

- **防误伤保障**：仅处理 `Type == 71 (IF_TYPE_IEEE80211)` 接口，自动跳过 VPN/TUN/以太网适配器；对本身拥有原生 WFD 虚拟网卡的设备（如部分 AX210）保持 `kNativePresent` 零干预。

### 3. Intel / Qualcomm BLE 广播自动回退（`intel_ble_fallback.h`）
- **精确 ABI 契约**：`HwBleAdvParam`（`advData +0x00`、`advLen +0x08`、`scanRspData +0x10`、`scanRspLen +0x18`、`minInterval +0x28`、`maxInterval +0x2C`；对象 `this + 0x208` 为 `instanceId` 1..5）。
- **原生优先、失败兜底**：始终先调用原厂 BLE 广播逻辑；仅当原生返回错误（例如 `ret=1238`）时，通过 `ParseLtv()` 解析 AD Type `0xFF`（Manufacturer Data）与 Service Data，在 **28 字节 Legacy 载荷预算**（`kMaxLegacyPayloadBytes = 28`）内组装 WinRT `BluetoothLEAdvertisementPublisher` 进行发布，避免耗尽 BE211 HCI 广播槽位。
- **跨组件联动**：触发回退时自动写入 `C:\ProgramData\HwPcMod\share-channel\runtime-ble-fallback.flag`，通知维护中心与 `wtsapi32.dll` 按需启用星河互联分享通道。

---

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `proxy_wifi.cpp` | 代理 DLL 入口、模式配置（`auto`/`compat`/`lab`）、2 MB 日志滚动与 IAT 钩子 |
| `normalize.h` | 三段式 WiFiCx 虚拟端口识别与规范化（无状态纯头文件，便于独立单测） |
| `intel_ble_fallback.h` | LTV 解析、28 字节 Legacy 载荷打包与 WinRT BLE Publisher 自动回退 |
| `bth_multi_adv_fd54.h` | 蓝牙扩展多广播结构封装 |
| `exports_forward.h` / `RealtekWiFi.def` | 全序数转发至 `RealtekWiFi_orig.dll` |
| `HwPcModSilentRun.cs` | 静默执行辅助工具源码 |
| `test_proxy.cpp` | 多品牌模拟网卡（BE200/BE213/FC6900/MT7925/aTrust）单测与序数转发验证 |
| `build.cmd` | VS 2022 x64 自动编译并运行单元测试 |

---

## 三、日志路径与实机运行样本

运行日志位于 `C:\ProgramData\HwPcMod\p2p\proxy.log`（超过 2 MB 自动轮转 `.1` / `.2`；相同 `(tag|origDesc|mac|ip|idx)` 自动去重，防刷屏）：

```text
[2026-12-08 19:12:03.412] [wificx-p2p] universal WiFiCx GetAdaptersInfo IAT hook installed: mode=auto orig=00007FFF...
[2026-12-08 19:12:03.415] [wificx-p2p] Intel BLE adv vtable auto-fallback hook installed (native-first, WinRT on error)
[2026-12-08 19:12:03.416] [wificx-p2p] Qualcomm BLE adv vtable auto-fallback hook installed (native -> 0xFD54 -> WinRT)
[2026-12-08 19:12:18.104] [wificx-p2p] normalize[ip]: orig="Intel(R) Wi-Fi 7 BE211 320MHz #2" mac=XX-XX-XX-XX-XX-XX ip=192.168.137.1 idx=14 mode=auto -> Microsoft Wi-Fi Direct Virtual Adapter #9
[ble-log] intel-ble-fallback: native SendAdvertise failed (ret=1238, instance=5); switching to Windows WinRT BLE publisher
[ble-log] intel-ble-fallback: WinRT publish OK instance=5 mfr=1 svc=0 bytes=14 status=0
```

---

## 四、编译与单元测试

需要 Visual Studio 2022（Desktop C++ 工作负载）。若执行完整导出序数转发测试，需本机存在原厂 `C:\Program Files\Huawei\PCManager\RealtekWiFi.dll`：

```cmd
cmd /c src\wireless-p2p-wificx\build.cmd
```

单元测试通过样本：
```text
PASS: BE200 active SoftAP matched by IP
PASS: BE200 aTrust VPN (Type!=71) untouched
PASS: BE200 STA adapter untouched
PASS: Qualcomm FC6900 2.0.0.1229 matched by IP
PASS: MediaTek MT7925 WFD GO normalized
PASS: BE213 pre-IP fallback matched LAA virtual port
```
