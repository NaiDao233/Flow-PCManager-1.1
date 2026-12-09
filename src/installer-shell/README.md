# Installer Shell（流光现代安装外壳）

本目录包含 **流光 · FLOW 1.1** 的原生 WPF 安装向导外壳源码（C# / .NET Framework 4.8），用于替代传统命令行黑窗安装体验，提供免责声明确认、SHA-256 载荷校验与安装进度展示。

## 文件说明

- `Shell.xaml` / `Shell.cs`：深色流光 WPF 安装向导界面与交互流程
- `Engine.cs`：载荷提取（`HWPCPACKAGE00002` 尾部魔数 + SHA-256 校验）、子进程启动与安装回执解析
- `SecurePackage.cs`：安全封装格式读写工具
- `BuildInfo.cs` / `AssemblyInfo.cs`：构建期自动生成的载荷哈希/长度元数据与程序集信息
- `Notice.txt`：安装前展示的免责声明与使用须知文本
- `admin.manifest`：UAC 管理员权限清单
- `Build-Shell.ps1`：使用系统内置 `csc.exe` 编译引导外壳并封装核心安装包

## 编译方式

需提前准备自备核心安装包（`Core.exe`）：

```powershell
powershell -ExecutionPolicy Bypass -File src\installer-shell\Build-Shell.ps1 `
  -CoreExe "<路径到你的Core.exe>" `
  -OutSetupExe ".\dist\Flow-1.1-Setup.exe"
```
