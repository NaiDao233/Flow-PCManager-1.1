# Installer Shell（流光现代安装外壳）

本目录包含 **流光 · FLOW 1.1** 的原生 WPF 引导安装外壳源码（C# / .NET Framework 4.8），用于在执行底层 Inno Setup + PowerShell 编排前提供深色流光向导界面、免责声明确认与载荷完整性校验。

## 一、载荷封装格式与双重回执协议

### 1. `HWPCPACKAGE00002` 二进制封装（`Build-Shell.ps1` / `Engine.cs`）
- `Build-Shell.ps1` 编译引导壳 `Bootstrap.exe` 后，将核心安装包 `Core.exe` 直接追加在其后，并在文件末尾写入 56 字节校验尾：
  `[32B Core SHA-256] + [8B Int64 CoreLength] + [16B "HWPCPACKAGE00002"]`。
- 运行期 `Engine.cs` 流式读取并校验 `BuildInfo.PayloadLength` 与 `BuildInfo.PayloadHash`（释放与校验同步完成，无额外解密开销），确保文件未被截断或损坏；同时通过 `Local\HwPcMod.ModernSetup.V2` 互斥体防止重复启动。

### 2. 杜绝“假成功”的双重回执判定
- Inno Setup `[Run]` 段默认不向外壳暴露子进程真实退出码。`InstallerEngine.StartCore()` 为每次安装生成唯一 32 位十六进制 `/V1RUN=<run>` 标识，并在安装完成后严格匹配 Inno 日志中的 `HWPCMOD-V1|<run>|OK|0|<reboot>` 回执正则，同时核对 `Run-Install-V2.ps1` 写入的 `install-v2-exit.txt`，确保 `Install-V2.ps1` 任何环节报错（如 `exit 4`）都会被外壳准确拦截并提示诊断日志路径。

## 二、文件清单

| 文件 | 职责说明 |
| :--- | :--- |
| `Shell.xaml` / `Shell.cs` | 深色流光 WPF 安装向导、免责弹层交互、实时进度与一键启动维护中心 |
| `Engine.cs` | `HWPCPACKAGE00002` 流式解包校验、子进程启动与回执正则解析 |
| `SecurePackage.cs` | 加密/签名分发封装格式读写实现 |
| `BuildInfo.cs` / `AssemblyInfo.cs` | 构建期生成的载荷元数据与程序集信息 |
| `Notice.txt` | 安装前展示的完整免责声明、使用须知与开源致谢 |
| `admin.manifest` | `requireAdministrator` UAC 权限清单 |
| `Build-Shell.ps1` | 使用系统内置 `.NET Framework 4.8 csc.exe` 编译并封装 |

## 三、编译命令

需提前准备自备核心安装包（`Core.exe`）：

```powershell
powershell -ExecutionPolicy Bypass -File src\installer-shell\Build-Shell.ps1 `
  -CoreExe "<路径到你的Core.exe>" `
  -OutSetupExe ".\dist\Flow-1.1-Setup.exe"
```
