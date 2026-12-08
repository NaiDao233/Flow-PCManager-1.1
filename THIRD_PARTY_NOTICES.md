# Third-Party Notices & Module Licensing

This repository contains original source code written for **Flow 1.1 (流光 1.1)** alongside components that reference or interoperate with open-source protocols. All third-party trademarks and proprietary software belong to their respective owners.

## 1. Repository License Overview

- **Core Repository & Original Components**: Licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**. See [LICENSE](LICENSE).
- **Non-Commercial Protocol Interoperability Component (`src/starriver-share/`)**: Subject to the additional attribution and non-commercial terms noted below.

## 2. Open-Source Attributions

### SoulLinkIly/HiShare (Protocol Reference for StarRiver Share Compatibility Channel)
- **Affected Path**: `src/starriver-share/` (`HwShareX.Core`, `HwStarRiverWorker`, `HwShareX.App`, `HwShareX.Cli`) and `src/deployment-scripts/wireless-tools/share-compat/`
- **Attribution**: Copyright (c) 2026 LCH (<https://github.com/SoulLinkIly/HiShare>)
- **License**: **PolyForm Noncommercial License 1.0.0** (<https://polyformproject.org/licenses/noncommercial/1.0.0/>)
- **Scope**: HarmonyOS 5 / 6 / 7 LAN file-transfer interoperability (CoAP discovery & local HTTP transfer channel). Strictly limited to personal, non-commercial study and research.

## 3. Excluded Third-Party Software (Not Distributed in This Repository)

The following third-party software is **intentionally excluded** from Git source control and must be obtained independently by end users or builders from official sources:

1. **Huawei PCManager (华为电脑管家)**: Proprietary software owned by Huawei Technologies Co., Ltd. No official signed binaries, installers, or copyrighted assets are included in this repository.
2. **FFmpeg**: Optional video encoding backend (LGPL / GPL depending on build configuration) referenced by the recording enhancement pipeline and `src/promo-studio/render_video.mjs`. Obtain from <https://ffmpeg.org/>.
3. **Google Chrome / Chromium**: Optional headless browser used only by `src/promo-studio/render_video.mjs` to render the promotional video locally.
