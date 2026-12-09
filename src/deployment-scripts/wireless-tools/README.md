# Wireless Tools（无线 P2P、星河互联与 BLE 调试工具集）

本目录包含面向多品牌无线网卡适配、华为分享双通道与 BLE 实验联调的 PowerShell 5.1 运维脚本。

## 一、子目录说明

### 1. `p2p/`（1.1 主力无线工具）
- **`Set-P2pMode.ps1`**：支持 `auto` / `native` / `compat` / `lab` 四种承载模式。在 `auto` 模式下检测厂商 WFD 缺口或非白名单 PCI 无线网卡，通过 `MoveFileExW(..., 9)` 原子替换 `RealtekWiFi.dll`（内置旧版代理哈希表支持平滑升级），状态写入 `C:\ProgramData\HwPcMod\p2p\auto-state.json`，日志输出至 `C:\ProgramData\HwPcMod\p2p\set-mode.log`。
- **`Repair-WifiP2P.ps1` / `一键修复P2P传输.cmd`**：清理残留僵尸 SoftAP 与异常虚拟端口状态，重置 `HiConnectivityService` 恢复 Wi-Fi Direct 传输链路。
- **`Ensure-FirewallRules.ps1` / `Collect-P2pState.ps1`**：补齐无线协同防火墙规则与采集当前 P2P/SoftAP 状态。

### 2. `share-compat/`（华为分享兼容通道）
- `Install-ShareCompatChannel.ps1`：安装、注册并配置星河互联局域网华为分享兼容通道（随附 `LICENSE-THIRD-PARTY.txt` 第三方许可声明）。

### 3. `ble-mode/`（实验性 BLE 调试与抓包工具）
- `Set-BleMode.ps1`、`Install-LabCapture.ps1`、`Lab-EtwTrace.ps1`、`Lab-PacketTrace.ps1`、`Deep-LabSnapshot.ps1`、`Enable-LabDumps.ps1`、`Lab-Guard.ps1`、`Watch-LabSession.ps1`：面向开发联调的 ETW、BLE 数据包与服务快照采集脚本。
