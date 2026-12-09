# MurocApi Compat（Intel 无线网卡 MurocApi 兼容脚本）

本目录包含为 Intel / Killer（`VEN_8086`）无线网卡机型补齐电脑管家所需 `MurocApi` 环境的脚本。

## 文件说明

- `Install-MurocApiCompat.ps1`：自动识别 Intel / Killer 无线网卡（非 Intel 机型直接跳过），无需安装完整 Intel PROSet，复用电脑管家自带 `murocapi.dll` 部署至 `C:\Program Files\Intel\WiFi\bin\MurocApi.dll` 并补齐 `HKLM\SOFTWARE\Intel\Wireless` 下的 `PROSetBinDir`。

## 说明

- 默认不覆盖已存在的原厂 `MurocApi.dll`。
- 默认仅记录 `192.168.137.1` SoftAP 残留状态，传入 `-CleanSoftAp` 参数时才执行清理。
