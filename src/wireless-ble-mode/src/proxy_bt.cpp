// SPDX-License-Identifier: AGPL-3.0-or-later
//
// RealtekBTHuawei.dll 的代理实现。
//
// 电脑管家（HiConnectivityService.exe）静态导入这个 DLL 的 5 个函数：
//   RtkApplOpenDevice / RtkApplCloseDevice / RtkApplSendAdv / RtkApplCloseAdv /
//   RtkSendHciLeSetMultiAdvParam
// 另外还导出 3 个 HCI 事件观察函数（RTKStartWatchHciConnCompEvent 等）。
//
// 本代理按网卡厂商分流：
//   - 瑞昱：全部转发给改名后的原厂 DLL（RealtekBTHuawei.orig.dll）
//   - 其它：用 Windows 原生 BLE 广播（WinRT）实现同等能力
//
// 参数数量按对原厂 DLL 的反汇编结果声明（最多 6 个 uintptr_t）。
// x64 调用约定下多传参数是无害的，因此这套声明可以安全地兼容转发。

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <fstream>
#include <map>
#include <mutex>
#include <string>

#include "ad_parse.h"
#include "ble_backend.h"
#include "bth_multi_adv_fd54.h"
#include "common.h"
#include "forwarder.h"

namespace {

using hwnp::AdapterVendor;
using hwnp::AdvertisingData;
using hwnp::BleBackend;
using hwnp::Forwarder;
using hwnp::Log;
using hwnp::LogHex;
using hwnp::ParseAdvertisingData;
using hwnp::Vendor;

constexpr const wchar_t* kOriginalBtDll = L"RealtekBTHuawei.orig.dll";

// 本代理 DLL 的完整路径（DllMain 里填），用于定位同目录下的原厂 DLL
wchar_t g_modulePath[MAX_PATH]{};

// 已打开的设备标记（通用路径用）
bool g_deviceOpen = false;
// 记录原厂 RtkApplOpenDevice 打开的句柄，方便回退到 WinRT 后在 CloseDevice 时一并释放
std::atomic<bool> g_origOpened{false};
std::atomic<uintptr_t> g_origHandle{0};
// 广播间隔（来自 RtkSendHciLeSetMultiAdvParam 的结构体，取不到就默认 200ms）
uint32_t g_intervalMs = 200;
// 瑞昱路径降级标记。
// 非华为定制的 Realtek 8852BE/8852BE-VT/8922AE 机器上，原厂 RealtekBTHuawei.dll 的
// 私有 IOCTL（SendHciLeSetMultiAdvParam）往往返回错误码 1，
// 随后 BleStartAdvEx/HB 心跳广播全部失败，手机搜不到电脑或华为分享不可用。
// 第一次发现原厂路径失败后，本进程内所有广播调用改用 WinRT 通用后端。
std::atomic<bool> g_genericFallback{false};

// 三种用户模式：auto / native / compat（lab 暂等同 compat）
enum class BleMode { Auto, Native, Compat, Lab };
BleMode g_bleMode = BleMode::Auto;
const wchar_t* kModeConfig = L"C:\\ProgramData\\HwPcMod\\ble-mode.json";

std::string ReadJsonStringField(const std::string& json, const char* key) {
    const std::string pat = std::string("\"") + key + "\"";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + pat.size());
    if (pos == std::string::npos) return {};
    pos = json.find('"', pos + 1);
    if (pos == std::string::npos) return {};
    const size_t end = json.find('"', pos + 1);
    if (end == std::string::npos) return {};
    return json.substr(pos + 1, end - pos - 1);
}

