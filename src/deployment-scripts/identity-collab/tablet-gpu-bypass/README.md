# Tablet GPU Bypass Scripts（平板协同独显绕过与网络守卫部署脚本）

本目录包含 `wtsapi32.dll`（源码见 [`src/tablet-gpu-bypass`](../../../tablet-gpu-bypass)）的独立安装、还原与说明文件，在零修改官方签名二进制的前提下，提供平板独显检查内存绕过、VPN/虚拟网卡隔离、WiFiCx P2P 名称归一化与真实物理局域网 IPv4 解锁。

## 文件说明

- `Install-TabletGpuBypass.ps1`：核心安装/还原脚本，负责部署应用本地 `wtsapi32.dll` 并在检测到旧版磁盘修改 `MultiMediaCodec.dll` 时自动还原官方原版
- `Run-Install.cmd`：管理员一键安装入口
- `Run-Restore.cmd`：一键移除代理并还原入口
- `README.txt`：面向终端用户的原理说明与降级开关文档（`tablet-gpu/disabled.flag`、`net-guard/disabled.flag`、`net-guard/no-lan-ip.flag`）
