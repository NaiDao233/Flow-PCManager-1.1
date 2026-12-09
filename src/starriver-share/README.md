# StarRiver Share（星河互联 · 华为分享局域网兼容通道）

本目录包含 **流光 · FLOW 1.1** 的自研局域网华为分享兼容通道完整源码（C# / `.NET 8`）。当非瑞昱或受限网卡无法完成原生 P2P 华为分享发现，或跨 HarmonyOS 5/6/7 出现原生握手异常时，提供与原生通道并存、零硬件白名单、支持多通道高速互传的局域网兜底实现。

> 部署脚本与计划任务配置位于 [`src/deployment-scripts/wireless-tools/share-compat`](../deployment-scripts/wireless-tools/share-compat)。

---

## 一、协议与引擎核心实现

### 1. OpenHarmony NStackX CoAP 局域网发现（`HwShareX.Core/CoapDiscovery.cs`）
- **定向子网广播**：绑定 `UDP 0.0.0.0:5684`，每 **900 ms** 通过 `NetworkFilter.cs` 枚举活跃物理局域网子网并发送定向广播（保证报文 `wlanIp == localIp`），自动剔除 `192.168.137.1` SoftAP、VPN/TUN/VM 虚拟适配器与本机自反射广播。
- **CoAP 报文构造**：严格遵循 RFC 7252 构造 `Ver=1, Type=NON/CON, Code=0.02 POST`、`Uri-Path: device_discover`、`Content-Format: 50 (application/json)` + `0xFF` 载荷分隔符；宣告 `DeviceTypePc = 12`、`LocalCapabilityBits = 455`（含 `ShareCapabilityBit = 256`）与多通道能力；对端节点超过 **6.0 秒**未续期自动过期下线。

### 2. 多通道高速传输引擎（`HwShareX.Core/StarRiverEngine.cs` & `MultiChannelTransfer.cs`）
- 兼容 HarmonyOS 5/6/7 与 iPad StarRiver（`TCP 5684 + DFile`）双向文件、文件夹层级与剪贴板文本传输。
- **`BufferedTcpChannel` 零异常轮询**：开启 `TcpClient.NoDelay = true`，采用 `Socket.Poll()` 替代 `NetworkStream.ReadAsync(ct)` 超时取消，彻底避免 .NET 取消异步流读取导致底层 Socket 进入不可用状态。
- **吞吐与隔离表现**：实机 4 通道回环吞吐可达 **192 MB/s**；在运行 `singbox_tun` / Clash 等虚拟网卡环境下仍保持物理局域网直连隔离。

### 3. 后台守护、交互界面与双通道状态机（`HwStarRiverWorker/`）
- **`Program.cs`**：支持 `--daemon`（后台常驻）、`--send-ui`（拉起发送窗）、`--stop`（优雅退出）与 `--selftest`（构建/运维自检，`exit=0`）。
- **`SendWindow.cs` & `NativeToast.cs`**：原生 Win32 GDI ClearType 1:1 官方风格发送窗口与接收弹窗，与控制中心 `HwshareSwitchValue` 双向联动。
- **双通道路由契约（`C:\ProgramData\HwPcMod\share-channel\mode.cfg`）**：
  - `auto`（默认）：原生通道优先、星河互联零端口待机；仅在检测到 `runtime-ble-fallback.flag` 或 `no-native-radio.flag` 时自动接管。
  - `native`：强制仅走原厂华为分享。
  - `compat`：强制启用星河互联局域网通道。

---

## 二、工程结构

| 目录 / 文件 | 职责说明 |
| :--- | :--- |
| `HwShareX.Core/` | 核心库：`CoapDiscovery.cs`、`StarRiverDiscovery.cs`、`StarRiverCrypto.cs`、`StarRiverEngine.cs`、`MultiChannelTransfer.cs`、`LanWebDropServer.cs`、`NetworkFilter.cs`、`QrCodeGenerator.cs`、`TrustStore.cs`、`WireProtocol.cs` |
| `HwStarRiverWorker/` | 后台常驻守护进程、1:1 发送窗（`SendWindow.cs`）与接收通知（`NativeToast.cs`） |
| `HwShareX.App/` | 独立 WPF 桌面交互端 |
| `HwShareX.Cli/` | 命令行调试与自测工具 |
| `Directory.Build.props` | 设置 `<EnableSourceControlManagerQueries>false</EnableSourceControlManagerQueries>`，解决 .NET 8 SDK SourceLink 不支持 Git SHA-256 对象格式仓库导致编译失败的问题 |
| `放行5684防火墙.cmd` | 放行 UDP/TCP 5684 入站/出站规则的辅助脚本 |

---

## 三、本地编译与自检

需要 **.NET 8 SDK**：

```powershell
dotnet build src\starriver-share\HwStarRiverWorker\HwStarRiverWorker.csproj -c Release
```

---

## 四、第三方许可边界

部分局域网互操作协议参考开源项目 [SoulLinkIly/HiShare](https://github.com/SoulLinkIly/HiShare)（Copyright (c) 2026 LCH，**PolyForm Noncommercial License 1.0.0**），仅限个人非商业学习研究，详见仓库根目录 [`THIRD_PARTY_NOTICES.md`](../../THIRD_PARTY_NOTICES.md)。