void LoadBleMode() {
    std::ifstream f(kModeConfig);
    if (!f.good()) { g_bleMode = BleMode::Auto; return; }
    std::string s((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    const std::string val = ReadJsonStringField(s, "mode");
    if (val == "native") g_bleMode = BleMode::Native;
    else if (val == "compat") g_bleMode = BleMode::Compat;
    else if (val == "lab") g_bleMode = BleMode::Lab;
    else g_bleMode = BleMode::Auto;
}

const char* ModeName() {
    switch (g_bleMode) {
        case BleMode::Native: return "native";
        case BleMode::Compat: return "compat";
        case BleMode::Lab: return "lab";
        default: return "auto";
    }
}

// 原厂路径是否值得尝试。非瑞昱一律走通用后端；瑞昱在首次失败后降级。
bool TryOriginal() {
    if (g_bleMode == BleMode::Compat || g_bleMode == BleMode::Lab) return false;
    if (g_bleMode == BleMode::Native) {
        if (AdapterVendor() != Vendor::Realtek) return false;
        return Forwarder::Instance().LoadFor(g_modulePath[0] ? g_modulePath : nullptr, kOriginalBtDll);
    }
    if (AdapterVendor() != Vendor::Realtek) return false;
    if (g_genericFallback.load(std::memory_order_acquire)) return false;
    return Forwarder::Instance().LoadFor(g_modulePath[0] ? g_modulePath : nullptr, kOriginalBtDll);
}

void FallbackToGeneric(const char* reason) {
    bool expected = false;
    if (g_genericFallback.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        Log("Realtek 原厂广播路径失败(%s)，本进程尝试标准 0xFD54 HCI / WinRT 通用后端", reason);
    }
}

void ProxyBtHciLog(const char* msg) {
    if (msg) Log("%s", msg);
}

using OriginalFn = int (*)(uintptr_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t);

// 按名字取原厂导出并调用。返回 -100 表示导出不存在。
int CallOriginal(const char* name, uintptr_t a1, uintptr_t a2, uintptr_t a3,
                 uintptr_t a4, uintptr_t a5, uintptr_t a6) {
    static std::mutex cacheMu;
    static std::map<std::string, OriginalFn> cache;
    OriginalFn fn = nullptr;
    {
        std::lock_guard<std::mutex> lock(cacheMu);
        auto it = cache.find(name);
        if (it == cache.end()) {
            fn = Forwarder::Instance().GetAs<OriginalFn>(name);
            cache.emplace(name, fn);
        } else {
            fn = it->second;
        }
    }
    if (!fn) return -100;
    return fn(a1, a2, a3, a4, a5, a6);
}

}  // namespace

extern "C" {

// ---- 设备生命周期 -------------------------------------------------------

int RtkApplOpenDevice(uintptr_t outHandlePtr, uintptr_t a2, uintptr_t a3, uintptr_t a4,
                                            uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RtkApplOpenDevice", outHandlePtr, a2, a3, a4, a5, a6);
        if (r == 0) {
            if (outHandlePtr != 0) {
                g_origHandle.store(reinterpret_cast<uintptr_t>(*reinterpret_cast<HANDLE*>(outHandlePtr)),
                                   std::memory_order_release);
            }
            g_origOpened.store(true, std::memory_order_release);
            return 0;
        }
        Log("RtkApplOpenDevice(original) 失败 ret=%d", r);
        FallbackToGeneric("RtkApplOpenDevice");
    }
    // Exact ABI from HiConnectivityService.exe 0x1400834D4:
    //   lea rcx, [g_rtkHandle]; call RtkApplOpenDevice; cmp [g_rtkHandle], -1
    // Must write a valid non-INVALID_HANDLE_VALUE sentinel to *outHandlePtr!
    if (outHandlePtr != 0) {
        *reinterpret_cast<HANDLE*>(outHandlePtr) = reinterpret_cast<HANDLE>(static_cast<uintptr_t>(0x1234));
    }
    g_deviceOpen = true;
    Log("RtkApplOpenDevice(generic): vendor=%s hwid=%ls outHandlePtr=%p",
        hwnp::VendorName(AdapterVendor()), hwnp::AdapterHardwareId().c_str(), (void*)outHandlePtr);
    return 0;
}

int RtkApplCloseDevice(uintptr_t devHandle, uintptr_t a2, uintptr_t a3, uintptr_t a4,
                                             uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RtkApplCloseDevice", devHandle, a2, a3, a4, a5, a6);
        g_origOpened.store(false, std::memory_order_release);
        g_origHandle.store(0, std::memory_order_release);
        if (r == 0) return 0;
        Log("RtkApplCloseDevice(original) 失败 ret=%d", r);
        FallbackToGeneric("RtkApplCloseDevice");
    } else if (g_origOpened.exchange(false, std::memory_order_acq_rel)) {
        const uintptr_t h = g_origHandle.exchange(0, std::memory_order_acq_rel);
        if (h != 0 && h == devHandle) {
            (void)CallOriginal("RtkApplCloseDevice", devHandle, a2, a3, a4, a5, a6);
        }
    }
    Log("RtkApplCloseDevice(generic): devHandle=%p", (void*)devHandle);
    g_deviceOpen = false;
    hwpcmod_bth_hci::BthMultiAdvFd54::Instance().StopAll();
    BleBackend::Instance().StopAll();
    return 0;
}

