# Mods Orchestration（模块化组件编排中心）

本目录包含 **流光 · FLOW 1.1** 的声明式组件编排运行时、清单文件及全部原子化增强组件的安装/回滚脚本。

## 核心编排文件

- `Install.ps1` / `Uninstall.ps1`：读取清单执行事务式备份、部署、校验与失败自动回滚的组件运行时
- `installer-manifest.json`：声明全部组件的安装顺序、步骤与文件哈希
- `post-install-expectations.json`：安装后逐文件与注册表断言清单（由 `Install-V2.ps1` 消费）
- `prepare-mod-phase.ps1`：组件应用前的服务快照与环境准备脚本

## 组件目录一览

- **核心身份与兼容**：`core-identity`、`murocapi`、`bios-guard`、`driver-unlock`、`collaboration-unlock`、`smartaudio-unlock`
- **录屏与显示增强**：`welook-engine`、`welook-native4k`（4K 120FPS / 100 Mbps 录屏管线编排）、`display-mgmt`、`colorfield-fix`、`anim-safe`、`cc-native-patches`、`hwmdcmod`
- **弹窗与运维治理**：`popupguard`、`update-lock`、`stabilizer`、`user-settings`、`nfcqr`
- **远程与保活组件**：`remote-identity`、`remote-keepalive`、`remote-proxy`、`remote-reboot-guard`、`remote-server`

> 注：本目录仅包含编排脚本与元数据清单，不包含第三方闭源二进制文件；`about/` 因涉及官方布局 XML 修改，为遵守合规边界未收录进开源仓库。
