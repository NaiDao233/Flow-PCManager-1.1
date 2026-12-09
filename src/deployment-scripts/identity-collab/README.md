# Identity & Collaboration（硬件身份与多屏协同专项脚本）

本目录包含针对特定兼容故障与硬件环境设计的独立修复、部署及还原脚本：

| 子目录 | 解决的问题与职责 |
| :--- | :--- |
| [`hwmirror-fix/`](hwmirror-fix) | 修复 `HwMirror.exe` / `HardwareHal.dll` 在部分非官方设备上读取 SMBIOS Type 0 字符串引发的崩溃 |
| [`murocapi-compat/`](murocapi-compat) | 为未安装完整 PROSet 的 Intel / Killer 无线网卡补齐 `MurocApi.dll` 与 `PROSetBinDir` |
| [`tablet-gpu-bypass/`](tablet-gpu-bypass) | 独立部署/还原应用本地 `wtsapi32.dll`（平板独显检查兼容与跨进程网络守卫） |
| [`unified-identity/`](unified-identity) | 一机一码统一硬件身份部署脚本，消除多处序列号不一致及跨设备撞号 |
