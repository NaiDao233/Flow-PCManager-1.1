# Core Identity Compatibility Layer (`identity-v3.3.0`)

本目录包含 **流光 · FLOW 1.1** 的**进程级硬件身份兼容层**（应用本地 `version.dll` / `HwPcModHook.dll` 及远程组件代理 `winHilinkSdkClient.dll`）的完整 C11 源码。

## 一、核心架构与设计原则

### 1. 严格进程内作用域（零系统污染）
- 仅在加载了应用本地代理 DLL 的目标进程内生效；不写入 BIOS/UEFI，不修改全局系统注册表，也不替换 `System32` 系统文件。
- `version.c` + `version.def` 完整转发 17 项标准 `version.dll` 导出，通过 `InitOnceExecuteOnce` + `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)` 懒加载并锁定系统原版 DLL，确保不回环搜索应用目录；同时完整保留 `GetFileVersionInfoByHandle` 的 4 参数 Win64 ABI。
- `winHilinkSdkClient.def` 将全部导出安全转发至原版 `winHilinkSdkClient_orig.dll`。

### 2. 避免初始化递归与无线程动态刷新
- `ResolveRealProcs()` 在 `DllMain` 阶段直接从 `kernelbase.dll`（`GetSystemFirmwareTable`、`EnumSystemFirmwareTables`、`RegQueryValueExW/A`、`RegGetValueW/A`）、`kernel32.dll`（`GetProcAddress`）和 `ntdll.dll`（`NtQueryKey`）解析底层真实指针，彻底消除早期经由 `advapi32` 转发桩引发的递归死循环。
- 注册 `LdrRegisterDllNotification` 监听后续动态加载的模块并同步刷新接口表，无需常驻后台轮询线程。

### 3. 三级确定性身份派生与 Fail-Closed 权限校验
`InitializeIdentity()` 按以下优先级生成每机唯一且持久的 16 位序列号与 RFC4122 UUID v8（`smbios_blob.h` 仅包含脱敏结构模板，序列号字段均为 `TEMPLATE00000000`，UUID 为全零占位，不含任何真实设备信息）：

1. **受保护管理员覆盖项（`source = 3`）**：读取 `HKLM\SOFTWARE\HwPcMod\DeviceIdentity`（`Version = 1`、`SerialNumber`、`UUID`）。`ReadOverride()` 执行 **Fail-Closed** 安全检查：校验叶子键具备 `SE_DACL_PROTECTED`，且叶子键与祖先键（`SOFTWARE`、`SOFTWARE\HwPcMod`）的 Owner 和 Write ACE 仅限 `SYSTEM` / `Administrators` / `TrustedInstaller`；读取前后比对 `RegQueryInfoKeyW` 时间戳防止 TOCTOU 并发篡改。
2. **宿主机 SMBIOS Type 1 UUID（`source = 1`）**：通过内置纯 C SHA-256（无 CNG/`LoadLibrary` 依赖），以真实物理 SMBIOS UUID 作为种子确定性派生。
3. **系统 `MachineGuid` 回退（`source = 2`）**：当 SMBIOS 不可用或返回全零 UUID 时，回退读取 `HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid` 作为派生种子。

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `identity_core.h` | 零外部依赖的纯 C SHA-256、UUID v8 编解码、SMBIOS 混合端序转换与 `id_build_smbios` 重建原语 |
| `smbios_blob.h` | 脱敏标准化 SMBIOS 表模板（`VGHH_TEMPLATE_SIZE`，零隐私字段） |
| `version.c` | 17 项 `version.dll` 导出转发、受保护覆盖项校验与进程内兼容逻辑 |
| `version.def` | `version.dll`（及同源 `HwPcModHook.dll`）导出定义文件 |
| `winHilinkSdkClient.def` | `winHilinkSdkClient.dll` 导出转发定义文件 |
| `build.ps1` | 自动探测 `zig cc` 或 MSVC `cl.exe` 的一键构建脚本 |

## 三、本地编译与验证

```powershell
# 自动探测 PATH / $env:ZIG_EXE 中的 zig，或在 VS 2022 x64 命令行下使用 cl.exe
powershell -ExecutionPolicy Bypass -File src\core-identity-compat\build.ps1
```

典型构建输出：
```text
=== Building with zig cc: ...\zig.exe ===
Built version.dll (168.5 KB, SHA256=...)
Built winHilinkSdkClient.dll (169.5 KB, SHA256=...)
```
