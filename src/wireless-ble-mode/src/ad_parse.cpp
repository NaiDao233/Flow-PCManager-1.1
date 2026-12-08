// SPDX-License-Identifier: AGPL-3.0-or-later
#include "ad_parse.h"

#include <cstdio>

namespace hwnp {
namespace {

void AppendHex(std::string* out, const uint8_t* p, size_t n) {
    char tmp[8];
    for (size_t i = 0; i < n; ++i) {
        std::snprintf(tmp, sizeof(tmp), "%02X", p[i]);
        *out += tmp;
    }
}

}  // namespace

bool ParseAdvertisingData(const uint8_t* data, size_t len, AdvertisingData* out, std::string* error) {
    if (!data || !len || !out) {
        if (error) *error = "empty input";
        return false;
    }
    size_t pos = 0;
    bool any = false;
    while (pos < len) {
        const uint8_t fieldLen = data[pos];
        if (fieldLen == 0) break;  // 正常结尾填充
        if (pos + 1 + fieldLen > len) {
            if (error) *error = "truncated AD structure";
            break;
        }
        const uint8_t type = data[pos + 1];
        const uint8_t* value = data + pos + 2;
        const size_t valueLen = fieldLen - 1;
        any = true;

        switch (type) {
            case 0x01:  // Flags
                if (valueLen >= 1) {
                    out->hasFlags = true;
                    out->flags = value[0];
                }
                break;

            case 0x08:  // Shortened Local Name
            case 0x09:  // Complete Local Name
                out->hasName = true;
                out->localName.assign(reinterpret_cast<const char*>(value), valueLen);
                break;

            case 0x02:  // Incomplete list of 16-bit UUIDs
            case 0x03:  // Complete list of 16-bit UUIDs
                for (size_t i = 0; i + 1 < valueLen; i += 2) {
                    out->uuids16.push_back(static_cast<uint16_t>(value[i] | (value[i + 1] << 8)));
                }
                break;

            case 0x06:  // Incomplete list of 128-bit UUIDs
            case 0x07:  // Complete list of 128-bit UUIDs
                for (size_t i = 0; i + 15 < valueLen; i += 16) {
                    out->uuids128.emplace_back(value + i, value + i + 16);
                }
                break;

            case 0xFF: {  // Manufacturer Specific Data
                if (valueLen >= 2) {
                    AdvertisingData::Manufacturer m;
                    m.companyId = static_cast<uint16_t>(value[0] | (value[1] << 8));
                    m.payload.assign(value + 2, value + valueLen);
                    out->manufacturer.push_back(std::move(m));
                }
                break;
            }

            case 0x16: {  // Service Data - 16-bit UUID
                if (valueLen >= 2) {
                    const uint16_t uuid = static_cast<uint16_t>(value[0] | (value[1] << 8));
                    out->serviceData.emplace_back(uuid, std::vector<uint8_t>(value + 2, value + valueLen));
                }
                break;
            }

            default:
                out->raw.emplace_back(type, std::vector<uint8_t>(value, value + valueLen));
                break;
        }

        pos += 1 + fieldLen;
    }
    if (!any && error) *error = "no AD structure";
    return any;
}

std::string DescribeAdvertisingData(const AdvertisingData& ad) {
    std::string s;
    char tmp[64];
    if (ad.hasFlags) {
        std::snprintf(tmp, sizeof(tmp), "flags=0x%02X ", ad.flags);
        s += tmp;
    }
    if (ad.hasName) {
        s += "name=\"" + ad.localName + "\" ";
    }
    for (const auto& m : ad.manufacturer) {
        std::snprintf(tmp, sizeof(tmp), "mfr[0x%04X]=%zuB(0x", m.companyId, m.payload.size());
        s += tmp;
        AppendHex(&s, m.payload.data(), m.payload.size() > 8 ? 8 : m.payload.size());
        s += ") ";
    }
    for (uint16_t u : ad.uuids16) {
        std::snprintf(tmp, sizeof(tmp), "uuid16=0x%04X ", u);
        s += tmp;
    }
    for (const auto& u : ad.uuids128) {
        s += "uuid128=0x";
        AppendHex(&s, u.data(), u.size());
        s += " ";
    }
    for (const auto& sd : ad.serviceData) {
        std::snprintf(tmp, sizeof(tmp), "svcData[0x%04X]=%zuB ", sd.first, sd.second.size());
        s += tmp;
    }
    for (const auto& r : ad.raw) {
        std::snprintf(tmp, sizeof(tmp), "ad[0x%02X]=%zuB ", r.first, r.second.size());
        s += tmp;
    }
    if (s.empty()) s = "(empty)";
    return s;
}

}  // namespace hwnp