// ---- 广播 ---------------------------------------------------------------
// Exact ABI verified from HiConnectivityService.exe 0x140083E57:
//   rcx (a1) = uint8_t advHandle
//   rdx (a2) = HANDLE dev (g_rtkHandle)
//   r8  (a3) = const uint8_t* advData
//   r9  (a4) = uint32_t advLen (<= 31)
//   [rsp+20] (a5) = const uint8_t* scanRspData
//   [rsp+28] (a6) = uint32_t scanRspLen (<= 31)
int RtkApplSendAdv(uintptr_t advHandle, uintptr_t devHandle, uintptr_t advDataPtr,
                   uintptr_t advLenVal, uintptr_t scanRspPtr, uintptr_t scanRspLenVal) {
    if (TryOriginal()) {
        const int r = CallOriginal("RtkApplSendAdv", advHandle, devHandle, advDataPtr,
                                   advLenVal, scanRspPtr, scanRspLenVal);
        if (r == 0) {
            hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(false, "rtk_orig_ok", &ProxyBtHciLog);
            return 0;
        }
        Log("RtkApplSendAdv(original) 失败 ret=%d，尝试标准 0xFD54 HCI / WinRT 广播", r);
        FallbackToGeneric("RtkApplSendAdv");
    }

    const uint8_t handle = static_cast<uint8_t>(advHandle & 0xFF);
    const uint8_t* advData = reinterpret_cast<const uint8_t*>(advDataPtr);
    const size_t advLen = static_cast<size_t>(static_cast<uint32_t>(advLenVal));
    const uint8_t* scanData = reinterpret_cast<const uint8_t*>(scanRspPtr);
    const size_t scanLen = static_cast<size_t>(static_cast<uint32_t>(scanRspLenVal));

    if (!advData || advLen == 0 || advLen > 255) {
        Log("RtkApplSendAdv(generic): invalid adv buffer handle=%u ptr=%p len=%zu",
            handle, (const void*)advData, advLen);
        return -100;
    }

    LogHex("RtkApplSendAdv(generic): adv", advData, advLen, 64);
    if (scanData && scanLen > 0 && scanLen <= 255) {
        LogHex("RtkApplSendAdv(generic): scanRsp", scanData, scanLen, 64);
    }

    // Native-first probe: try standard Windows IOCTL_BTH_HCI_VENDOR_COMMAND (0x410050) +
    // Google LE_Multi_Advt (0xFD54) which carries full AdvData + ScanResponse.
    // On unsupported radios/drivers, latches unsupported on the very first call with zero stall.
    if (advLen <= 31 &&
        hwpcmod_bth_hci::BthMultiAdvFd54::Instance().Publish(
            handle, advData, advLen, scanData, scanLen, g_intervalMs, g_intervalMs + 25, &ProxyBtHciLog)) {
        hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(false, "generic_fd54_ok", &ProxyBtHciLog);
        return 0;
    }

    AdvertisingData ad;
    std::string err;
    const bool advOk = ParseAdvertisingData(advData, advLen, &ad, &err);
    if (!advOk) {
        Log("RtkApplSendAdv(generic): adv AD 解析失败 (%s)", err.c_str());
    }

    // If Scan Response carries extra ManufacturerData / ServiceData that still fits within the
    // 28-byte WinRT legacy budget, merge it into the same publisher. Never spawn a second
    // companion publisher (handle | 0x80): WinRT assigns a separate random BLE MAC per publisher
    // and doubling active publishers exhausts HCI adv slots / triggers Bluetooth instability.
    if (scanData && scanLen > 0 && scanLen <= 255) {
        AdvertisingData scanAd;
        std::string scanErr;
        if (ParseAdvertisingData(scanData, scanLen, &scanAd, &scanErr)) {
            Log("RtkApplSendAdv(generic): scanRsp parsed: %s", hwnp::DescribeAdvertisingData(scanAd).c_str());
            size_t advUsed = 0;
            for (const auto& m : ad.manufacturer) advUsed += 4 + m.payload.size();
            for (const auto& sd : ad.serviceData) advUsed += 4 + sd.second.size();
            for (const auto& m : scanAd.manufacturer) {
                const size_t need = 4 + m.payload.size();
                if (advUsed + need <= 28) {
                    ad.manufacturer.push_back(m);
                    advUsed += need;
                }
            }
            for (const auto& sd : scanAd.serviceData) {
                const size_t need = 4 + sd.second.size();
                if (advUsed + need <= 28) {
                    ad.serviceData.push_back(sd);
                    advUsed += need;
                }
            }
        }
    }

    if (ad.manufacturer.empty() && ad.serviceData.empty() && ad.raw.empty()) {
        Log("RtkApplSendAdv(generic): handle=%u no publishable AD payload", handle);
        return -100;
    }
    Log("RtkApplSendAdv(generic): handle=%u %s", handle, hwnp::DescribeAdvertisingData(ad).c_str());

    hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(true, "rtk_and_fd54_failed_winrt_fallback", &ProxyBtHciLog);
    if (!BleBackend::Instance().Available()) {
        Log("RtkApplSendAdv(generic): WinRT 广播后端不可用");
        return -100;
    }
    if (!BleBackend::Instance().Start(handle, ad, g_intervalMs, &err)) {
        Log("RtkApplSendAdv(generic): 发布失败 (%s)", err.c_str());
        return -100;
    }
    return 0;
}

