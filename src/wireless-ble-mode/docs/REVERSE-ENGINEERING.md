# 逆向分析记录（华为电脑管家 · 蓝牙/WiFi 能力路径）

> 被测版本：电脑管家 14.0.7.310 / 15.x（`C:\Program Files\Huawei\PCManager`）
> 分析时间：2026-11-24

## 1. 关键进程与模块

| 模块 | 作用 |
|---|---|
| `HiConnectivityService.exe`（1.83 MB） | 华为「连接服务」：BLE 广播/扫描、GATT、WiFi P2P，是多屏协同与华为分享的发现层 |
| `RealtekBTHuawei.dll`（320 KB） | 瑞昱为华为定制的 **LE 广播** 实现（PDB 路径 `D:\SVN\5.0forhuawei\LEComm\...`） |
| `RealtekWiFi.dll`（2.2 MB） | 瑞昱 WiFi IHV 扩展（`IHV_*` 系列导出），PC 管家按序号 68–77 使用 |
| `libbtframework.dll` / `libwifi_sdk.dll` | 华为自己的蓝牙/WiFi 框架 |

## 2. HiConnectivityService 对瑞昱的静态依赖

导入表（节选）：

```
RealtekBTHuawei.dll   RtkApplOpenDevice, RtkApplCloseDevice,
                      RtkApplSendAdv, RtkApplCloseAdv,
                      RtkSendHciLeSetMultiAdvParam
RealtekWiFi.dll       ord68 … ord77
BluetoothApis.dll     BluetoothFindFirstRadio / BluetoothGetRadioInfo …
wlanapi.dll           WlanOpenHandle / WlanQueryInterface / WlanRegisterNotification …
```

结论：**电脑管家无条件加载 `RealtekBTHuawei.dll`**（静态导入，不是按网卡选择），
所以非瑞昱网卡上这条 LE 广播路径会失败 —— 这正是「多屏协同/华为分享搜不到设备」的直接原因。

## 3. RealtekBTHuawei.dll 导出表（官方 DLL 实测）

| 序号 | 名称 | 从反汇编推断的签名 |
|---|---|---|
| 1 | `RTKStartWatchHciConnCompEvent` | `int (void* cb)`；成功 0，失败 `0xFFFFFF9C` |
| 2 | `RTKStartWatchHciDisconnEvent` | `int (void* cb)`；同上 |
| 3 | `RTKStopWatchHciEvent` | `int (void)` |
| 4 | `RtkApplCloseAdv` | `int (uint8_t advHandle, void* ctx)`（`movzx ebx,cl` / `mov rdi,rdx`） |
| 5 | `RtkApplCloseDevice` | `int (HANDLE dev)`（`cmp rbx,-1` 后 CloseHandle） |
| 6 | `RtkApplOpenDevice` | `int (void* cfgOrHandle)`（内部保存全局设备句柄） |
| 7 | `RtkApplSendAdv` | `int (uint8_t advHandle, void* data, size_t len, int a4, void* a5, int a6)`（6 个参数，第 5/6 个从栈上取：`[rsp+0xA0]`、`[rsp+0xA8]`） |
| 8 | `RtkSendHciLeSetMultiAdvParam` | `int (void* ctx, uint8_t* param, ...)`；函数内读 `param[0x15]` 并 `dec` 后比 3 → 推测 `param` 是 HCI `LE_Set_Advertising_Parameters` 之类的结构体指针 |

> 这些签名是用导出函数自身的反汇编推出来的（`movzx ebx,cl`、`mov rdi,rdx`、`[rsp+0xA0]` 取参等），
> 足够写代理转发；如需精确到字段，需要进一步对 `RtkApplSendAdv` 的 data 缓冲区做动态抓取。

## 4. 数据流（推断）

```
华为协议栈(HiConnectKit::BleCore)
   └─ 组 Huawei 广播载荷 (AD structures / HCI LE Set Adv Data)
        └─ RtkApplSendAdv(handle, data, len, ...)   ← 瑞昱私有: 走 Realtek 驱动 IOCTL
             └─ 蓝牙控制器发出 BLE 广播
手机(华为)扫描到广播 → 通过 BLE GATT 连接 → 交换 WiFi P2P 信息 → 拉起多屏协同
```

`RealtekBTHuawei.dll` 的导入只有 `KERNEL32`（`CreateFileW`/`DeviceIoControl`）和 `ADVAPI32`（ETW），
说明它就是**直接对瑞昱蓝牙驱动的设备接口发 IOCTL**，没有通用性 —— 这就是必须替换它的原因。

## 5. 我们和参考实现的区别

参考项目 `shugen002/PCManager-MTK-Patch` 的做法：
- 往 PC 管家目录塞一个 `winmm.dll` 代理，注入 `HiConnectivityService.exe`；
- 在 `RealtekBTHuawei.dll` 的调用点做 inline hook；
- 把瑞昱的 HCI 命令**翻译成 MT7922 的厂商 HCI 命令**，通过 MTK 驱动发出去。
- 局限（作者自述）：只对 MT7922/马甲型号生效；华为分享不支持；依赖具体网卡驱动。

本项目的做法（自研）：
- **直接替换 `RealtekBTHuawei.dll` 本身**（同名代理 DLL，不需要注入，不改任何系统组件）；
- 代理内部按网卡厂商分流：
  - 瑞昱 → 原样转发给改名后的 `RealtekBTHuawei.orig.dll`（零功能损失）；
  - Intel / MediaTek / Qualcomm / 其它 → 走 **Windows 原生 BLE 广播 API**
    （`Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementPublisher`），
    由系统蓝牙栈下发广播，**不依赖任何厂商私有 HCI**。
- 因为用的是系统 API，WiFi 7 网卡（BE200/BE213/MT7925/MT7927 等）同样适用，只要系统蓝牙栈支持广播。

## 6. 已确认的环境事实

- 本机（开发机）：Intel AX210（USB\VID_8087&PID_0032 蓝牙）—— 属于目标网卡之一。
- 用户反馈的网卡：MT7925、MT7927、BE213、Intel 201、MT7922、RZ616 Wi-Fi 6E 160MHz。
- 电脑管家目录：`C:\Program Files\Huawei\PCManager`；服务名 `HiConnectivityService`。
- 相关服务：`HiConnectivityService`、`HwDistributedMainService`、`HwPCCoreService`、`MBAMainService`、`HMSCoreService`（互相唤起）。

## 7. 验证方法

1. 编译出 `RealtekBTHuawei.dll`（代理）与 `RealtekWiFi.dll`（转发代理）。
2. 安装脚本：把原 DLL 改名为 `*.orig.dll`，放入代理 DLL。
3. 重启 `HiConnectivityService`，看日志 `C:\ProgramData\HwNicPatch\nicpatch.log`：
   - `vendor=Intel` / `vendor=MediaTek` 等
   - `SendAdv` 的原始 AD 数据 hexdump
   - WinRT 广播发布是否成功（`publisher.Start()` 的 HRESULT）
4. 手机端打开「多屏协同」扫描，看能否发现电脑。
