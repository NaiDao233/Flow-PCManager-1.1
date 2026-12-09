# PopupGuard v2（轻量化静默弹窗拦截守卫）

本目录包含 **流光 · FLOW 1.1** 重构升级后的 **PopupGuard v2（`2.0.0.0`）** 完整源码（C# / .NET Framework 4.8），专注低占用、高准确度防误杀与默认静默无打扰。

## 核心特性

- **硬保护盾防误杀（`SafetyShield`）**：代码级永久保护华为电脑管家、多屏协同全套进程、Windows Shell、主流浏览器与即时通讯软件，并溯源 `msedgewebview2.exe` 宿主进程；结合窗口几何安全校验与精准广告令牌，避免误伤正常窗口
- **超低占用与无锁热切换**：在 `OnWinEvent` 入口前置过滤 99%+ 子控件噪声事件，使用不可变 `RuleSnapshot` + `Volatile` 原子切换，先查白名单再读窗口标题
- **只读联动官方拦截清单**：增量只读消费电脑管家原生手动拦截配置，避免文件锁冲突，并同步更新拦截计数
- **默认静默 & 最小权限**：默认静默运行不二次弹窗打扰，通过 `PopupGuardUserLauncher` 以当前登录桌面用户最小权限拉起

## 文件说明

- `PopupGuard.cs`：核心弹窗监听、白名单保护盾与拦截引擎
- `PopupGuardRecords.cs`：拦截记录查看工具
- `PopupGuardUserLauncher.cs`：用户会话最小权限启动器与 v2 配置迁移
- `build.cmd`：自动探测 `csc.exe` 一键编译 3 个可执行文件

## 编译方式

```cmd
cmd /c src\popup-guard\build.cmd
```

输出位于 `src\popup-guard\build\`。
