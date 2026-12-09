# WeLook Native 4K（4K 120FPS 录屏管线 Drop-in 规格）

本目录包含 **流光 · FLOW 1.1** 原生 4K 录屏增强组件的声明式部署规格（`welook-native4k.spec.json`），配合同级 [`welook-engine`](../welook-engine) 与主安装引擎 `Install-V2.ps1` 完成高规格录屏部署与安装后断言。

> 合规说明：本目录仅收录元数据规格清单，不包含第三方 `ffmpeg.exe` 与二进制录屏文件。

## 一、核心编排机制（`welook-native4k.spec.json`）

- **部署顺序依赖**：声明 `installOrderAfter = "core-identity"`，确保在硬件身份兼容层就绪后部署。
- **设计版哈希覆盖（`designOverrides`）**：向 `Install-V2.ps1` 声明替换 `WeLook.exe` 与 `Recorder.dll` 的期望 SHA-256，使安装后基线校验自动对齐 4K 增强版而不报基线冲突。
- **完整版 / 精简版分流**：`full` 模式完整部署以下 4 项载荷（均启用 `backup = true` 支持回滚）；`lite` 模式自动排除本组件，避免引入 ~79 MB 的 `ffmpeg.exe`。

## 二、声明部署文件清单

| 源文件 | 目标路径 | 字节数 | 作用 |
| :--- | :--- | :--- | :--- |
| `WeLook.exe` | `{PCM}\WeLook.exe` | `400,896` | 录屏主入口（带 `designOverrides` 断言覆盖） |
| `Recorder.dll` | `{PCM}\Recorder.dll` | `408,512` | 录屏核心采集/编码模块（带 `designOverrides` 断言覆盖） |
| `ffmpeg.exe` | `{PCM}\HwPcMod\ffmpeg.exe` | `79,406,592` | 高码率/4K 封装与后处理后端 |
| `HwPcModUpscale.exe` | `{PCM}\HwPcMod\HwPcModUpscale.exe` | `6,656` | 低分屏 4K 输出缩放辅助工具 |
