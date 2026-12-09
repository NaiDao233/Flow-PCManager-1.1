# StarRiver Share（星河互联 · 华为分享局域网兼容通道）

本目录包含 **流光 · FLOW 1.1** 的局域网华为分享兼容通道源码（C# / .NET 8）。当部分网卡硬件不支持原生 P2P 华为分享，或跨 HarmonyOS 5/6/7 出现原生握手异常时，提供可与原生通道并存、在维护中心一键切换的局域网高速传输兜底方案。

## 子项目结构

- `HwShareX.Core/`：核心协议与传输引擎（CoAP 局域网发现、加密认证、多通道高速传输、无依赖二维码生成、自动过滤 `192.168.137.1` 与 VPN 虚拟网卡的 `NetworkFilter`、信任存储）
- `HwStarRiverWorker/`：后台常驻工作进程，负责接收提示（`NativeToast`）、原生风格发送窗口（`SendWindow`）及与维护中心/控制中心联动
- `HwShareX.App/`：独立 WPF 桌面交互端
- `HwShareX.Cli/`：命令行调试与自测工具
- `Directory.Build.props`：禁用 MSBuild SourceControl 查询，确保在 Git SHA-256 仓库下可直接 `dotnet build`
- `放行5684防火墙.cmd`：放行 UDP/TCP 5684 端口的辅助脚本

## 编译方式

需要 **.NET 8 SDK**：

```powershell
dotnet build src\starriver-share\HwStarRiverWorker\HwStarRiverWorker.csproj -c Release
```

## 致谢与许可边界

部分局域网互操作协议参考开源项目 [SoulLinkIly/HiShare](https://github.com/SoulLinkIly/HiShare)（PolyForm Noncommercial License 1.0.0），仅限个人非商业学习研究，详见仓库根目录 `THIRD_PARTY_NOTICES.md`。
