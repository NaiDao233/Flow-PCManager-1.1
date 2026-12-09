# MurocApi Compat（Intel / Killer 无线网卡兼容脚本）

`Install-MurocApiCompat.ps1` 用于在未安装完整 Intel PROSet 套件的 Intel / Killer（`VEN_8086`）无线网卡设备上，补齐华为电脑管家所需的 `MurocApi` 运行依赖。

## 一、工作机制

1. **精准硬件识别**：检查 `C:\Program Files\Intel\WiFi\bin` 或枚举 `Get-NetAdapter`，匹配 `Intel(R) Wi-Fi`、`Killer(R) Wi-Fi` 以及 PnP ID 含 `VEN_8086` 的 802.11 适配器；非 Intel 机型直接跳过（`exit 0`）。
2. **零额外下载复用**：直接复用电脑管家目录自带的 `murocapi.dll` 部署至 `C:\Program Files\Intel\WiFi\bin\MurocApi.dll`（并校验 SHA-256），同步补齐 `HKLM\SOFTWARE\Intel\Wireless` 下的 `PROSetBinDir` 注册表项。
3. **安全策略**：默认不覆盖已存在的原厂 `MurocApi.dll`；默认仅记录 `192.168.137.1` SoftAP 残留状态，仅显式传入 `-CleanSoftAp` 参数时才执行清理。

## 二、日志路径

运行日志输出至 `C:\ProgramData\HwPcMod\murocapi-compat\install.log`。
