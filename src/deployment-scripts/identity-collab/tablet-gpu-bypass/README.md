# Tablet GPU Bypass Scripts（平板协同兼容与网络守卫部署脚本）

本目录为 [`src/tablet-gpu-bypass`](../../../tablet-gpu-bypass)（`wtsapi32.dll`）的独立安装、还原与排障文档入口，在零修改磁盘官方签名 DLL 的前提下提供平板独显检查兼容、VPN/虚拟网卡隔离、WiFiCx P2P 名称归一与物理局域网 IPv4 解析。

## 文件说明

- `Install-TabletGpuBypass.ps1`：部署应用本地 `wtsapi32.dll` 至 `C:\Program Files\Huawei\PCManager\`；若检测到旧版磁盘修改 `MultiMediaCodec.dll`，自动从备份还原官方签名原版以消除 `-903` 协同超时。
- `Run-Install.cmd`：管理员一键安装入口。
- `Run-Restore.cmd`：一键移除代理并彻底还原入口。
- `README.txt`：面向终端用户的原理说明与降级开关文档（`tablet-gpu\disabled.flag`、`net-guard\disabled.flag`、`net-guard\no-lan-ip.flag`）。
