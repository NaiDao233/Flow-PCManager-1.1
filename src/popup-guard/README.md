# PopupGuard v2（轻量化静默弹窗拦截与记录管理组件）

本目录包含 **流光 · FLOW 1.1** 全面重构的 **PopupGuard v2（`2.0.0.0`）** 完整 C# 源码（面向 Windows 内置 `.NET Framework 4.8`，零第三方 NuGet 依赖）。组件由三个独立可执行文件协同工作：**后台拦截引擎（`PopupGuard.exe`）**、**可视化记录与规则管理界面（`PopupGuardRecords.exe`）** 以及 **交互会话最小权限启动器（`PopupGuardUserLauncher.exe`）**。

> 部署与计划任务编排脚本位于 [`src/deployment-scripts/mods-orchestration/popupguard`](../deployment-scripts/mods-orchestration/popupguard)。

---

## 一、整体架构与组件协作

```mermaid
flowchart LR
    Task["计划任务 (InteractiveToken / LeastPrivilege)"] --> Launcher["PopupGuardUserLauncher.exe\n校验 Session != 0 与目标用户 SID"]
    Launcher --> Engine["PopupGuard.exe\nEVENT_OBJECT_SHOW 监听 + 后台 Worker"]
    Engine -->|读写| Reg["HKCU\\Software\\Huawei\\PCManager\\PCOptimization\nPopUpBlockingStatus / PowerfulModeStatus / BlockedTimes"]
    Engine -->|只读增量同步| Native["官方 PopWndHand.ini & pop*.log"]
    Engine -->|写入| Logs["%LOCALAPPDATA%\\HwPcMod\\popupguard\\\nblocked.log / rules.txt / config.ini"]
    UI["PopupGuardRecords.exe\n拦截记录与规则管理界面"] <-->|共享读/写规则与模式| Logs
    UI <-->|读写模式与计数| Reg
```

---

## 二、三大可执行程序职责详解

### 1. `PopupGuard.exe` — 低占用窗口事件拦截引擎（`PopupGuard.cs`）

- **单实例与命令行参数**：通过互斥体 `HwPcModPopupGuard` 保证单实例，支持 `--mutex <name>`、`--data-dir <dir>`、`--mode <0|1|2>` 便于隔离调试。
- **入口前置降噪（`OnWinEvent`）**：
  - 注册 `SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS)`。
  - 回调入口第一时间拦截 `idObject != 0 || idChild != 0` 的事件，直接丢弃 99% 以上的子控件、光标、菜单、Tooltip 噪声。
  - 入队采用有界去重队列（容量上限 `256`、`HashSet<IntPtr>` 去重），由独立后台线程 `PopupGuardWorker` 异步处理，绝不阻塞系统消息钩子。
