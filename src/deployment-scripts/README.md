# Deployment Scripts（全链路部署、编排与运维脚本集）

本目录包含 **流光 · FLOW 1.1** 的全部 PowerShell 5.1 部署编排、组件安装/回滚、性能诊断与无线工具脚本。

## 子目录说明

- `installer/`：主安装与卸载引擎（`Install-V2.ps1`、`Run-Install-V2.ps1`、`Uninstall-V2.ps1`、`Preflight-Check.ps1`、`Maintenance-Center.ps1` 等），支持事务式备份、安装后逐文件哈希断言与失败自动回滚；`compat/` 包含安装前置兼容脚本
- `mods-orchestration/`：模块化组件编排中心（`Install.ps1`、`Uninstall.ps1`、`installer-manifest.json`、`post-install-expectations.json`）及各原子组件脚本，包括：
  - `welook-engine/` / `welook-native4k/`：4K 120FPS / 100 Mbps 高规格录屏管线编排与回滚
  - `nfcqr/`：桌面端 NFC 扫码连接页面增强
  - `popupguard/`、`update-lock/`、`bios-guard/`、`stabilizer/`、`collaboration-unlock/`、`driver-unlock/`、`smartaudio-unlock/`、`colorfield-fix/`、`user-settings/`、`remote-*` 等
- `identity-collab/`：硬件身份统一部署（`unified-identity`）、`HwMirror` 修复（`hwmirror-fix`）、`murocapi-compat` 与 `tablet-gpu-bypass` 独立脚本
- `diagnostics-perf/`：一键桌面诊断包采集（`Collect-DesktopBundle.ps1`、`Collect-Diag.ps1`）、无线能力探测、休眠唤醒防断连守护（`Reconnect-Guard.ps1`）与流畅度调优
- `wireless-tools/`：WiFiCx P2P 模式切换与一键修复（`p2p/`）、星河互联分享通道安装（`share-compat/`）及实验性 BLE 抓取/模式脚本（`ble-mode/`）

## 说明

- 全部 `.ps1` 脚本均面向 Windows 内置 **PowerShell 5.1** 编写，无第三方 PowerShell 模块依赖。
- 本仓库仅包含编排脚本与元数据清单，不包含华为官方安装包或第三方闭源二进制文件；如需执行完整部署，需自行准备对应载荷目录。
