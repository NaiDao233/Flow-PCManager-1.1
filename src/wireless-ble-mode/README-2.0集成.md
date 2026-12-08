# nicpatch · 通用网卡补丁（2.0 组件）

让非瑞昱蓝牙网卡（Intel / MediaTek / Qualcomm）也能用电脑管家的**多屏协同 / 华为分享**发现。

## 一句话原理

电脑管家 `HiConnectivityService.exe` 静态导入 `RealtekBTHuawei.dll` 走瑞昱私有 HCI 发 BLE 广播。
本补丁用**同名代理 DLL** 顶替它：瑞昱网卡原样转发原厂实现，其它网卡改用 Windows 原生 BLE 广播
（`BluetoothLEAdvertisementPublisher`），因此不依赖任何厂商私有 HCI，Intel/MTK/Qualcomm/WiFi7 通用。

## 目录

```
nicpatch/
├─ src/           代理 DLL 源码（C++/C++ WinRT，CMake）
├─ docs/          逆向分析记录
├─ payload/
│  ├─ install.ps1   安装：改名原厂 DLL → 放代理 → 重启华为服务（自动请求 UAC）
│  └─ uninstall.ps1 卸载：还原原厂 DLL
├─ CMakeLists.txt
└─ README.md (本文件之外的完整说明见根目录 README.md)
```

## 安装（手动）

```powershell
# 管理员 PowerShell
.\payload\install.ps1
```

日志：`C:\ProgramData\HwNicPatch\nicpatch.log`

## 接入 2.0 安装流程

`overlay\Wireless\nicpatch\` 会随 `overlay\*` 被原样复制到安装目录 `{app}\Wireless\nicpatch\`。
要在安装时自动应用，需在 `Run-Install-V2.ps1` 成功分支里追加（示例）：

```powershell
$nicDll = Join-Path $PSScriptRoot 'Wireless\nicpatch\payload\RealtekBTHuawei.dll'
if (Test-Path $nicDll) {
    Start-Process powershell -ArgumentList @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',
        ('"{0}"' -f (Join-Path $PSScriptRoot 'Wireless\nicpatch\payload\install.ps1')),
        '-DllPath', ('"{0}"' -f $nicDll)) -Verb RunAs -Wait
}
```

> 目前**没有**自动接线：因为代理 DLL 需要先编译出来（见下），没有 DLL 时自动执行只会打日志、无副作用，
> 但会让安装流程多弹一次 UAC，得不偿失。

## 构建代理 DLL（唯一的前置依赖）

本机没有 MSVC / Windows SDK，无法在本地编译，任选其一：

1. **GitHub Actions（推荐）**：把 `src/` + `CMakeLists.txt` + `.github/workflows/build.yml` 推到仓库，
   push 后自动出 `RealtekBTHuawei.dll`（Release 产物），下载放进 `payload\`。
2. **本机装 VS 2022 Build Tools**（含 C++ 工作负载 + Windows SDK 10）后：
   ```bat
   cmake -S . -B build -A x64
   cmake --build build --config Release
   ```
   产物在 `build\Release\RealtekBTHuawei.dll`。

把产物命名为 `RealtekBTHuawei.dll` 放到 `payload\`，再运行 `install.ps1` 即完成本机实装。

## 兼容性矩阵（待实测记录）

| 网卡 | 识别 | 广播发布 | 多屏协同 | 华为分享 |
|---|---|---|---|---|
| Intel AX210（本机） | 待测 | 待测 | 待测 | 未实现 |
| MT7922 / RZ616 | 待测 | 待测 | 待测 | 未实现 |
| MT7925 / MT7927 | 待测 | 待测 | 待测 | 未实现 |
| Intel BE200 / BE213 | 待测 | 待测 | 待测 | 未实现 |
| Realtek（原厂路径） | 转发原厂 | 原厂 | 原厂 | 原厂 |
| Qualcomm | 待测 | 待测 | 待测 | 未实现 |
