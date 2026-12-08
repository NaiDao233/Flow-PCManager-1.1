// SPDX-License-Identifier: AGPL-3.0-or-later
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace hwnp {

// HCI LE Advertising Data 里的一条 AD structure
// (Core Spec Vol 3, Part C, 11)
struct AdvertisingData {
    bool hasFlags = false;
    uint8_t flags = 0;

    bool hasName = false;
    std::string localName;

    // 0xFF Manufacturer Specific Data
    struct Manufacturer {
        uint16_t companyId = 0;
        std::vector<uint8_t> payload;
    };
    std::vector<Manufacturer> manufacturer;

    // 0x02/0x03 16-bit Service UUID
    std::vector<uint16_t> uuids16;
    // 0x06/0x07 128-bit Service UUID
    std::vector<std::vector<uint8_t>> uuids128;

    // 0x16 Service Data (16-bit UUID)
    std::vector<std::pair<uint16_t, std::vector<uint8_t>>> serviceData;

    // 其它未归类的 AD structure，原样保留，便于日志与兜底
    std::vector<std::pair<uint8_t, std::vector<uint8_t>>> raw;
};

// 解析一段 HCI 广播数据（AD structures 串）。
// 返回 true 表示至少解析出一条合法结构。
bool ParseAdvertisingData(const uint8_t* data, size_t len, AdvertisingData* out, std::string* error);

// 把解析结果格式化成一行摘要（用于日志）
std::string DescribeAdvertisingData(const AdvertisingData& ad);

}  // namespace hwnp
