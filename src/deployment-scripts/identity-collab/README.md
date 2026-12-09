# Identity & Collaboration（硬件身份与多屏协同专项脚本）

本目录包含 **流光 · FLOW 1.1** 针对硬件身份统一、平板协同与无线兼容层的独立部署/修复脚本。

## 子目录说明

- [`hwmirror-fix/`](hwmirror-fix)：`HwMirror` / `HardwareHal.dll` SMBIOS Type 0 崩溃修复补丁与还原脚本
- [`murocapi-compat/`](murocapi-compat)：为 Intel / Killer 无线网卡补齐 `MurocApi.dll` 与 `PROSetBinDir` 兼容层
- [`tablet-gpu-bypass/`](tablet-gpu-bypass)：平板协同独显检查内存绕过与跨进程网络守卫（`wtsapi32.dll`）独立安装与还原脚本
- [`unified-identity/`](unified-identity)：一机一码统一硬件身份部署脚本（消除双序列号分裂，按 `MachineGuid` 确定性派生）
