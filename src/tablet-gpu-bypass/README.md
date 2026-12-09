# Tablet GPU Bypass & Network Guard（平板协同 GPU 兼容与跨进程网络守卫）

本目录包含 **流光 · FLOW 1.1** 的平板多屏协同内存级兼容层（C++17 + MASM64，应用本地 `wtsapi32.dll` 代理），在**零修改官方签名二进制**的前提下，同时解决非官方机型平板协同的独显白名单拦截与 VPN/虚拟网卡干扰问题。

## 核心机制

- **CFG 兼容完整转发**：通过 `wts_thunks.asm`、`wts_exports.inc` 与 `wtsapi32.def` 完整转发系统 `wtsapi32.dll` 导出，启用 `/guard:cf`（Control Flow Guard）
- **内存级 GPU 白名单兼容**：在进程加载 `MultiMediaCodec.dll` 时进行内存级兼容处理，避免独显直连/混合显卡机型被拦截平板扩展屏与镜像协同
- **跨进程网络守卫（`net_guard.h`）**：过滤 Clash / sing-box / EasyTier / VMware / aTrust / 加速器等虚拟网卡干扰，保留物理网卡与 USB RNDIS/NCM 通道，并将活跃 WiFiCx SoftAP 正确归类为 P2P 通道

## 文件说明

- `wtsapi32_proxy.cpp`：应用本地 `wtsapi32.dll` 代理与 DLL 加载通知钩子
- `net_guard.h`：跨进程适配器列表净化与真实局域网 IP 解析
- `wts_thunks.asm` / `wts_exports.inc` / `wtsapi32.def`：x64 MASM 转发桩与导出表
- `test_tablet_gpu_bypass.cpp`：单元与实时集成测试程序
- `build.cmd`：VS 2022 x64 编译、链接并运行测试

## 编译与测试

需要 Visual Studio 2022（桌面 C++ 工作负载 + MASM64）：

```cmd
cmd /c src\tablet-gpu-bypass\build.cmd
```

输出：`src\tablet-gpu-bypass\build\wtsapi32.dll`。
