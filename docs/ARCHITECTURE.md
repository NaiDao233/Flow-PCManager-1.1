# 流光 · FLOW 1.1 系统架构与模块说明

> **版本定位**：`1.0` 与 `1.1` 同属 **底座版本**；`1.1` 是对 `1.0` 的底座焕新与工程收口，无 `1.x` 迭代计划，后续架构演进将直接面向 **`2.0`** 与 **`X.0`**。

---

## 1. 总体分层架构

```mermaid
flowchart TD
    subgraph UI["交互与交付层 (WPF / .NET Framework 4.8)"]
        Installer["src/installer-shell<br/>流光现代安装外壳"]
        Maint["src/maintenance-center<br/>流光维护中心 (一键巡检/诊断/双通道切换)"]
    end

    subgraph Orch["部署与治理编排层 (PowerShell 5.1)"]
        Deploy["src/deployment-scripts/installer<br/>零配置一键安装/回滚引擎 (Install-V2 / Uninstall-V2)"]
        Mods["src/deployment-scripts/mods-orchestration<br/>组件编排清单、录屏参数增强、NFC 扫码页"]
        Diag["src/deployment-scripts/diagnostics-perf<br/>全维度健康巡检、睡眠重连守护、低延迟调优"]
        WirelessPS["src/deployment-scripts/wireless-tools<br/>多网卡适配策略、P2P/BLE/分享热切换脚本"]
    end

    subgraph Native["底层无感兼容与性能层 (C11 / C++17 / MASM64 / C#)"]
        CoreId["src/core-identity-compat<br/>进程级硬件身份与远程代理 (version.dll / winHilinkSdkClient.dll)"]
        P2P["src/wireless-p2p-wificx<br/>WiFiCx P2P 虚拟网卡规范化代理 (RealtekWiFi.dll)"]
        BLE["src/wireless-ble-mode<br/>BLE Multi-Adv 广播代理与模式切换"]
        GPU["src/tablet-gpu-bypass<br/>平板协同 GPU 内存级兼容与网络守卫 (wtsapi32.dll)"]
        Share["src/starriver-share<br/>星河互联 · 华为分享局域网兼容通道"]
        Popup["src/popup-guard<br/>轻量化弹窗与干扰治理守卫"]
    end

    subgraph Media["开源发布可视化引擎"]
        Promo["src/promo-studio<br/>WebGL2 GLSL 流体极光宣传片渲染与音频合成管线"]
    end

    Installer --> Deploy
    Maint --> Diag
    Maint --> WirelessPS
    Maint --> Share
    Deploy --> Mods
    Deploy --> Native
```

---

## 2. 十大核心自研模块详解

### 2.0 `src/core-identity-compat` — 进程级硬件身份兼容层（C11）
- **定位**：非官方设备运行电脑管家全套协同与硬件特性的最底层进程内兼容层（`version.dll` / `HwPcModHook.dll` / `winHilinkSdkClient.dll`）。
- **核心设计**：
  - **零系统污染**：仅作用于加载该应用本地代理的目标进程，不写 BIOS/UEFI，不改全局系统注册表，外部进程始终看到真实硬件；
  - **零硬编码真实序列号**：`smbios_blob.h` 仅保留脱敏模板（`TEMPLATE00000000`），运行期由 `identity_core.h` 通过纯 C SHA-256 基于每台宿主机的 SMBIOS UUID 或 `MachineGuid` 确定性派生唯一 16 位序列号与 RFC4122 UUID v8；
  - **无递归与无轮询线程**：启动阶段直接解析 `kernelbase.dll` 真实函数指针，并通过 `LdrRegisterDllNotification` 动态刷新模块 IAT。

### 2.1 `src/installer-shell` — 现代流光安装向导（C# / WPF）
- **定位**：替代传统黑框脚本，提供原生深色流光视觉的安装入口，内嵌免责声明勾选确认、进度条回传与 SHA-256 载荷校验。
- **核心文件**：`Shell.xaml`、`Shell.cs`、`Engine.cs`、`SecurePackage.cs`、`Build-Shell.ps1`。
- **关键特性**：
  - 支持将引导器与安装包封装为单文件自解压结构（尾部追加 `SHA-256 + Length + HWPCPACKAGE00002` 魔数）；
  - 不使用慢速整包解密，启动即校验并进入安装流程，实现**零繁琐配置、安装即用**。

