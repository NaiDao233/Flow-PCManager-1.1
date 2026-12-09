# Mods Orchestration（声明式模块化组件编排中心）

本目录是 **流光 · FLOW 1.1** 的组件化增强执行引擎，由 `Install.ps1` / `Uninstall.ps1` 驱动，支持 `-DryRun` 预演、事务式备份（`state.json`）与任意步骤失败后的逆序 `undo` 回滚。

## 一、核心编排文件

| 文件 | 说明 |
| :--- | :--- |
| `Install.ps1` / `Uninstall.ps1` | 声明式组件安装与逆序回滚运行时，逐文件复制后校验 SHA-256 |
| `installer-manifest.json` | 声明全部组件的 `installOrder`、`steps`、可选标记与文件哈希 |
| `post-install-expectations.json` | 安装后逐文件与注册表断言清单（由 `Install-V2.ps1!Assert-ComponentExpectations` 消费） |
| `prepare-mod-phase.ps1` | 组件部署前的服务快照与文件锁释放准备脚本 |

## 二、原子组件分类

- **核心身份与硬件兼容**：`core-identity`、`murocapi`、`bios-guard`、`driver-unlock`、`collaboration-unlock`、`smartaudio-unlock`
- **录屏与显示增强**：`welook-engine`、`welook-native4k`（4K 120FPS / 100 Mbps 录屏管线编排）、`display-mgmt`、`colorfield-fix`、`anim-safe`、`cc-native-patches`、`hwmdcmod`
- **弹窗与运维治理**：`popupguard`、`update-lock`（L1 配置锁定 + L2 更新入口重命名 + hosts 规则，卸载可逆序还原）、`stabilizer`、`user-settings`、`nfcqr`
- **远程与保活**：`remote-identity`、`remote-keepalive`、`remote-proxy`、`remote-reboot-guard`、`remote-server`

> 合规说明：本目录仅含编排脚本与元数据清单，不含第三方闭源二进制文件；`about/` 因涉及官方 Duilib XML 布局修改，为遵守版权边界未收录进开源代码库。
