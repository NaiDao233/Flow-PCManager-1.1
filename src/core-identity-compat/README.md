# Core Identity Compatibility Layer (`identity-v3.3.0`)

本目录包含 **流光 · FLOW 1.1** 的**进程级硬件身份兼容层**（app-local `version.dll` / `HwPcModHook.dll` 及 `winHilinkSdkClient.dll` 代理）的完整开源 C 源码。

## 设计原则

1. **严格进程内作用域，零系统污染**：
   - 仅对加载了应用本地代理 DLL 的目标进程生效；
   - **不写 BIOS / UEFI、不修改全局系统注册表、不替换 `System32` 系统文件**，外部进程（PowerShell / WMI / 其他软件）始终读取真实硬件信息。
2. **每机唯一确定性派生（零硬编码真实序列号）**：
   - `smbios_blob.h` 仅包含经过脱敏的结构模板（全部序列号字段均为 `TEMPLATE00000000`，UUID 为全零占位）；
   - 运行期由 `identity_core.h` 通过纯 C SHA-256 实现，基于当前宿主机的真实 SMBIOS Type 1 UUID 或 `MachineGuid` 确定性派生每台机器唯一的 16 位序列号与 RFC4122 UUID v8，并可选读取受管理员 DACL 保护的本地覆盖项（`HKLM\SOFTWARE\HwPcMod\DeviceIdentity`）。
3. **无递归、无轮询线程、防死锁**：
   - 在 `DllMain` 启动阶段直接从 `kernelbase.dll` 解析真实 API 地址，彻底根治 `advapi32` thunk 递归死循环；
   - 通过 `LdrRegisterDllNotification` 响应动态加载模块并刷新 IAT，无需后台轮询线程。

## 文件说明

- `identity_core.h`：无外部依赖的 SHA-256、UUID/SMBIOS 编解码与结构化 SMBIOS 重建原语
- `smbios_blob.h`：标准化 SMBIOS 模板（无任何真实设备序列号或隐私字段）
- `version.c`：17 项 `version.dll` 导出安全转发 + 进程内 `GetSystemFirmwareTable` / 注册表精准拦截
- `version.def`：用于构建 `version.dll`（及同名复制的 `HwPcModHook.dll`）
- `winHilinkSdkClient.def`：用于构建远程桌面代理 `winHilinkSdkClient.dll`（导出全部转发至原版 `winHilinkSdkClient_orig.dll`）
- `build.ps1`：支持 `zig cc` 与 MSVC `cl.exe` 一键构建

## 编译命令

```powershell
# 自动探测 PATH 中的 zig 或 VS 2022 x64 命令行中的 cl.exe
powershell -ExecutionPolicy Bypass -File src\core-identity-compat\build.ps1
```