### 2.2 `src/maintenance-center` — 流光维护中心（C# / WPF）
- **定位**：面向日常使用与排障的一站式控制中枢。
- **核心能力**：
  - **系统健康巡检**：实时检查服务状态、无线网卡 P2P/BLE 能力、多屏协同链路与关键组件完整性；
  - **一键桌面诊断包**：自动采集系统环境、网络拓扑、日志与关键注册表摘要并打包，便于精准定位问题；
  - **无线与性能调优**：一键切换多网卡兼容模式、重置僵尸 `192.168.137.1` SoftAP、优化网络与连接延迟；
  - **分享双通道热切换**：在“原生华为分享”与“兼容通道（星河互联）”之间无感切换，无需重装；
  - **安全回滚与卸载**：支持按备份快照一键恢复。

### 2.3 `src/wireless-p2p-wificx` — 通用 WiFiCx P2P 兼容代理（C++17）
- **定位**：解决大量现代 Windows 11 WiFiCx 架构无线网卡（如 Intel BE200 / BE213 / AX 系列、Qualcomm FastConnect 6900/7800、MediaTek MT7922/MT7925、Realtek 主流型号等）在创建 Wi-Fi Direct SoftAP 后，虚拟网卡描述字段不再包含传统 `Microsoft Wi-Fi Direct Virtual Adapter` 字符串，导致多屏协同或无线传输识别失败的问题。
- **技术原理**：
  - 通过应用本地代理（`RealtekWiFi.dll` 导出序数完整转发至 `RealtekWiFi_orig.dll`），在内存层面精准识别活跃的 `192.168.137.1` SoftAP 或 LAA 虚拟端口；
  - 仅在原生 MS WFD 虚拟适配器缺失时规范化适配器描述；对已有原生 MS WFD 或旧版驱动的机型保持零干预；
  - 自动跳过 VPN 虚拟网卡（如 aTrust / VMware / EasyTier）防止误判。
  - 内置 `intel_ble_fallback.h` 与独立单元测试 `test_proxy.cpp`。

### 2.4 `src/wireless-ble-mode` — BLE 多广播代理（C++17 / CMake，实验性探索模块）
- **定位**：早期针对非瑞昱蓝牙控制器多实例 BLE 广播（Multi-Adv）差异设计的进程内代理实验框架。**注：1.1 实际生产环境的多网卡兼容主力由 `src/wireless-p2p-wificx`（`RealtekWiFi.dll`）与 `src/tablet-gpu-bypass/net_guard.h` 承担**，本模块作为技术探索与逆向参考保留，后续将在 `2.0` 中统一收编重构。
- **独立文档**：详见 [src/wireless-ble-mode/README.md](../src/wireless-ble-mode/README.md) 与 [REVERSE-ENGINEERING.md](../src/wireless-ble-mode/docs/REVERSE-ENGINEERING.md)。
- **协议**：GNU AGPL v3.0。

### 2.5 `src/tablet-gpu-bypass` — 平板协同 GPU 内存兼容与跨进程网络守卫（C++17 / MASM64）
- **定位**：解决非华为笔记本/台式机在平板扩展屏/镜像协同下的显卡白名单限制与多网卡网络干扰。
- **核心设计**：
  - 使用 CFG（Control Flow Guard）启用的应用本地 `wtsapi32.dll` 代理（含 `wts_thunks.asm` 完整转发），严格遵循**零修改官方签名二进制**；
  - `net_guard.h` 在跨进程层面过滤 VPN/虚拟网卡干扰，并将活跃 WiFiCx SoftAP 正确归类为 P2P 通道。

### 2.6 `src/starriver-share` — 星河互联 · 华为分享局域网兼容通道（C# / .NET）
- **定位**：当部分网卡硬件不支持原生 P2P 华为分享，或跨 HarmonyOS 5 / 6 / 7 版本出现协议握手机制差异时，提供稳定可用的局域网高速传输备选通道，与原生通道并存并支持一键切换。
- **子模块**：
  - `HwShareX.Core`：CoAP 局域网设备发现、内嵌无依赖二维码生成器、局域网地址过滤（自动排除 `192.168.137.1` SoftAP）、传输状态机；
  - `HwStarRiverWorker`：后台常驻接收与发送弹窗工作进程；
  - `HwShareX.App` / `HwShareX.Cli`：桌面交互与命令行调试工具。
