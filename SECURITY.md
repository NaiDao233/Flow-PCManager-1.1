# Security & Compliance Policy · 安全与合规声明

## 1. 核心安全设计原则

本项目在设计与实现中严格遵守以下工程底线：

1. **核心协同链路零改签名（专项脚本指纹校验与可逆备份）**：核心兼容层（`core-identity-compat`、`tablet-gpu-bypass`、`wireless-p2p-wificx`、`net_guard.h`）均通过应用本地代理或运行期内存守卫实现，不修改磁盘上的 `MultiMediaCodec.dll`、`libsoftbus_*.dll`、`libnstackx_util.dll`、`RealtekWiFi.dll` 等核心协同签名文件；极少数专项修复脚本（如 `hwmirror-fix` 针对 `HardwareHal.dll` 的 SMBIOS Type 0 越界修复）在变更前强制校验精确 SHA-256 指纹并自动备份原文件，支持一键还原。
2. **零持久化内核污染**：不修改 BIOS / ACPI 表，不刷写网卡固件，不向 Windows 系统目录（`System32`）覆盖原版系统 DLL。
3. **可完整备份与一键回滚**：安装与维护脚本在变更前均记录完整状态与备份（默认位于 `D:\PCManagerBackup\mod-installer` 或 `C:\ProgramData\HwPcMod\backup\mod-installer`），支持通过维护中心一键还原或干净卸载。
4. **本地优先与零遥测**：本仓库所有自研组件（安装向导、维护中心、星河互联、WiFiCx / BLE 代理、弹窗守卫与诊断工具）均**不包含任何后台遥测、账号采集、广告注入或外部云端上报逻辑**。星河互联兼容通道仅在局域网内进行设备发现与文件传输。

## 2. 安全漏洞反馈

如果您在自研组件（如 `HwStarRiverWorker` 局域网传输服务、提权安装脚本、维护中心或代理 DLL）中发现安全漏洞（例如路径穿越、命令注入、权限边界问题或敏感信息泄露）：

- **请勿在公开 Issue 中直接贴出可利用的 Exploit 或个人敏感信息**；
- 请使用 GitHub 仓库的 **Security Advisories（私密安全通告）** 提交复现步骤、受影响文件路径与修复建议；
- 我们将在核实后尽快评估并发布修复。

## 3. 知识产权与 DMCA 边界

本仓库仅托管独立开发的开源代码、原创 UI 资源及技术文档，不包含任何第三方官方二进制文件或受版权保护的官方资源。若原权利人认为仓库中任何内容存在无意遗漏或合规异议，请通过 GitHub **Security Advisories** 或提交 **Issue** 联系，我们将在核实后第一时间处理或移除。
