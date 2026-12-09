# HwMirror / HardwareHal Fix（投屏进程崩溃修复脚本）

本目录包含针对华为电脑管家 `14.0.7.310` 中 `HwMirror.exe` 在部分非官方设备上调用 `HardwareHal.dll` 解析 SMBIOS Type 0 字符串时触发空指针/越界崩溃的修复与还原脚本。

## 一、核心安全机制（`Patch-HwMirrorHardwareHal.ps1`）

- **严格 SHA-256 指纹准入**：仅当目标 `HardwareHal.dll` 匹配已知官方原版或旧版补丁 SHA-256 指纹时才允许执行操作，遇到未知版本直接安全退出，防止误改。
- **免重启优先替换**：写入 `C:\ProgramData\HwPcMod\installer.lock` 并临时暂停 `HwPcMod-*` 守护任务释放文件占用，力争免重启一次生效；仅当文件仍被系统进程锁定时，才通过 `MoveFileEx(..., MOVEFILE_DELAY_UNTIL_REBOOT)` 排入重启替换并生成 `pending-reboot.flag`。
- **完整备份与可逆还原**：原文件自动备份至 `C:\ProgramData\HwPcMod\hwmirror-patch\backup\HardwareHal.dll.orig`，支持 `-Restore` 一键还原；日志记录于 `C:\ProgramData\HwPcMod\hwmirror-patch\hardwarehal-patch.log`。

## 二、用法

```powershell
# 预演检查 / 执行修补 / 还原官方原版
powershell -ExecutionPolicy Bypass -File Patch-HwMirrorHardwareHal.ps1 -DryRun
powershell -ExecutionPolicy Bypass -File Patch-HwMirrorHardwareHal.ps1
powershell -ExecutionPolicy Bypass -File Patch-HwMirrorHardwareHal.ps1 -Restore
```
