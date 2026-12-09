# Installer Pre-Setup Compat（官方安装前置兼容脚本）

本目录包含 **流光 · FLOW 1.1** 在调用官方 `PCManager_Setup_*.exe /S` 静默安装阶段使用的纯 PowerShell 5.1 前置兼容脚本，用于在非华为设备上绕过官方安装器前置机型拦截（避免弹出“此电脑不支持安装”阻断自动化安装）。

> 合规说明：本目录仅开源编排与文件锁协调脚本，不包含任何经过修改的官方二进制（`MBAInstallPre.patched.exe` 需由构建环境自备）。

---

## 一、核心实现原理（`Invoke-PcManagerSetupCompat.ps1`）

1. **Fail-Closed 载荷门控**：执行前严格检查官方安装包（`-SetupPath`）与 `compat\MBAInstallPre.patched.exe`；若缺失兼容载荷，直接拒绝调用原版安装器并返回 `exit 3`，防止静默安装卡死在图形化拦截弹窗。
2. **预置 + 只读文件锁防覆盖**：
   - 官方安装器会释放并优先运行 `{PcManagerDir}\tmp\MBAInstallPre.exe`。
   - 脚本预先将 `MBAInstallPre.patched.exe` 复制至目标路径，设置 `IsReadOnly = $true`，并持有 `FileStream(..., FileAccess.Read, FileShare.Read)` 共享读锁；官方安装器执行 `SetOverwrite try` 时因文件只读且被锁定而跳过覆盖，但仍可正常读取并执行该文件。
3. **后台看护与资源释放**：
   - 启动 `watch-mbainstallpre.ps1 -StopFile <temp-stop-file>` 进行安装期守护；
   - 官方安装器 `/S` 退出后，在 `finally` 块中写入停止信号文件、等待看护进程退出、释放文件句柄并还原 `IsReadOnly = $false`。

## 二、退出码契约

| 退出码 | 含义 |
| :--- | :--- |
| `0` | 官方静默安装成功或 `-DryRun` 预检通过 |
| `2` | 未找到 `-SetupPath` 指定的官方安装包（`SETUP_MISSING`） |
| `3` | 缺失 `compat\MBAInstallPre.patched.exe`，拒绝裸跑原版安装器 |
| 其他 | 透传官方安装器进程的实际退出码 |

## 三、文件清单

- `Invoke-PcManagerSetupCompat.ps1`：主调度脚本（支持 `-SetupPath`、`-PackageDir`、`-PcManagerDir`、`-DryRun`）
- `watch-mbainstallpre.ps1`：安装期后台辅助守护脚本
