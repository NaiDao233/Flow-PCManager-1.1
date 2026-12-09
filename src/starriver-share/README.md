# StarRiver Share（星河互联 · 华为分享局域网兼容通道）

本目录包含 **流光 · FLOW 1.1** 的局域网华为分享兼容通道源码（C# / .NET 8）。当非瑞昱或受限无线网卡无法通过原生 P2P 完成华为分享发现，或跨 HarmonyOS 5/6/7 出现原生握手异常时，提供与原生通道并存、可在维护中心随开随关的局域网高速兜底方案。

## 一、协议架构与核心引擎

### 1. CoAP 局域网发现服务（`HwShareX.Core/CoapDiscovery.cs`）
- 监听 `UDP 0.0.0.0:5684`（`ReuseAddress + Broadcast`），每 **900 ms** 通过 `NetworkFilter` 动态枚举物理局域网子网并发送定向广播（确保 `wlanIp == localIp`），自动剔除 `192.168.137.1` SoftAP、VPN/TUN/VM 虚拟适配器及本机自广播回环。
- 构造标准 RFC 7252 CoAP NON/CON POST 数据包（`Uri-Path: device_discover`，`Content-Format: application/json (50)`），携带 `capabilityBitmap = [455]`（含 `ShareCapabilityBit = 256`、`DeviceTypePc = 12`）与 `hwxCh` 多通道能力声明；对端设备超过 **6.0 秒**未续期自动标记下线。

### 2. 多通道高速传输引擎（`HwShareX.Core/StarRiverEngine.cs`）
- 实现 `TCP 5684 + DFile` 双向收发（多文件、文件夹层级与剪贴板文本同步），兼容 HarmonyOS 5/6/7 与 iPad StarRiver。
- `BufferedTcpChannel` 启用 `NoDelay = true` 并采用 `Socket.Poll` 零异常非阻塞轮询，避免取消 `NetworkStream` 异步读取导致底层连接异常断开。
- 实机 4 通道回环吞吐测试可达 **192 MB/s**，支持与 `singbox_tun` 等隧道工具共存隔离。

### 3. 双通道模式联动与自检
- 读取 `C:\ProgramData\HwPcMod\share-channel\mode.cfg`（支持 `auto` / `native` / `compat`）：
  - `auto`（默认）：原生硬件通道优先，仅当存在 `runtime-ble-fallback.flag` 或 `no-native-radio.flag` 时由 `wtsapi32_proxy.cpp` 将 `HwshareUI.exe` 重定向至 `HwStarRiverWorker.exe --send-ui`。
  - `compat`：强制走星河互联局域网通道。
- 支持 `HwStarRiverWorker --selftest`（验证核心引擎初始化与协议自检，返回 `exit=0`）。

## 二、目录结构

| 路径 | 说明 |
| :--- | :--- |
| `HwShareX.Core/` | CoAP 发现、加密认证、DFile 多通道传输引擎、`NetworkFilter`、无依赖二维码与 `TrustStore` |
| `HwStarRiverWorker/` | 后台常驻工作进程、原生风格发送窗口（`SendWindow`）与接收通知（`NativeToast`） |
| `HwShareX.App/` | 独立 WPF 桌面交互端 |
| `HwShareX.Cli/` | 命令行调试与自测客户端 |
| `Directory.Build.props` | 设置 `<EnableSourceControlManagerQueries>false</EnableSourceControlManagerQueries>`，确保在 Git SHA-256 对象格式仓库下可直接 `dotnet build` |
| `放行5684防火墙.cmd` | 放行 UDP/TCP 5684 端口的辅助脚本 |

## 三、编译方式

需要 **.NET 8 SDK**：

```powershell
dotnet build src\starriver-share\HwStarRiverWorker\HwStarRiverWorker.csproj -c Release
```

## 四、第三方许可边界

部分局域网互操作协议参考开源项目 [SoulLinkIly/HiShare](https://github.com/SoulLinkIly/HiShare)（Copyright (c) 2026 LCH，**PolyForm Noncommercial License 1.0.0**），仅限个人非商业学习研究，详见仓库根目录 `THIRD_PARTY_NOTICES.md`。
