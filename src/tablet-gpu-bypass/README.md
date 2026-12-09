# Tablet GPU Bypass & Network Guard（平板协同兼容与跨进程网络守卫）

本目录包含 **流光 · FLOW 1.1** 的签名安全纯内存兼容层（C++17 + MASM64，应用本地 `wtsapi32.dll` 代理，全程启用 `/guard:cf` Control Flow Guard）。

## 一、核心架构与进程分流

- **磁盘零修改（根治 `-903` 协同超时）**：磁盘上所有华为官方签名 DLL（`MultiMediaCodec.dll`、`libsoftbus_*.dll`、`libnstackx_util.dll`、`MonSysPerfPlugin.dll` 等）保持 **100% 原版有效数字签名**，确保 `VerifyMirrorPEFiles` 校验全部通过。
- **按进程名按需加载（`DetectProcessFlags`）**：在 `DllMain` 阶段通过 `LdrRegisterDllNotification` 监听目标模块加载，并按进程精细控制能力掩码：

| 目标进程 | 启用能力掩码 |
| :--- | :--- |
| `PCManager.exe` | `kProcGpuBypass \| kProcNetGuard \| kProcCursorFix` |
| `HwExScreen.exe` / `HwMdcCenter.exe` | `kProcGpuBypass \| kProcNetGuard` |
| `HwDistributedMainService.exe` | `kProcNetGuard \| kProcSoftbusLan` |
| `HwMirror.exe` / `HiConnectivityService.exe` | `kProcNetGuard` |
| `HwshareUI.exe` | `kProcNetGuard \| kProcShareCompat` |

## 二、五大纯内存增强能力

1. **平板协同独显检查兼容（`PatchMultiMediaCodecModule`）**：在进程内存中处理 `MultiMediaCodec.dll!ConditionCheck::IsUsingDisCreteCard()`，消除混合显卡/独显直连机型打开平板多屏协同与扩展屏时的报错弹窗。
2. **VPN / TUN / 虚拟机网卡统一隔离（`net_guard.h`）**：
   - 覆盖 `libnstackx_util.dll`、`nstackx_util.dll`、`SynergyService.dll`、`libsoftbus_server.dll`、`HiConnectivityService.exe` 等 15 个核心协同模块；
   - 自动过滤 `singbox_tun`、`clash`、`mihomo`、`easytier`、`tailscale`、`zerotier`、`wireguard`、`atrust`、`vmware`、`virtualbox`、`hyper-v`、`vethernet`、`netease uu` 等虚拟接口，以及 `198.18.0.0/15`（Fake-IP）、`100.64.0.0/10`（CGNAT）；
   - **安全放行与兜底**：显式保护 `Wi-Fi Direct` 虚拟端口与手机 USB `Remote NDIS / NCM` 共享网卡；当本机仅存在虚拟网卡时自动回退保留原列表，绝不返回空列表。
3. **跨进程 WiFiCx P2P 名称归一化**：将活跃 `192.168.137.1` / `192.168.49.1` SoftAP 统一归类为 `"Microsoft Wi-Fi Direct Virtual Adapter #9"`，确保 `libnstackx_util!GetInterfaceNameByIP` 与 `SynergyService` 正确识别为 `"p2p"`。
4. **DSoftBus 真实物理局域网 IPv4 解析**：替换 `libsoftbus_adapter.dll!GetNetworkIpByIfName()` 在 Windows 上的默认 `-1` 空实现，为 `libsoftbus_server.dll` 提供过滤 VPN 后的真实物理有线/Wi-Fi IPv4 与子网掩码，打通有线与同局域网直连基础。
5. **刷新率切换光标瞬移修复（`PatchMonSysPerfPluginModule`）**：拦截 `MonSysPerfPlugin.dll` 对 `InitializeTouchInjection`、`InjectTouchInput`、`SetCursorPos` 的调用，避免非华为设备切换刷新率时触发假触控注入与光标回弹；同时在 `HwshareUI.exe` 检测到 `compat` 模式或 `runtime-ble-fallback.flag` 时无感路由至星河互联。

## 三、排障降级开关（`C:\ProgramData\HwPcMod\`）

| 标志文件路径 | 作用 |
| :--- | :--- |
| `tablet-gpu\disabled.flag` | 仅关闭平板独显检查兼容 |
| `net-guard\disabled.flag` | 关闭 VPN 过滤、WiFiCx 归一与 LAN IP 解析 |
| `net-guard\no-lan-ip.flag` | 仅关闭 `GetNetworkIpByIfName` 物理 LAN IP 解析 |
| `net-guard\lan-first.flag` | 开启 `libhosdmsdp.dll!OpenSession` 局域网优先实验开关（默认关闭） |
| `cursor-fix\disabled.flag` | 关闭 `MonSysPerfPlugin` 光标瞬移修复 |

## 四、运行日志与实时集成测试样本

运行日志输出至 `C:\ProgramData\HwPcMod\tablet-gpu\inmem-bypass.log`。`build.cmd` 编译完成后会自动运行 `test_tablet_gpu_bypass.exe`（针对真实官方签名 DLL 的 CFG 实时集成测试）：

```text
[2026-12-08 19:15:22.108] pid=14820 proc=PCManager.exe cursor-fix: blocked MonSysPerfPlugin!InitializeTouchInjection
[2026-12-08 19:15:25.430] pid=9312 proc=HwshareUI.exe share-compat: redirected HwShareUI.exe -> HwStarRiverWorker.exe --send-ui
[1] Loaded wtsapi32.dll: ...\src\tablet-gpu-bypass\build\WTSAPI32.dll
[2] WTSEnumerateSessionsW: ok=1 count=3
[3] Synthetic VPN+WiFiCx sanitize: filteredVpn=5 normalizedWfd=1 kept=2
[5] Live ResolveRealLanIpByIfName: eth0=0(192.168.8.3/255.255.255.0) wlan0=0(10.13.221.41/255.255.240.0)
[6] Live libnstackx_util!GetInterfaceNameByIP(192.168.8.3) -> rc=0 ifName='ethRealtek Gaming 2.5GbE Family Controller #2'
[6a] Live libnstackx_util!GetInterfaceNameByIP(172.19.0.1 VPN) -> rc=-1 (expected !=0)
[7] Live MultiMediaCodec!IsUsingDisCreteCard() -> false
RESULT: ALL PASS (failures=0)
```

编译与测试命令（需要 VS 2022 x64 + MASM64 `ml64`）：
```cmd
cmd /c src\tablet-gpu-bypass\build.cmd
```
