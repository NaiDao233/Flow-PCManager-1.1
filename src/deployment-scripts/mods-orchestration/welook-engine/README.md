# WeLook Recording Engine（高规格录屏管线编排清单）

本目录包含 **流光 · FLOW 1.1** 高规格录屏引擎组件的声明式清单与部署规范（配合同级 [`welook-native4k`](../welook-native4k) 组件共同工作），用于突破官方电脑管家默认录屏分辨率、帧率与码率上限，**最高支持 4K 120FPS / 100 Mbps 录屏**。

> 合规说明：本仓库仅开源编排清单与元数据规格，不包含二进制录屏组件与第三方 `ffmpeg.exe`。

## 一、默认参数与组件规格（`manifest.json`）

- **默认配置基线**：`preset = 1080p`、`fps = 60`、`bitrate = 60,000,000`（60 Mbps）、`format = sdr`、`force_sdr = 1`、`direct = 1`、`audio = 1`、`official_parallel = 0`。
- **核心产物清单与校验指纹**：
  - `HwPcModRec.exe`（`32,256 B`）：独立录屏调度入口
  - `HwrecSettings.exe`（`16,384 B`）：录屏分辨率/帧率/码率参数配置界面
  - `welook_cfr.dll`（`78,848 B`）：恒定帧率（CFR）与管线适配层
  - `welook.ini.template`（`143 B`）：初始配置模板

## 二、能力边界与已知限制（`limits`）

1. **硬件编码器依赖**：`120 FPS` 与高分辨率录屏取决于宿主机 GPU 硬件编码器（NVENC / QSV / AMF）与采集带宽，不作“零掉帧”绝对保证。
2. **分辨率缩放**：当宿主机物理显示器分辨率低于 4K 时，输出可能触发缩放（配合 `welook-native4k` 的 `HwPcModUpscale.exe` 处理）。
3. **音频增强前置**：依赖硬件/驱动的音频增强功能受前置条件门控，缺失时自动降级不影响主录屏流程。

## 三、文件说明

- `manifest.json`：组件版本、默认录屏参数、产物 SHA-256 清单与能力边界声明
- `welook-engine.spec.json`：供 `Install-V2.ps1` / `mods-orchestration/Install.ps1` 消费的 drop-in 部署与校验规格
