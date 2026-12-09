# Installer Engine（主安装、预检与卸载回滚引擎）

本目录包含 **流光 · FLOW 1.1** 的全链路安装与卸载编排脚本（PowerShell 5.1），由 WPF 安装外壳与 Inno Setup 阶段调用，负责前置环境检查、官方基础包协同安装、组件编排、安装后逐文件哈希断言与异常自动回滚。

## 文件说明

- `Install-V2.ps1`：主安装引擎（前置探测、完整性判断、调用 `mods-orchestration/Install.ps1`、drop-in 与 `post-install-expectations.json` 安装后断言、生成安装报告）
- `Run-Install-V2.ps1`：安装包装器，捕获实时控制台日志与退出码，持久化回执供外壳精准判定成功或失败
- `Uninstall-V2.ps1` / `Uninstall-Maintenance.ps1`：主卸载与维护中心卸载脚本，按备份快照逆序还原
- `Preflight-Check.ps1` / `preinstall-stop.ps1`：安装前环境预检与关联进程/服务清理
- `Maintenance-Center.ps1`：维护中心脚本入口
- `compat/`：安装前置兼容脚本（`Invoke-PcManagerSetupCompat.ps1`、`watch-mbainstallpre.ps1`）
- `NOTICE.txt` / `README-流光版1.1.txt`：安装随附的免责声明与版本说明文本
