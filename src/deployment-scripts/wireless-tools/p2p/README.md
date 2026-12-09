# Wireless P2P Tools（1.1 主力无线 P2P 模式切换与修复工具）

本目录包含 **流光 · FLOW 1.1** 主力无线兼容层 [`src/wireless-p2p-wificx`](../../../wireless-p2p-wificx)（`RealtekWiFi.dll`）的部署切换、状态采集、防火墙放行与一键排障脚本。

---

## 一、核心脚本详解

### 1. `Set-P2pMode.ps1` — 四模式原子切换引擎

| 模式 | 行为说明 |
| :--- | :--- |
| `auto`（默认） | 原生优先；仅当检测到厂商 Wi-Fi Direct 虚拟网卡缺口或非白名单 PCI 无线网卡时，自动部署归一化/兜底代理 |
| `native` | 还原华为官方原版 `RealtekWiFi.dll`（校验指纹 `C1598BA4...`），零接管 |
| `compat` | 强制安装归一化代理 |
| `lab` | 等同 `compat` 并开启详细日志（仅限命令行联调，不在维护中心界面暴露） |

- **原子替换与平滑升级**：复制至 `.p2pnew` 并校验 SHA-256，调用 Win32 `MoveFileExW(..., MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)` 完成原子替换并清理 `.hwold-*` 残留；内置 7 个历史代理 SHA-256 指纹，确保从旧版本无感升级且绝不覆盖用户原厂备份 `RealtekWiFi_orig.dll`。
- **文件锁协作**：操作期间写入/尊重 `C:\ProgramData\HwPcMod\installer.lock`，避免与 `Reconnect-Guard` 守护任务抢锁。
- **状态与日志**：写入 `C:\ProgramData\HwPcMod\p2p\set-mode.log`、`auto-state.json` 及 `C:\ProgramData\HwPcMod\ble-mode.json`。

### 2. 排障与运维脚本
- **`Repair-WifiP2P.ps1` / `一键修复P2P传输.cmd`**：清理异常残留的僵尸 `192.168.137.1` SoftAP 与虚拟端口状态，重启 `HiConnectivityService` 恢复 Wi-Fi Direct 传输链路。
- **`Ensure-FirewallRules.ps1`**：补齐多屏协同与无线 P2P 传输所需的 Windows 防火墙入站/出站规则。
- **`Collect-P2pState.ps1`**：采集当前无线网卡驱动模型、SoftAP IP、代理部署哈希与服务状态，供桌面诊断包汇总。

---

## 二、常用命令

```powershell
# 自动判定并应用最佳模式（支持 -DryRun 预演）
powershell -ExecutionPolicy Bypass -File Set-P2pMode.ps1 -Mode auto

# 强制开启详细日志进行真机联调
powershell -ExecutionPolicy Bypass -File Set-P2pMode.ps1 -Mode lab -UserExplicit

# 还原官方原厂 RealtekWiFi.dll
powershell -ExecutionPolicy Bypass -File Set-P2pMode.ps1 -Mode native -UserExplicit
```
