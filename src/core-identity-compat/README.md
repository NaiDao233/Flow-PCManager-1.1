# Core Identity Compatibility Layer (`identity-v3.3.0`)

本目录包含 **流光 · FLOW 1.1** 的最底层**进程级硬件身份兼容层**（应用本地 `version.dll` / `HwPcModHook.dll` 及远程组件代理 `winHilinkSdkClient.dll`）的完整 C11 源码。

---

## 一、架构总览与安全边界

```mermaid
flowchart TD
    Load["目标进程加载应用本地 version.dll"] --> Init["DllMain (DLL_PROCESS_ATTACH)"]
    Init --> Resolve["ResolveRealProcs()\n直连 kernelbase / kernel32 / ntdll 真实指针"]
    Resolve --> Id["InitializeIdentity()\n三级优先级派生唯一 SN + UUID v8"]
    Id --> Build["id_build_smbios()\n内存重建 RSMB 表 (Type 1/2/3)"]
    Build --> Pin["GetModuleHandleExW(PIN) 锁定常驻"]
    Pin --> Patch["PatchAllModules() + LdrRegisterDllNotification\n无后台线程动态刷新 IAT"]
```

- **严格进程内作用域**：零修改 BIOS/UEFI，零写入系统注册表，零替换 `System32` 系统文件，外部进程（WMI / PowerShell / 其他应用）始终读取物理机真实硬件信息。
- **无递归初始化**：在 `DllMain` 中直接从 `kernelbase.dll` 解析 `GetSystemFirmwareTable`、`EnumSystemFirmwareTables`、`RegQueryValueExW/A`、`RegGetValueW/A`，从 `ntdll.dll` 解析 `NtQueryKey`，配合每线程 `TlsAlloc()` 重入保护位（`g_tlsGuard`），彻底根治 `advapi32` 转发桩引发的递归死循环。
- **防悬空卸载**：激活 IAT Hook 后通过 `GET_MODULE_HANDLE_EX_FLAG_PIN` 锁定自身模块，防止调用方 `FreeLibrary` 导致已修补的 IAT 槽位或 `Ldr` 回调变成悬空指针。
- **17 项标准导出懒转发**：通过 `InitOnceExecuteOnce` + `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)` 锁定系统原版 `version.dll`，完整保留未文档化导出 `GetFileVersionInfoByHandle` 的 4 参数 Win64 ABI。

---

## 二、确定性身份派生与 Fail-Closed 安全模型

`smbios_blob.h` 中仅包含脱敏模板（所有序列号为 `TEMPLATE00000000`，UUID 为全零占位，**0 真实设备序列号**）。运行期 `InitializeIdentity()` 按严格优先级派生不可变 `DEVICE_ID`：

1. **受保护管理员覆盖项（`source = 3`）**：读取 `HKLM\SOFTWARE\HwPcMod\DeviceIdentity`（`Version=1`、`SerialNumber`、`UUID`）。`ReadOverride()` 执行 **Fail-Closed** 校验：叶子键必须启用 `SE_DACL_PROTECTED`，叶子键及祖先键（`SOFTWARE`、`SOFTWARE\HwPcMod`）的 Owner 与 Write ACE 仅限 `SYSTEM` / `Administrators` / `TrustedInstaller`，并在读取前后比对 `RegQueryInfoKeyW` 时间戳防止 TOCTOU 竞争。
2. **物理机 SMBIOS Type 1 UUID（`source = 1`）**：调用真实 `GetSystemFirmwareTable('RSMB', 0, ...)` 提取宿主机 UUID 作为零外部依赖纯 C SHA-256（`identity_core.h`，不调用 CNG/`LoadLibrary`）的派生种子。
3. **系统 `MachineGuid` 回退（`source = 2`）**：SMBIOS 不可用或全零时，读取 `HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid` 作为派生种子。

### 进程内拦截范围（`version.c`）
- **SMBIOS 重建（`id_build_smbios`）**：单次遍历校验 `Type 1 / 2 / 3` 唯一性及 `Type 127` 终止符（上限 `ID_MAX_RSMB = 1 MiB`），按 SMBIOS 2.6+ 规则执行 UUID 混合端序转换并替换对应序列号字符串，自动回写头长度。
- **注册表精准虚拟化（23 项键值）**：通过 `NtQueryKey` 解析打开句柄的规范内核路径，仅对以下三个键生效：`HARDWARE\DESCRIPTION\System\BIOS`、`HARDWARE\DESCRIPTION\System`、`SYSTEM\CurrentControlSet\Control\SystemInformation`（含 `ControlSetNNN`）。全部 5 个序列号别名（`BaseBoardSerialNumber`、`BIOSSerialNumber`、`SystemSerialNumber`、`SerialNumber`、`ChassisSerialNumber`）与 `SystemUUID` 均绑定至同一个不可变 `DEVICE_ID`，消除双序列号分裂。

---

## 三、文件清单与编译

| 文件 | 说明 |
| :--- | :--- |
| `identity_core.h` | 纯 C SHA-256、UUID v8 派生、混合端序转换与 `id_build_smbios` 重建原语 |
| `smbios_blob.h` | 脱敏 SMBIOS 模板（`VGHH_TEMPLATE_SIZE`） |
| `version.c` | 17 项导出转发、受保护覆盖校验、SMBIOS/注册表拦截与 `Ldr` 通知 |
| `version.def` / `winHilinkSdkClient.def` | 导出定义与远程代理转发定义 |
| `build.ps1` | 自动探测 `zig cc`（`PATH` / `$env:ZIG_EXE`）或 MSVC `cl.exe` 构建脚本 |

```powershell
powershell -ExecutionPolicy Bypass -File src\core-identity-compat\build.ps1
```

输出示例：
```text
=== Building with zig cc: ...\zig.exe ===
Built version.dll (168.5 KB, SHA256=...)
Built winHilinkSdkClient.dll (169.5 KB, SHA256=...)
```
