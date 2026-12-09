# Wireless BLE Mode（HwNicPatch · 实验性 BLE 多广播代理）

> [!NOTE]
> **1.1 模块定位说明**：本模块为早期针对非瑞昱蓝牙控制器多实例 BLE 广播差异设计的**实验性探索框架**。在 **流光 · FLOW 1.1** 实际运行环境中，多品牌无线网卡适配的主力生效模块为 [`src/wireless-p2p-wificx`](../wireless-p2p-wificx)（`RealtekWiFi.dll`）与 [`src/tablet-gpu-bypass/net_guard.h`](../tablet-gpu-bypass)；本模块作为逆向研究与技术参考保留，后续将在 `2.0` 架构中统一收编。

让**非瑞昱蓝牙网卡**（Intel / MediaTek / Qualcomm / 其它）探索通过 Windows 原生 WinRT 蓝牙栈转发华为电脑管家 `RealtekBTHuawei.dll` BLE 广播的代理实现。

> 开源协议：**AGPL-3.0-or-later**（见仓库根目录 `LICENSE`）
> 状态：代码框架与 CMake 构建完整，属于实验性/探索参考模块（详见「当前状态」）

---

## 1. 问题是什么

华为电脑管家的连接服务 `HiConnectivityService.exe` **静态导入**了瑞昱为华为定制的
`RealtekBTHuawei.dll`（导出 `RtkApplSendAdv` 等 8 个函数），通过瑞昱蓝牙驱动的私有
IOCTL 下发 BLE 广播，用来让手机发现电脑。

- 非瑞昱网卡上，这些函数必然失败 → 手机搜不到电脑 → 多屏协同/华为分享不可用；
- 该 DLL 只依赖 `KERNEL32` 的 `CreateFileW`/`DeviceIoControl`，**没有任何通用性**。

已有的社区补丁（`shugen002/PCManager-MTK-Patch`）用 `winmm.dll` 注入 + inline hook，
把瑞昱 HCI 命令翻译成 MT7922 的厂商命令。它的局限（作者自述）：只支持 MT7922/马甲、华为分享不支持。

## 2. 本项目的做法（自研，不注入）

**用同名代理 DLL 替换 `RealtekBTHuawei.dll` 本身**，在代理内部按网卡厂商分流：

```
HiConnectivityService.exe
   └─ RealtekBTHuawei.dll  ← 我们的代理
        ├─ 网卡是瑞昱 → 转发给 RealtekBTHuawei.orig.dll（原厂，功能零损失）
        └─ 其它网卡   → Windows 原生 BLE 广播
                         (Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementPublisher)
```

优点：

- **不需要注入、不改系统文件、不 Hook**，只替换一个厂商 DLL；
- 走 Windows 蓝牙栈，**与网卡厂商无关**：Intel AX2xx/BE2xx、MediaTek MT7921/7922/7925/7927、
  Qualcomm、Realtek 以及 WiFi 7 网卡（BE200/BE213 等）同样适用；
- 解析不了的数据有 hexdump 兜底，便于继续适配华为的私有 AD 结构。

```
src/
├─ proxy_bt.cpp     RealtekBTHuawei.dll 的 8 个导出（分流 + 通用实现）
├─ forwarder.cpp/h  加载并转发到 RealtekBTHuawei.orig.dll
├─ ad_parse.cpp/h   HCI 广播数据（AD structures）解析
├─ ble_backend.cpp  WinRT 广播后端（C++/WinRT）
├─ common.cpp/h     网卡厂牌探测（SetupAPI）+ 日志
└─ RealtekBTHuawei.def  导出表（名称必须与原厂一致）
installer/
├─ install.ps1      替换 DLL + 重启华为服务
└─ uninstall.ps1    还原原厂 DLL
docs/
└─ REVERSE-ENGINEERING.md   逆向过程与实测结论（导入表、导出签名、数据流）
```

## 3. 当前状态

