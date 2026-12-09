# Third-Party Notices & Module Licensing

This repository contains original source code written for **Flow 1.1 (流光 1.1)** alongside independent components that reference or interoperate with open-source projects. All third-party trademarks and proprietary software belong to their respective owners.

## 1. Split-Module License Overview

To avoid license incompatibility between copyleft (AGPL-3.0) and non-commercial terms (PolyForm Noncommercial 1.0.0), this repository is licensed on a **per-module basis**:

- **Core Repository & Original Components** (all directories **except** `src/starriver-share/` and `src/deployment-scripts/wireless-tools/share-compat/`): Licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**. See [LICENSE](LICENSE).
- **StarRiver Share Compatibility Module** (`src/starriver-share/` and `src/deployment-scripts/wireless-tools/share-compat/`): Runs as an independent standalone process (`HwStarRiverWorker.exe`) and is governed by the **PolyForm Noncommercial License 1.0.0** due to its protocol interoperability reference to `SoulLinkIly/HiShare`. Strictly limited to personal, non-commercial study and research.

## 2. Open-Source Attributions

### SoulLinkIly/HiShare (Protocol Reference for StarRiver Share Compatibility Channel)
- **Affected Path**: `src/starriver-share/` (`HwShareX.Core`, `HwStarRiverWorker`, `HwShareX.App`, `HwShareX.Cli`) and `src/deployment-scripts/wireless-tools/share-compat/`
- **Attribution**: Copyright (c) 2026 LCH (<https://github.com/SoulLinkIly/HiShare>)
- **License**: **PolyForm Noncommercial License 1.0.0** (<https://polyformproject.org/licenses/noncommercial/1.0.0/>)
- **Scope**: HarmonyOS 5 / 6 / 7 LAN file-transfer interoperability (CoAP UDP 5684 discovery, TCP 5684 / DFile transfer engine, and optional LAN web drop). Strictly limited to personal, non-commercial study and research.

### shugen002/PCManager-MTK-Patch (Conceptual Inspiration for Experimental BLE Proxy)
- **Affected Path**: `src/wireless-ble-mode/`
- **Attribution**: `shugen002/PCManager-MTK-Patch`
- **License**: **GNU Affero General Public License v3.0 (AGPL-3.0)**
- **Scope**: Conceptual inspiration for replacing the vendor BLE adapter path; `src/wireless-ble-mode/` is an independent clean-room C++17 implementation using Windows native WinRT BLE APIs without code injection or inline hooking.

## 3. Excluded Third-Party Software (Not Distributed in This Repository)

The following third-party software is **intentionally excluded** from Git source control and must be obtained independently by end users or builders from official sources:

1. **Huawei PCManager (华为电脑管家)**: Proprietary software owned by Huawei Technologies Co., Ltd. No official signed binaries, installers, or copyrighted assets are included in this repository.
2. **FFmpeg**: Optional video encoding backend (LGPL / GPL depending on build configuration) referenced by the recording enhancement pipeline (`welook-native4k`) and `src/promo-studio/render_video.mjs`. Obtain from <https://ffmpeg.org/>.
3. **Google Chrome / Chromium**: Optional headless browser used only by `src/promo-studio/render_video.mjs` to render the promotional video locally.
