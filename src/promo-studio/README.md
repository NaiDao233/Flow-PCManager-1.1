# Flow 1.1 Promo Studio（纯代码 WebGL2 宣传片渲染引擎）

本目录包含 **「流光 · FLOW 1.1」** 官方发布宣传片的完整开源制作管线（`1920×1080 @ 60fps`、`01:11.64`、WebGL2 液态极光着色器 + 134 BPM 纯 Python 立体声配乐合成）。

## 文件组成

- `promo.html`：全片视觉舞台（WebGL2 GLSL 流体丝绸背景 + 10 幕高精度 3D 动效 + 片尾假结束黑屏彩蛋）
- `synth_audio.py`：零第三方依赖的 Python 音频合成器，输出 `48kHz` 立体声 `soundtrack.wav`
- `render_video.mjs`：通过无头 Chrome（CDP 逐帧同步 `window.renderAt(t)`）直接管道输送至 FFmpeg，合成无掉帧 60fps MP4

## 本地复现步骤

### 1. 环境准备
- Python 3.9+
- Node.js 20+（内置 `WebSocket` 与 `fetch`）
- Google Chrome（默认路径 `C:\Program Files\Google\Chrome\Application\chrome.exe`，可通过环境变量 `CHROME_PATH` 覆盖）
- FFmpeg（确保 `ffmpeg` 在 `PATH` 中，或通过环境变量 `FFMPEG_PATH` 指定）

### 2. 准备界面截图素材
将 `../../assets/FlowBrand.png` 复制到本目录 `assets/FlowBrand.png`，并按需放入以下自截取的软件 UI 截图（均为本项目自研界面，不含第三方隐私信息）：
- `assets/setup_home.png`、`assets/setup_working.png`（安装向导截图）
- `assets/flow_maint_overview.png`、`assets/flow_maint_perf.png`、`assets/flow_maint_share.png`（维护中心截图）
- `assets/flow_share_live.png`（星河互联分享界面截图）

### 3. 合成配乐并渲染视频

```powershell
# 1. 生成 134 BPM 原声配乐 (soundtrack.wav)
python synth_audio.py

# 2. 仅快速导出 12 张关键帧预览图到 ./preview/
node render_video.mjs --preview

# 3. 渲染完整 1080p @ 60fps 成品 MP4（默认输出到 ./dist/Flow-1.1-Promo.mp4）
node render_video.mjs
```

也可通过环境变量自定义路径：
```powershell
$env:CHROME_PATH = "C:\Program Files\Google\Chrome\Application\chrome.exe"
$env:FFMPEG_PATH = "ffmpeg"
$env:OUT_MP4     = ".\dist\Flow-1.1-Promo.mp4"
node render_video.mjs
```
