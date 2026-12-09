# PopupGuard 部署与计划任务编排组件

本目录包含 **PopupGuard v2**（源码见 [`src/popup-guard`](../../../popup-guard)）在安装、升级与卸载阶段的 PowerShell 5.1 事务编排脚本，负责精确解析真实桌面用户会话、注册最小权限计划任务并在卸载时彻底清理。

## 一、核心技术难点与实现（`Component.ps1` / `Common.ps1`）

### 1. 解决“跨账号 UAC 提权”导致用户 SID 错位
安装器以管理员身份运行时，提权令牌对应的账户可能与当前登录桌面的交互用户不同（Over-the-shoulder UAC）。`Get-PopupDesktopSid` 采用以下链路定位真实桌面用户：
1. 拒绝在 `Session 0` 执行；
2. 调用 `user32.dll!GetShellWindow()` + `GetWindowThreadProcessId()` 获取当前桌面 Shell（`explorer.exe`）PID；
3. 优先通过 `Win32_Process` / `wtsapi32.dll!WTSQuerySessionInformationW` 解析真实交互用户的本地、域或 Entra SID（严格校验正则 `^S-1-(?:5-21|12-1)(?:-\d+){4}$`）。

### 2. 安全原地升级计划任务（零破坏用户设置）
- 注册计划任务绑定到目标 `<TargetUserSid>`，以 `InteractiveToken + LeastPrivilege` 拉起 `PopupGuardUserLauncher.exe <TargetUserSid>`。
- 升级已有任务时执行防竞态校验：比对预检阶段与注册阶段的 Task XML 是否被外部篡改；若一致，仅原地替换 `Command` / `Arguments`（`RegisterTask(..., UPDATE | IGNORE_REGISTRATION_TRIGGERS)`），保留原有触发器、优先级与运行状态，随后回读校验确认落盘一致。

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `Component.ps1` | 主安装/卸载逻辑（`Install` / `Uninstall`）：解析桌面 SID、校验文件、部署与更新计划任务 |
| `Common.ps1` | 公共辅助函数：Task XML 校验（`Test-PopupTask`）、安全路径与状态读写 |
| `install-popupguard.ps1` | 供 `mods-orchestration/Install.ps1` 调用的安装入口包装脚本 |
| `uninstall-popupguard.ps1` | 供 `mods-orchestration/Uninstall.ps1` 调用的卸载入口包装脚本 |
| `Start-PopupGuard.ps1` | 交互用户态拉起辅助脚本（强制拒绝 `S-1-5-18/19/20` 系统账户，初始化 `silent=true` 配置） |
