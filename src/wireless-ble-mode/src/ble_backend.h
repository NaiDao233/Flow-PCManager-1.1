// SPDX-License-Identifier: AGPL-3.0-or-later
#pragma once

#include <cstdint>
#include <map>
#include <memory>
#include <string>

#include "ad_parse.h"

namespace hwnp {

// 通用 BLE 广播后端：把华为的 AD 数据交给 Windows 原生蓝牙栈广播。
// 不依赖任何厂商私有 HCI，因此 Intel / MediaTek / Qualcomm / Realtek 乃至 WiFi7 网卡通用。
class BleBackend {
public:
    static BleBackend& Instance();

    // 系统是否具备 WinRT BLE 广播能力
    bool Available() const;

    // 开始/更新一路广播。handle 由调用方（电脑管家）分配。
    bool Start(uint8_t handle, const AdvertisingData& ad, uint32_t intervalMs, std::string* error);

    // 停止一路广播
    void Stop(uint8_t handle);
    void StopAll();

private:
    BleBackend();
    ~BleBackend();
    BleBackend(const BleBackend&) = delete;
    BleBackend& operator=(const BleBackend&) = delete;

    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace hwnp
