# Installer Shell（流光现代安装外壳）

本目录包含 **流光 · FLOW 1.1** 的原生 WPF 引导安装外壳完整源码（C# / `.NET Framework 4.8`，零第三方 NuGet 依赖）。外壳负责在拉起底层 Inno Setup + PowerShell 编排引擎前，提供深色流光向导界面、免责声明强确认、流式载荷校验与防“假成功”双重回执判定。

> 底层 PowerShell 安装/卸载引擎位于 [`src/deployment-scripts/installer`](../deployment-scripts/installer)。

---

## 一、封装结构与启动时序

```mermaid
flowchart TD
    Start["用户双击 Flow-1.1-Setup.exe"] --> Mutex["校验单实例互斥体\nLocal\\HwPcMod.ModernSetup.V2"]
    Mutex --> Verify["可选 Distribution 验签\n(SecurePackage.OpenVerified)"]
    Verify --> UI["展示 WPF 向导 + 免责弹层\n(Shell.xaml / Notice.txt)"]
    UI -->|用户勾选并点击安装| Extract["Engine.cs 流式解包尾部载荷\n校验 56B 尾部 (SHA-256 + Length + Magic)"]
    Extract --> Run["静默启动 Core.exe\n/SP- /VERYSILENT /V1RUN=<32-hex> /LOG=..."]
    Run --> Receipt["双重回执校验\nInno 日志 HWPCMOD-V1|<run>|OK|0|<reboot>\n+ Run-Install-V2.ps1 install-v2-exit.txt"]
    Receipt -->|成功| Done["展示完成页，支持一键拉起维护中心"]
    Receipt -->|失败| Fail["拦截假成功，展示诊断与日志路径"]
```

---

## 二、核心技术细节

### 1. `HWPCPACKAGE00002` 零开销尾部封装格式（`Build-Shell.ps1` / `Engine.cs`）
- `Build-Shell.ps1` 编译引导壳 `Bootstrap.exe` 后，将核心安装包 `Core.exe` 直接二进制拼接在其后，并在文件末尾追加 **56 字节** 定长校验尾：
  - `[0..31]`：32 字节 `Core.exe` 原始 SHA-256 摘要
  - `[32..39]`：8 字节 Little-Endian `Int64` 载荷长度
  - `[40..55]`：16 字节 ASCII 魔数 `HWPCPACKAGE00002`
- 运行期 `Engine.cs` 边流式释放（1 MiB 缓冲）边增量计算 `SHA256.TransformBlock`，与编译期注入 `BuildInfo.cs` 的 `PayloadLength` / `PayloadHash` 双重比对；任何截断、篡改或磁盘写入异常都会在 `finally` 中自动清理半成品文件。

### 2. 杜绝 Inno Setup“假成功”的双重回执协议
- Inno Setup `[Run]` 段默认不向父进程透传子脚本真实退出码。`InstallerEngine.StartCore()` 为每次安装生成唯一 32 位小写十六进制 `/V1RUN=<run>` 标识，并在安装结束后使用正则严格校验 Inno 日志中的回执行：`HWPCMOD-V1|<run>|OK|0|<reboot>`。
- 结合 `Run-Install-V2.ps1` 写入的 `install-v2-exit.txt`，确保 `Install-V2.ps1` 任意步骤失败（如组件断言失败 `exit 4`）都会被外壳准确捕获。

### 3. 进程退出码契约（`Shell.cs`）

| 退出码 | 含义 |
| :--- | :--- |
| `0` | 安装完成或用户正常关闭向导 |
| `1` | WPF 安装界面初始化异常 |
| `2` | 检测到已有安装实例正在运行（互斥体冲突） |
| `13` | Distribution 分发模式下安装包完整性校验失败 |

---

## 三、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `Shell.xaml` / `Shell.cs` | 深色流光 WPF 向导、免责声明强确认交互、实时进度与一键拉起 `HwPcModMaintenance.exe --appdir` |
| `Engine.cs` | `HWPCPACKAGE00002` 流式解包校验、Core 句柄锁定（`HoldCore`）、静默拉起与回执正则解析 |
| `SecurePackage.cs` | 加密/签名分发封装校验实现（`BuildInfo.Distribution = true` 时启用） |
| `BuildInfo.cs` / `AssemblyInfo.cs` | 构建期生成的载荷哈希/长度常量与程序集元数据 |
| `Notice.txt` | 内嵌免责声明、使用须知与开源致谢文本 |
| `admin.manifest` | `requireAdministrator` UAC 提权清单 |
| `Build-Shell.ps1` | 调用系统内置 `.NET Framework 4.8 csc.exe` 编译引导壳并完成二进制封装 |

---

## 四、本地编译与封装

需提前准备自备核心安装包（`Core.exe`）：

```powershell
powershell -ExecutionPolicy Bypass -File src\installer-shell\Build-Shell.ps1 `
  -CoreExe "<路径到你的Core.exe>" `
  -OutSetupExe ".\dist\Flow-1.1-Setup.exe"
```
