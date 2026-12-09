# HwMirror / HardwareHal Fix（投屏进程崩溃修复脚本）

本目录包含针对电脑管家 `14.0.7.310` 中 `HwMirror.exe` 触发 `HardwareHal.dll` 异常崩溃的修复脚本。

## 文件说明

- `Patch-HwMirrorHardwareHal.ps1`：基于官方 `HardwareHal.dll` SHA-256 精确指纹校验，对 3 处 SMBIOS Type 0（BIOS Vendor / Version / Date）字符串解析空指针/越界点进行修补，并支持自动备份、`-DryRun` 预检与 `-Restore` 一键还原。

## 核心机制

- 替换前自动暂停相关守护任务释放文件占用，力争免重启生效；若文件仍被占用则通过 `MoveFileEx` 排入重启替换。
- 支持从官方原版与旧版 1-site 补丁无缝升级，不匹配预期指纹时拒绝修改。