- **硬保护盾（`SafetyShield`）与 WebView2 宿主溯源**：
  - 代码级内置不可绕过白名单 `ProtectedExes` 与 `ProtectedPathMarkers`（`\huawei\`、`\hwpcmod\`、`\windows\system32\` 等），永久保护华为电脑管家全套进程（`pcmanager.exe`、`hwmirror.exe`、`hwmdccenter.exe`、`hwshareui.exe`、`welook.exe` 等）、Windows Shell、主流浏览器、IDE 与即时通讯软件。
  - 遇到 `msedgewebview2.exe` 窗口时，通过 `CreateToolhelp32Snapshot` 向上回溯父进程链，若宿主属于受保护进程则直接放行；无法读取路径的高权限/系统进程默认放行（Fail-Safe）。
  - 进程信息缓存（`ProcInfo`）采用 **15 秒 TTL + 256 条上限**，避免高频重复调用 `OpenProcess`。
- **无锁热重载与防误杀规则校验**：
  - 规则库采用不可变 `RuleSnapshot` + `Volatile.Read/Write` 原子替换，热重载零锁竞争。
  - 严格拒绝 `* | * | *` 宽泛黑名单规则；广告特征词仅使用高置信度令牌（`adpopup`、`adwnd`、`advert`、`mininews`、`newspop`、`daypop`、`toastad`、`popad`、`promownd`、`adbanner`），避免误伤含 `ad` 子串的正常软件（如 `Pad`、`Audio`）。
  - 增量**只读**消费官方 `PopWndHand.ini` 与 `pop*.log`（采用 `FileShare.ReadWrite | FileShare.Delete` 并自动识别 UTF-8 BOM / UTF-16LE / ANSI），彻底消除文件锁冲突。

### 2. `PopupGuardRecords.exe` — 拦截记录与规则管理界面（`PopupGuardRecords.cs`）

面向用户与排障人员的可视化 WinForms 界面，补齐纯静默后台缺少可观测性的短板：

- **拦截模式即时切换**：直接读写 `HKCU\Software\Huawei\PCManager\PCOptimization`：
  - `mode = 0`（关闭）：`PopUpBlockingStatus = 0, PowerfulModeStatus = 0`
  - `mode = 1`（标准拦截）：`PopUpBlockingStatus = 1, PowerfulModeStatus = 0`
  - `mode = 2`（强力拦截）：`PopUpBlockingStatus = 1, PowerfulModeStatus = 1`
- **聚合展示拦截日志**：共享只读解析 `%LOCALAPPDATA%\HwPcMod\popupguard\blocked.log`，按 `(proc, class, title, reason)` 聚合统计次数与最近触发时间，并同步读取注册表 `BlockedTimes` 总计数。
- **一键加白 / 加黑热生效**：选中任意记录可直接向 `rules.txt` 精准插入 `[allowlist]` 或 `[blacklist]` 段首（避免误插到 `[keywords]` 下），后台引擎约 **3 秒内** 自动热重载生效。
- **安全清空**：支持清空 `blocked.log` 并重置 `BlockedTimes` / `LastBlockedTime`，绝不误删用户自定义 `rules.txt`。
- **界面自身容错**：异常日志写入 `%LOCALAPPDATA%\HwPcMod\popupguard\records-ui.log`，关闭窗口即正常退出进程无僵尸残留。

### 3. `PopupGuardUserLauncher.exe` — 会话隔离与最小权限启动器（`PopupGuardUserLauncher.cs`）

解决计划任务或安装阶段误在 `Session 0` / `SYSTEM` 下拉起桌面 UI 钩子的安全隐患：

- 严格校验 `args.Length == 1`、`Environment.UserInteractive == true`、`SessionId != 0`，且当前进程 SID 必须精确匹配传入的 `<TargetUserSid>`，同时拒绝 `SYSTEM` / `LocalService` / `NetworkService`。
- 仅在缺失时原子创建默认 `config.ini`（`silent=true`、`migrated_v2=1`），**绝不预创建空壳 `rules.txt`**（交由 `PopupGuard.exe` 检测到空壳后自动填充完整内置规则集）。
- 明确退出码契约：`0` 正常、`2` 参数/会话/目标文件不合法、`3` I/O 或路径异常、`5` 权限拒绝。

---

## 三、配置文件与日志格式

数据目录位于 `%LOCALAPPDATA%\HwPcMod\popupguard\`：

- **`rules.txt` 格式**：支持 `[blacklist]`、`[aggressive]`、`[allowlist]`、`[keywords]` 四个分段，规则采用 `process|window-class|title`（支持 `*` 和 `?` 通配符）。
- **`blocked.log` 日志格式**（`PopupGuardRecords.exe` 正则解析依据）：

```text
2026-12-08 19:21:05 mode=1 pid=18420 proc=example_ad.exe class=AdPopupWnd title=今日热点推荐 rect=1520,760,1900,1040 reason=blacklist
```

---

## 四、本地编译与调试

```cmd
cmd /c src\popup-guard\build.cmd
```

产物输出至 `src\popup-guard\build\`：
- `PopupGuard.exe`
- `PopupGuardRecords.exe`
- `PopupGuardUserLauncher.exe`

隔离调试示例（不污染当前用户配置）：
```powershell
.\src\popup-guard\build\PopupGuard.exe --mutex PopupGuardDevTest --data-dir "$env:TEMP\pg-dev" --mode 1
```
