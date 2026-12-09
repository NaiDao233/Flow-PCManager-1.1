# Unified Identity（一机一码统一硬件身份部署脚本）

`Apply-UnifiedIdentity.ps1` 用于在**零修改任何华为官方已签名二进制文件**的前提下，解决早期兼容方案中的两类硬件身份故障：

1. **消除双序列号脑裂**：统一 SMBIOS Type 1/3 与 Type 2 / 注册表 / NFC 扫码页之间的序列号差异，避免协同认证异常。
2. **一机一码确定性派生**：基于当前宿主机的 `MachineGuid` 确定性派生唯一的 16 位序列号与 SMBIOS Type 1 UUID，彻底避免多台设备在云协同或近场发现时发生撞号。

## 运行模式与机制

- 使用 `MoveFileEx` 原子替换 `version.dll`、`HwPcModHook.dll`、`components\PCOptimization\version.dll`，并在 `try/finally` 中确保相关服务恢复。
- 支持三种模式：
  - `-Mode Apply`：应用统一每机身份并同步 NFC 扫码配置
  - `-Mode Restore`：从 `C:\ProgramData\HwPcMod\identity-v3\backup-orig` 还原原文件
  - `-Mode DryRun`：仅预演并输出变更计划，不修改系统
- 状态与日志位于 `C:\ProgramData\HwPcMod\identity-v3\`（`machine-identity.json`、`unified-identity.log`）。