int RtkApplCloseAdv(uintptr_t advHandle, uintptr_t devHandle, uintptr_t a3,
                                          uintptr_t a4, uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RtkApplCloseAdv", advHandle, devHandle, a3, a4, a5, a6);
        if (r == 0) return 0;
        Log("RtkApplCloseAdv(original) 失败 ret=%d，仍按通用路径收尾", r);
        FallbackToGeneric("RtkApplCloseAdv");
    }
    const uint8_t handle = static_cast<uint8_t>(advHandle & 0xFF);
    Log("RtkApplCloseAdv(generic): handle=%u", handle);
    hwpcmod_bth_hci::BthMultiAdvFd54::Instance().Stop(handle);
    BleBackend::Instance().Stop(handle);
    return 0;
}

// 原厂语义：下发 LE Set Multi Advertising Parameters。
// 通用路径下我们没有多广播能力，只记录参数（含广播间隔）并返回成功。
int RtkSendHciLeSetMultiAdvParam(uintptr_t ctx, uintptr_t param,
                                                       uintptr_t a3, uintptr_t a4, uintptr_t a5,
                                                       uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RtkSendHciLeSetMultiAdvParam", ctx, param, a3, a4, a5, a6);
        if (r == 0) return 0;
        Log("RtkSendHciLeSetMultiAdvParam(original) 失败 ret=%d", r);
        FallbackToGeneric("RtkSendHciLeSetMultiAdvParam");
    }
    // 结构体第 0x15 字节在原厂实现里被读取并做范围判断，这里整体打印便于比对
    LogHex("RtkSendHciLeSetMultiAdvParam(generic): param", reinterpret_cast<const void*>(param), 32,
           32);
    if (param) {
        // HCI LE Set Advertising Parameters 的 interval 位于 offset 8..11（min/max, 0.625ms 单位）
        const uint8_t* p = reinterpret_cast<const uint8_t*>(param);
        const uint16_t minInt = static_cast<uint16_t>(p[8] | (p[9] << 8));
        if (minInt >= 0x20 && minInt <= 0x4000) {
            g_intervalMs = static_cast<uint32_t>(minInt) * 625 / 1000;
            Log("RtkSendHciLeSetMultiAdvParam(generic): advInterval=%ums", g_intervalMs);
        }
    }
    return 0;
}

// ---- HCI 事件观察 -------------------------------------------------------
// 原厂靠驱动上报 HCI 事件；通用路径改用系统 BLE 栈，这里保持“成功”避免上层报错。

int RTKStartWatchHciConnCompEvent(uintptr_t cb, uintptr_t a2, uintptr_t a3,
                                                        uintptr_t a4, uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RTKStartWatchHciConnCompEvent", cb, a2, a3, a4, a5, a6);
        if (r == 0) return 0;
        FallbackToGeneric("RTKStartWatchHciConnCompEvent");
    }
    Log("RTKStartWatchHciConnCompEvent(generic): cb=%p (no-op)", (void*)cb);
    return 0;
}

int RTKStartWatchHciDisconnEvent(uintptr_t cb, uintptr_t a2, uintptr_t a3,
                                                       uintptr_t a4, uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RTKStartWatchHciDisconnEvent", cb, a2, a3, a4, a5, a6);
        if (r == 0) return 0;
        FallbackToGeneric("RTKStartWatchHciDisconnEvent");
    }
    Log("RTKStartWatchHciDisconnEvent(generic): cb=%p (no-op)", (void*)cb);
    return 0;
}

int RTKStopWatchHciEvent(uintptr_t a1, uintptr_t a2, uintptr_t a3,
                                               uintptr_t a4, uintptr_t a5, uintptr_t a6) {
    if (TryOriginal()) {
        const int r = CallOriginal("RTKStopWatchHciEvent", a1, a2, a3, a4, a5, a6);
        if (r == 0) return 0;
        FallbackToGeneric("RTKStopWatchHciEvent");
    }
    Log("RTKStopWatchHciEvent(generic) (no-op)");
    return 0;
}

}  // extern "C"

BOOL APIENTRY DllMain(HMODULE module, DWORD reason, LPVOID lpReserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(module);
        GetModuleFileNameW(module, g_modulePath, MAX_PATH);
        hwnp::Init(g_modulePath);
        LoadBleMode();
        hwnp::Log("BleMode=%s", ModeName());
        if (g_bleMode == BleMode::Lab) hwnp::StartGattActivationTrace();
    } else if (reason == DLL_PROCESS_DETACH && lpReserved == nullptr) {
        hwpcmod_bth_hci::BthMultiAdvFd54::Instance().StopAll();
    }
    return TRUE;
}
