# Wireless Tools（无线 P2P、分享通道与 BLE 诊断工具集）

本目录包含 **流光 · FLOW 1.1** 的多品牌无线网卡模式切换、P2P 传输修复、星河互联双通道安装及 BLE 实验抓取脚本。

## 子目录说明

- `p2p/`（**1.1 主力无线工具**）：
  - `Set-P2pMode.ps1`：WiFiCx P2P 代理模式切换与自动适配判定
  - `Repair-WifiP2P.ps1` / `一键修复P2P传输.cmd`：一键重置僵尸 SoftAP 与修复 Wi-Fi Direct 传输链路
  - `Ensure-FirewallRules.ps1`：补齐多屏协同与无线传输所需防火墙规则
  - `Collect-P2pState.ps1`：采集当前 P2P 与 SoftAP 运行状态用于诊断
- `share-compat/`（**华为分享双通道工具**）：
  - `Install-ShareCompatChannel.ps1`：安装与配置「星河互联」局域网华为分享兼容通道
  - `LICENSE-THIRD-PARTY.txt`：第三方协议互操作致谢与非商业许可声明
- `ble-mode/`（**实验性 BLE 调试与抓包工具**）：
  - `Set-BleMode.ps1`：BLE 代理模式切换
  - `Install-LabCapture.ps1` / `Lab-EtwTrace.ps1` / `Lab-PacketTrace.ps1` / `Deep-LabSnapshot.ps1` / `Enable-LabDumps.ps1` / `Lab-Guard.ps1` / `Watch-LabSession.ps1`：面向开发联调的 ETW / 数据包 / 快照抓取脚本