| 项 | 状态 |
|---|---|
| 逆向结论（DLL 名、导出、签名、调用方式） | ✅ 已完成，见 `docs/REVERSE-ENGINEERING.md` |
| 代理 DLL 框架（分流 / 转发 / 日志） | ✅ 代码完成 |
| WinRT 广播后端 | ✅ 代码完成，**待真机验证** |
| AD 数据解析 | ✅ 支持 Flags / 名称 / 16-bit UUID / 128-bit UUID / 厂商数据 / Service Data |
| 安装/卸载脚本 | ✅ 完成 |
| 多屏协同发现 | ⏳ 需真机联调（抓 `RtkApplSendAdv` 的真实数据后校准） |
| 华为分享 | ⏳ 未实现（依赖经典蓝牙 GATT + WiFi P2P，路线见第 6 节） |
| 2.0 / 1.1 包集成 | ⏳ 仅提供脚本接口，尚未接线 |

> 说明：本仓库在开发机（无 Windows SDK）上无法编译验证，构建交给 GitHub Actions
> （`windows-latest` 自带 MSVC + Windows SDK）。

## 4. 构建

需要 VS 2022（含 C++/WinRT）+ Windows SDK + CMake ≥ 3.20。

```bat
cmake -S . -B build -A x64
cmake --build build --config Release
```

产物：`build\Release\RealtekBTHuawei.dll`。推 `v*` 标签会自动发布到 Release。

## 5. 安装 / 卸载

```powershell
# 管理员 PowerShell
.\installer\install.ps1                      # 默认装到 C:\Program Files\Huawei\PCManager
.\installer\install.ps1 -PcManagerDir "D:\Program Files\Huawei\PCManager"
.\installer\uninstall.ps1
```

安装脚本会：
1. 依次停止 `HwDistributedMainService` / `HwPCCoreService` / `MBAMainService` / `HMSCoreService` / `HiConnectivityService`；
2. 把原厂 `RealtekBTHuawei.dll` 改名为 `RealtekBTHuawei.orig.dll`（并备份到 `C:\ProgramData\HwNicPatch\backup`）；
3. 放入代理 DLL；
4. 重启 `HiConnectivityService`。

日志：
- 安装：`C:\ProgramData\HwNicPatch\install.log`
- 运行：`C:\ProgramData\HwNicPatch\nicpatch.log`（含网卡厂牌、AD 数据 hexdump、发布结果）

## 6. 路线图

1. **真机校准多屏协同**：装好后用手机端「多屏协同」扫描，观察 `nicpatch.log` 里
   `RtkApplSendAdv` 的 AD 数据是否被 WinRT 正确发布（`status=Started`）。
   若手机仍搜不到，需要把华为的私有 AD 结构（厂商数据/Service Data）映射到 WinRT 的
   `ManufacturerData` / `DataSections`，必要时补 GATT 服务端。
2. **华为分享**：需要经典蓝牙 GATT 服务端 + WiFi P2P。
   - GATT 服务端：`Windows.Devices.Bluetooth.GenericAttributeProfile.GattServiceProvider`
   - WiFi P2P：`Windows.Devices.WiFiDirect.WiFiDirectAdvertisementPublisher`
   - 这部分要替换 `RealtekWiFi.dll`（同样用同名代理转发，`IHV_*` 与 ord 68–77）。
3. **兼容性矩阵**：MT7925 / MT7927 / BE213 / Intel 201 / MT7922 / RZ616 逐型号记录结果。
4. **集成进 1.1 / 2.0**：把 `installer\install.ps1` 挂到安装流程末尾（失败不阻断主流程）。

## 7. 参考与致谢

- 启发自 `shugen002/PCManager-MTK-Patch`（AGPL-3.0）的「替换瑞昱路径」思路，
  但实现完全不同：本项目不注入、不 Hook、不依赖厂商 HCI，改用 Windows 原生 BLE 广播。
- 华为电脑管家 © 华为技术有限公司；本项目只替换一个厂商适配 DLL，不修改、不重新分发华为的任何文件。

## 8. 许可

AGPL-3.0-or-later。任何修改后通过网络提供服务的形式也必须开源。