- **致谢**：部分协议互操作参考开源项目 `SoulLinkIly/HiShare`（PolyForm Noncommercial License 1.0.0），仅限个人非商业学习研究。

### 2.7 `src/popup-guard` — PopupGuard v2 静默弹窗拦截引擎（C# / .NET Framework 4.8）
- **定位**：在 1.1 中全面重构为 v2（`2.0.0.0`），兼顾低占用、零误杀与默认静默无打扰，提供 `build.cmd` 一键独立编译。
- **核心优化**：
  - **不可绕过硬保护盾（`SafetyShield`）**：代码级保护华为电脑管家、多屏协同全套进程、Windows Shell、主流浏览器与即时通讯工具，并自动识别 `msedgewebview2.exe` 宿主进程，结合 `IsSafePopupGeometry` 窗口几何安全校验与精准广告令牌，避免误伤正常窗口；
  - **超低占用与无锁热重载**：`OnWinEvent` 入口前置过滤 `idObject != 0 || idChild != 0` 丢弃 99%+ 子控件事件噪声；采用不可变 `RuleSnapshot` + `Volatile.Read/Write` 原子交换，先查缓存进程白名单再读窗口标题；
  - **只读联动官方手动拦截清单**：增量只读消费电脑管家 `PopWndHand.ini` 与 `pop*.log`，绝不反向写入防锁冲突，同时同步更新原生 `BlockedTimes` 计数；
  - **默认静默 & 最小权限**：内置 `migrated_v2=1` 自动迁移至 `silent=true` 静默无打扰模式，通过 `PopupGuardUserLauncher` 以登录会话 `LeastPrivilege + InteractiveToken` 运行。

### 2.8 `src/deployment-scripts` — 全链路部署、录屏增强与运维编排（PowerShell 5.1）
- `installer/`：`Install-V2.ps1` / `Uninstall-V2.ps1` / `Uninstall-Maintenance.ps1`，支持全流程事务式备份与异常自动回滚；
- `mods-orchestration/`：模块化组件编排，包含：
  - `welook-engine/`：录屏管线编排与回滚脚本（配合高规格编码管线突破官方录屏帧率与码率上限，最高支持 **4K 120FPS / 100 Mbps**）；
  - `nfcqr/`：桌面端 NFC 扫码连接页面增强；
  - `stabilizer/`、`update-lock/`、`bios-guard/`、`collaboration-unlock/`、`driver-unlock/` 等原子化脚本；
- `diagnostics-perf/`：`Reconnect-Guard.ps1`（休眠唤醒后自动清理僵尸 SoftAP 防卡死）、性能模式与一键健康巡检；
- `wireless-tools/`：P2P 一键修复、BLE 模式切换、双通道分享切换与多网卡诊断工具。

### 2.9 `src/promo-studio` — WebGL2 发布宣传片渲染引擎（HTML5 / GLSL / Node.js / Python）
- **定位**：完全由代码驱动的 1080p@60fps 旗舰级发布宣传片制作管线（无需 PR/AE）。
- **组成**：
  - `promo.html`：WebGL2 GLSL 暗夜流光液态丝绸着色器 + 3D 透视交互动效 + 精确到毫秒的时间轴驱动（`window.renderAt(t)`）；
  - `synth_audio.py`：纯 Python 合成 48kHz 立体声 134 BPM 电子管弦原声带（含片尾静默反转彩蛋）；
  - `render_video.mjs`：通过 Chrome DevTools Protocol 逐帧精准截图并管道直送 FFmpeg 编码为高质量 H.264 MP4。

---

## 3. 演进路线（为什么没有 `1.x`）

| 阶段 | 定位 | 说明 |
| :--- | :--- | :--- |
| **1.0** | 初始底座版本 | 验证非官方设备运行兼容性、无改签名架构与基础增强链路 |
| **1.1（本仓库）** | **底座焕新版本** | 全面重构安装外壳、维护中心、4K120 录屏管线、多屏协同/双通道分享与多品牌主流网卡适配，并正式开源 |
| **2.0** | **下一代架构版本** | 跳过 `1.x` 碎片化修补，面向新内核与新协议重构更轻量、解耦的次世代底座 |
| **X.0** | **远期愿景** | 探索跨生态、更开放的无缝协同形态 |
