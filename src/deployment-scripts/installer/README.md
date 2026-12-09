# Installer Engine（主安装、断言与卸载回滚引擎）

本目录负责 **流光 · FLOW 1.1** 的全链路安装编排、官方基础包协同、原子组件调度、安装后逐文件断言与异常自动回滚。

## 一、核心工作流

1. **`Run-Install-V2.ps1`（Inno 包装器）**
   - 继承管理员令牌拉起 `Install-V2.ps1`，将完整控制台日志写入 `%ProgramData%\HwPcMod\logs\install-v2-console-LAST.log`。
   - 结束后校验本次时间戳并写入 `install-v2-exit.txt`（UTF-8 BOM `Key=Value` 格式），供安装外壳精准判定成功或失败；若失败同步生成 `install-v2-LAST-FAILURE.txt`。
2. **`Install-V2.ps1`（主引擎）**
   - **前置探测**：探测 `.NET 8` 运行时、`VB-CABLE`、系统盘剩余空间及 `PCManager` 目录完整性（自动区分 `clean` / `repair` / `skip`）。
   - **PCOptimization 三层兜底**：等待 288 文件稳定 → 重跑官方安装器 → 内置 `PCOptimization_Setup.exe /S`。
   - **组件部署与安装后断言**：调用 `mods-orchestration\Install.ps1` 执行事务式组件部署，随后运行 drop-in 校验、`Assert-UpdateLock` 与 `Assert-ComponentExpectations`（消费 `mods\post-install-expectations.json` 逐文件比对落地 SHA-256），最终产出 `install-v2-result.json` 与 `INSTALL-V2-REPORT.md`。
3. **`compat/`（安装前置兼容）**
   - `Invoke-PcManagerSetupCompat.ps1` 与 `watch-mbainstallpre.ps1`：纯脚本实现官方安装前置兼容，不含二进制文件。

## 二、典型 DryRun 日志样本

```text
 [INFO] 前置探测: .NET8=True（8.0.27,8.0.32）；VB-CABLE=False；系统盘剩余=318GB；InstallMode=full
 [INFO] 已安装 PCManager: 14.0.7.310；目录: C:\Program Files\Huawei\PCManager；完整性: installed=True complete=True
 [INFO] drop-in 组件（选中 18，共 24 文件）... designOverrides: Recorder.dll,WeLook.exe
Installer v2 结果: SUCCESS；状态目录: D:\PCManagerBackup\mod-installer\<timestamp>
[Run-Install-V2] Install-V2 退出码: 0
```

## 三、常见排障定位

- 若报错 `组件断言失败: <component>: hash 不符 <实际> != <期望>`：说明安装落地文件哈希与 `mods\post-install-expectations.json` 不一致，请核对安装包是否为最新版本以及清单哈希是否同步。
- 关键日志目录：`C:\ProgramData\HwPcMod\logs\` 与备份状态目录 `D:\PCManagerBackup\mod-installer\<timestamp>\`。
