# Tablet GPU Bypass & Network Guard（签名安全纯内存兼容与跨进程网络守卫）

本目录包含 **流光 · FLOW 1.1** 的统一签名安全纯内存兼容代理（C++17 + MASM64，应用本地 `wtsapi32.dll`，全链路启用 `/guard:cf` Control Flow Guard）。

> 独立部署与一键还原脚本见 [`src/deployment-scripts/identity-collab/tablet-gpu-bypass`](../deployment-scripts/identity-collab/tablet-gpu-bypass)。

---

## 一、核心架构：为什么选择 CFG 代理而非修改磁盘 DLL

1. **消除 `-903` 协同校验超时**：电脑管家协同链路会在运行期校验 `MultiMediaCodec.dll`、`libsoftbus_*.dll`、`libnstackx_util.dll` 等核心模块的数字签名（`VerifyMirrorPEFiles`）。任何对磁盘文件的二进制修改都会导致签名失效并触发 `-903` 错误。本模块通过应用本地 `wtsapi32.dll` + MASM64 转发桩（`wts_thunks.asm`、`wts_exports.inc`）完整透传系统 WTS API，使所有官方 DLL 在磁盘上保持 **100% 原版有效签名**。
2. **按进程能力掩码精准注入（`DetectProcessFlags`）**：通过 `LdrRegisterDllNotification` 响应模块加载，避免在无关进程中执行钩子：

| 目标进程 | 启用能力掩码 | 说明 |
| :--- | :--- | :--- |
| `PCManager.exe` | `kProcGpuBypass \| kProcNetGuard \| kProcCursorFix` | 平板显卡兼容 + 网络守卫 + 光标回弹修复 |
| `HwExScreen.exe` / `HwMdcCenter.exe` | `kProcGpuBypass \| kProcNetGuard` | 平板扩展屏/协同中心兼容 + 网络守卫 |
| `HwDistributedMainService.exe` | `kProcNetGuard \| kProcSoftbusLan` | DSoftBus 网络守卫 + 真实物理局域网 IPv4 解析 |
| `HwMirror.exe` / `HiConnectivityService.exe` | `kProcNetGuard` | 跨进程 VPN 过滤与 WiFiCx SoftAP 归一 |
| `HwshareUI.exe` | `kProcNetGuard \| kProcShareCompat` | 网络守卫 + 受限环境自动路由至星河互联 |

---

## 二、五大纯内存能力技术细节

1. **平板独显检查内存绕过（`PatchMultiMediaCodecModule`）**
   - 定位 `MultiMediaCodec.dll!ConditionCheck::IsUsingDisCreteCard()`，校验函数可执行页与序言字节（`48 8B C4`）后，在内存中改写为 `32 C0 C3`（`xor al, al; ret` 返回 `false`）并调用 `FlushInstructionCache`，解决混合显卡/独显直连机型打开平板协同报错的问题。
2. **跨进程 VPN / TUN / 虚拟机网卡隔离（`net_guard.h`）**
   - Hook `libnstackx_util`、`nstackx_util`、`SynergyService`、`libsoftbus_server`、`HiConnectivityService` 等模块的 `IPHLPAPI!GetAdaptersInfo` / `GetAdaptersAddresses`。
   - 过滤 `sing-tun` / `singbox` / `wintun` / `clash` / `mihomo` / `easytier` / `tailscale` / `zerotier` / `wireguard` / `atrust` / `vmware` / `virtualbox` / `hyper-v` / `vethernet` / `wsl` / `netease uu` 等虚拟适配器及 `198.18.0.0/15`、`100.64.0.0/10` 网段。
   - **显式白名单与安全兜底**：绝不过滤 `Wi-Fi Direct` 与手机 USB `Remote NDIS / NCM` 共享网卡；若本机所有网卡均命中虚拟过滤列表，则安全回退返回原始列表。
