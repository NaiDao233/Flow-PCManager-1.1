# Unified Identity（一机一码统一硬件身份脚本）

本目录包含用于统一每台宿主机硬件身份标识的部署脚本，在不修改任何华为官方已签名二进制文件的前提下，消除多处序列号不一致及跨设备撞号问题。

## 文件说明

- `Apply-UnifiedIdentity.ps1`：基于当前宿主机的 `MachineGuid` 确定性派生每机唯一的 16 位序列号与 SMBIOS Type 1 UUID，统一同步至应用本地兼容代理与 NFC 扫码页配置。

## 运行模式

- `-Mode Apply`：应用统一每机身份（使用 `MoveFileEx` 原子替换并在 `try/finally` 中恢复服务）
- `-Mode Restore`：从备份恢复原有文件
- `-Mode DryRun`：仅预演并输出变更计划，不修改系统
