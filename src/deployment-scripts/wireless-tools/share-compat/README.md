# Share Compat Channel Deployment（星河互联华为分享通道部署脚本）

本目录包含 **流光 · FLOW 1.1** 「星河互联」局域网华为分享兼容通道（源码见 [`src/starriver-share`](../../../starriver-share)）的部署、计划任务注册与卸载脚本。

## 一、零硬件白名单与零占用待机策略（`Install-ShareCompatChannel.ps1`）

- **交互用户态守护进程**：注册计划任务 `HwPcMod-ShareCompat`（`AtLogOn`、`S-1-5-32-545` Users 组、`RunLevel Limited`、`MultipleInstances IgnoreNew`），以当前登录桌面用户身份运行 `HwStarRiverWorker.exe --daemon`，确保可正常访问 `HKCU` 控制中心开关（`HwshareSwitchValue`）并弹出原生桌面通知。
- **默认零监听待机（`mode.cfg = auto`）**：
  - 仅在 `C:\ProgramData\HwPcMod\share-channel\mode.cfg` 缺失或显式传参 `-Mode <auto|native|compat>` 时写入配置；
  - `auto` 模式下进程默认不占用端口，仅当运行期检测到 `runtime-ble-fallback.flag`（原生 BLE HCI 广播失败）或 `no-native-radio.flag`（无物理无线/蓝牙）时才激活局域网通道。
- **幂等增量更新**：部署前比对 `HwStarRiverWorker.exe` SHA-256，哈希一致时跳过停服与覆盖；需要替换时先发 `--stop` 优雅退出，再兜底终止进程。

## 二、常用命令

```powershell
# 安装/更新并保持默认 auto 模式
powershell -ExecutionPolicy Bypass -File Install-ShareCompatChannel.ps1

# 强制切换为兼容通道模式
powershell -ExecutionPolicy Bypass -File Install-ShareCompatChannel.ps1 -Mode compat

# 彻底卸载（停进程 + 删计划任务 + 清理 ProgramData 状态目录）
powershell -ExecutionPolicy Bypass -File Install-ShareCompatChannel.ps1 -Uninstall
```

## 三、文件清单

- `Install-ShareCompatChannel.ps1`：安装、模式初始化、计划任务注册与一键卸载脚本
- `LICENSE-THIRD-PARTY.txt`：同步部署至 `{PCM}\HwPcMod\` 的第三方协议互操作致谢与非商业许可声明
