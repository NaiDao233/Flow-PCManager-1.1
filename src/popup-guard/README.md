# PopupGuard v2（轻量化静默弹窗拦截守卫）

本目录包含 **流光 · FLOW 1.1** 重构升级后的 **PopupGuard v2（`2.0.0.0`）** 完整源码（C# / .NET Framework 4.8），专注极低后台占用、高准确度防误杀与默认静默运行。

## 一、核心架构与防误杀机制（`PopupGuard.cs`）

1. **入口前置降噪（`OnWinEvent`）**
   - 监听 `EVENT_OBJECT_SHOW (0x8002)`，在回调入口第一时间过滤 `idObject != 0 || idChild != 0` 的事件，直接丢弃 99% 以上子控件与菜单重绘噪声，避免无谓的跨进程句柄查询。
2. **进程缓存与无锁热重载**
   - `ProcInfo` 缓存采用 **15 秒 TTL + 256 条容量上限**；规则库采用不可变 `RuleSnapshot` + `Volatile` 原子指针切换，热重载期间零锁竞争。
   - 严格遵循“先判会话与进程白名单，再读窗口标题”顺序，读取标题时使用 `SendMessageTimeout(..., 80ms)` 防止被无响应窗口卡死。
3. **硬保护盾（`SafetyShield`）与 WebView2 宿主溯源**
   - 内置代码级不可绕过白名单 `ProtectedExes`，永久保护华为电脑管家（`pcmanager.exe`）、多屏协同全套进程（`hwmirror.exe` / `hwmdccenter.exe` / `hwshareui.exe`）、Windows Shell（`explorer.exe` / `startmenuexperiencehost.exe`）、主流浏览器与通讯软件。
   - 遇到 `msedgewebview2.exe` 窗口时，通过 `CreateToolhelp32Snapshot` 向上回溯最多 4 层父进程链（`GetProcessChain`），若宿主命中保护列表则直接放行。
4. **几何安全校验、只读联动与最小权限**
   - 结合 `GetWindowRect` 窗口尺寸校验并禁用宽泛 `"ad"` 与 `* | * | *` 通配规则；
   - 增量**只读**消费电脑管家原生 `PopWndHand.ini` 与 `pop*.log`，消除文件锁冲突并同步更新拦截计数；
   - 通过 `PopupGuardUserLauncher.exe` 以当前登录桌面用户最小权限静默拉起，不弹出多余提示窗。

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `PopupGuard.cs` | 核心窗口事件监听、硬保护盾、无锁规则快照与拦截引擎 |
| `PopupGuardRecords.cs` | 拦截记录查看工具 |
| `PopupGuardUserLauncher.cs` | 当前用户会话最小权限启动器与 v2 配置迁移 |
| `build.cmd` | 自动探测 Roslyn / `.NET Framework 4.8 csc.exe` 一键编译 |

## 三、编译方式

```cmd
cmd /c src\popup-guard\build.cmd
```

输出位于 `src\popup-guard\build\`：`PopupGuard.exe`、`PopupGuardRecords.exe`、`PopupGuardUserLauncher.exe`。
