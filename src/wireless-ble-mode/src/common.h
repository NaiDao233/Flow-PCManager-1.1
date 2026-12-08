// SPDX-License-Identifier: AGPL-3.0-or-later
// HwNicPatch - 通用网卡补丁 for 华为电脑管家
#pragma once

#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <string>

namespace hwnp {

enum class Vendor {
    Unknown = 0,
    Realtek,
    Intel,
    MediaTek,
    Qualcomm,
    Other,
};

const char* VendorName(Vendor v);

// 初始化：创建日志目录、写出构建信息、探测网卡厂牌
void Init(const wchar_t* moduleName);

// 网卡厂牌（进程内缓存）
Vendor AdapterVendor();
// 网卡硬件 ID（如 USB\VID_8087&PID_0032），用于日志
const std::wstring& AdapterHardwareId();

// 日志
void Log(const char* fmt, ...);
void LogHex(const char* tag, const void* data, size_t len, size_t maxBytes = 128);
void StartGattActivationTrace();

}  // namespace hwnp