3. **跨进程 WiFiCx P2P 名称归一化**
   - 将 `192.168.137.1` / `192.168.49.1` 活跃 WiFiCx SoftAP 统一标识为 `"Microsoft Wi-Fi Direct Virtual Adapter #9"`，确保 `libnstackx_util!GetInterfaceNameByIP` 将其归类为 `"p2p"` 而非 `"wlan"`。
4. **DSoftBus 真实物理局域网 IPv4 解锁 & `OpenSession` ABI**
   - 替换 Windows 版 `libsoftbus_adapter.dll!GetNetworkIpByIfName()` 默认返回 `-1` 的空实现，向 `libsoftbus_server.dll` 提供过滤 VPN 后的真实物理有线/Wi-Fi IPv4 与子网掩码。
   - 内置精确 32 字节对齐的 `HwSoftBusSessionAttr`（`static_assert(sizeof == 32)`），可选开启 `libhosdmsdp.dll!OpenSession` 局域网优先实验模式。
5. **刷新率切换光标瞬移修复（`PatchMonSysPerfPluginModule`）**
   - 对 `MonSysPerfPlugin.dll` 的 `USER32.dll` IAT 执行拦截（`InitializeTouchInjection`、`InjectTouchInput`、`SetCursorPos`），阻断非华为设备切换刷新率时 `Cgroup::DefaultState::ChangeRefreshRate` 触发的假触控注入与光标回弹。

---

## 三、排障降级开关（无需重新编译）

在 `C:\ProgramData\HwPcMod\` 下创建对应空文件即可按需关闭单项能力（立即对新启动进程生效）：

| 标志文件路径 | 效果 |
| :--- | :--- |
| `tablet-gpu\disabled.flag` | 仅关闭平板独显检查绕过 |
| `net-guard\disabled.flag` | 关闭 VPN 过滤、WiFiCx 名称归一与物理 LAN IP 钩子 |
| `net-guard\no-lan-ip.flag` | 仅关闭 `GetNetworkIpByIfName` 物理 LAN IP 解析 |
| `net-guard\lan-first.flag` | 开启 `libhosdmsdp.dll!OpenSession` 局域网优先实验开关（默认关闭） |
| `cursor-fix\disabled.flag` | 关闭 `MonSysPerfPlugin` 光标瞬移修复 |

---

## 四、编译与实时集成测试

需要 Visual Studio 2022（Desktop C++ + MASM64 `ml64.exe`）。`build.cmd` 会汇编、链接并针对真实官方签名 DLL 运行全套集成测试：

```cmd
cmd /c src\tablet-gpu-bypass\build.cmd
```

实机集成测试日志样本（运行日志另记录于 `C:\ProgramData\HwPcMod\tablet-gpu\inmem-bypass.log`）：
```text
[1] Loaded wtsapi32.dll: ...\src\tablet-gpu-bypass\build\WTSAPI32.dll
[2] WTSEnumerateSessionsW: ok=1 count=3
[3] Synthetic VPN+WiFiCx sanitize: filteredVpn=5 normalizedWfd=1 kept=2
[3b] Synthetic USB-RNDIS+VPN sanitize: filteredVpn=1 kept=1 ip=192.168.42.100
[4] All-VPN safe fallback: filteredVpn=0 kept=1
[5] Live ResolveRealLanIpByIfName: eth0=0(192.168.8.3/255.255.255.0) wlan0=0(10.13.221.41/255.255.240.0)
[6] Live libnstackx_util!GetInterfaceNameByIP(192.168.8.3) -> rc=0 ifName='ethRealtek Gaming 2.5GbE Family Controller #2'
[6a] Live libnstackx_util!GetInterfaceNameByIP(172.19.0.1 VPN) -> rc=-1 (expected !=0)
[7] Live MultiMediaCodec!IsUsingDisCreteCard() -> false
[9a] libhosdmsdp IAT OpenSession hooked=1 (iat=... real=...)
RESULT: ALL PASS (failures=0)
```
