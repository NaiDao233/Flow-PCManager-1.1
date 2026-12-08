#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Devices.Bluetooth.Advertisement.h>
#include <setupapi.h>
#include <devpkey.h>
#include "bth_multi_adv_fd54.h"

namespace hwpcmod_intel_ble {

using LogFn = void (*)(const char* msg);

// Exact ABI verified from HiConnectivityService.exe 1.0.0.31:
//   IntelAdvHandleAdapter::SendAdvertise (0x140056FB0) & RtkAdvHandleAdapter::SendAdvertise (0x14005AA90)
//   Object layout: this + 0x208 = uint8_t instanceId (1..5)
struct HwBleAdvParam {
    const uint8_t* advData;      // +0x00
    uint32_t       advLen;       // +0x08
    uint32_t       _pad0;        // +0x0C
    const uint8_t* scanRspData;  // +0x10
    uint32_t       scanRspLen;   // +0x18
    uint32_t       _pad1[3];     // +0x1C..0x24
    uint32_t       minInterval;  // +0x28
    uint32_t       maxInterval;  // +0x2C
};

struct ParsedAd {
    struct Mfr {
        uint16_t companyId = 0;
        std::vector<uint8_t> payload;
    };
    std::vector<Mfr> manufacturer;
    std::vector<std::pair<uint16_t, std::vector<uint8_t>>> serviceData;
    std::vector<std::pair<uint8_t, std::vector<uint8_t>>> customRaw;
};

inline bool IsWinRtAllowedRawType(uint8_t type) {
    if (type == 0x16 || type == 0x20 || type == 0x21) return true;
    if (type <= 0x1F || type == 0x24 || type == 0x3D || type == 0xFF) return false;
    return true;
}

inline bool ParseLtv(const uint8_t* data, size_t len, ParsedAd* out) {
    if (!data || len == 0 || len > 255 || !out) return false;
    size_t pos = 0;
    bool any = false;
    while (pos < len) {
        const uint8_t fieldLen = data[pos];
        if (fieldLen == 0) break;
        if (pos + 1 + fieldLen > len) break;
        const uint8_t type = data[pos + 1];
        const uint8_t* val = data + pos + 2;
        const size_t valLen = fieldLen - 1;
        any = true;
        if (type == 0xFF && valLen >= 2) {
            ParsedAd::Mfr m;
            m.companyId = static_cast<uint16_t>(val[0] | (val[1] << 8));
            m.payload.assign(val + 2, val + valLen);
            out->manufacturer.push_back(std::move(m));
        } else if (type == 0x16 && valLen >= 2) {
            const uint16_t uuid = static_cast<uint16_t>(val[0] | (val[1] << 8));
            out->serviceData.emplace_back(uuid, std::vector<uint8_t>(val + 2, val + valLen));
        } else if (IsWinRtAllowedRawType(type)) {
            out->customRaw.emplace_back(type, std::vector<uint8_t>(val, val + valLen));
        }
        pos += 1 + fieldLen;
    }
    return any;
}

inline void MergeScanRspIfFits(ParsedAd* primary, const uint8_t* scanData, size_t scanLen) {
    if (!primary || !scanData || scanLen == 0 || scanLen > 255) return;
    ParsedAd scanAd;
    if (!ParseLtv(scanData, scanLen, &scanAd)) return;
    size_t used = 0;
    for (const auto& m : primary->manufacturer) used += 4 + m.payload.size();
    for (const auto& sd : primary->serviceData) used += 4 + sd.second.size();
    for (const auto& m : scanAd.manufacturer) {
        const size_t need = 4 + m.payload.size();
        if (used + need <= 28) {
            primary->manufacturer.push_back(m);
            used += need;
        }
    }
    for (const auto& sd : scanAd.serviceData) {
        const size_t need = 4 + sd.second.size();
        if (used + need <= 28) {
            primary->serviceData.push_back(sd);
            used += need;
        }
    }
}

class WinRtBleFallback {
public:
    static WinRtBleFallback& Instance() {
        static WinRtBleFallback inst;
        return inst;
    }

    bool Publish(uint8_t instanceId, const HwBleAdvParam* param, LogFn logFn) {
        if (!param || !param->advData || param->advLen == 0 || param->advLen > 255) {
            return false;
        }
        ParsedAd ad;
        ParseLtv(param->advData, param->advLen, &ad);
        if (param->scanRspData && param->scanRspLen > 0 && param->scanRspLen <= 255) {
            MergeScanRspIfFits(&ad, param->scanRspData, param->scanRspLen);
        }
        if (ad.manufacturer.empty() && ad.serviceData.empty() && ad.customRaw.empty()) {
            if (logFn) {
                char buf[160];
                _snprintf_s(buf, sizeof(buf), _TRUNCATE,
                            "intel-ble-fallback: instance=%u no WinRT-publishable AD sections (advLen=%u)",
                            instanceId, param->advLen);
                logFn(buf);
            }
            return false;
        }

        std::lock_guard<std::mutex> lock(mu_);
        EnsureApartmentLocked();

        auto prev = publishers_.find(instanceId);
        if (prev != publishers_.end()) {
            try { prev->second.Stop(); } catch (...) {}
            publishers_.erase(prev);
        }

        // Pure legacy advertising only: never mix BT 5.0 Extended Advertising or spawn extra
        // companion publishers, which exhausts Intel BE211 HCI adv slots and disrupts GATT/SPP auth.
        if (TryStartLocked(instanceId, ad, true, logFn)) return true;
        if (!ad.customRaw.empty() && (!ad.manufacturer.empty() || !ad.serviceData.empty())) {
            return TryStartLocked(instanceId, ad, false, logFn);
        }
        return false;
    }

    void Stop(uint8_t instanceId) {
        std::lock_guard<std::mutex> lock(mu_);
        auto it = publishers_.find(instanceId);
        if (it == publishers_.end()) return;
        try { it->second.Stop(); } catch (...) {}
        publishers_.erase(it);
    }

    void StopAll() {
        std::lock_guard<std::mutex> lock(mu_);
        for (auto& kv : publishers_) {
            try { kv.second.Stop(); } catch (...) {}
        }
        publishers_.clear();
    }

private:
    using Publisher = winrt::Windows::Devices::Bluetooth::Advertisement::BluetoothLEAdvertisementPublisher;
    using Advertisement = winrt::Windows::Devices::Bluetooth::Advertisement::BluetoothLEAdvertisement;
    using MfrData = winrt::Windows::Devices::Bluetooth::Advertisement::BluetoothLEManufacturerData;
    using DataSection = winrt::Windows::Devices::Bluetooth::Advertisement::BluetoothLEAdvertisementDataSection;
    using PubStatus = winrt::Windows::Devices::Bluetooth::Advertisement::BluetoothLEAdvertisementPublisherStatus;

    static winrt::Windows::Storage::Streams::IBuffer MakeBuffer(const std::vector<uint8_t>& bytes) {
        winrt::Windows::Storage::Streams::DataWriter writer;
        writer.WriteBytes(winrt::array_view<const uint8_t>(bytes));
        return writer.DetachBuffer();
    }

    void EnsureApartmentLocked() {
        if (aptReady_) return;
        try {
            winrt::init_apartment(winrt::apartment_type::multi_threaded);
        } catch (const winrt::hresult_error&) {
            // RPC_E_CHANGED_MODE means this thread already initialized COM/WinRT; continue cleanly.
        }
        aptReady_ = true;
    }

    bool TryStartLocked(uint8_t instanceId, const ParsedAd& ad, bool includeCustomRaw, LogFn logFn) {
        constexpr size_t kMaxLegacyPayloadBytes = 28;
        size_t used = 0;
        try {
            Advertisement adv;
            for (const auto& m : ad.manufacturer) {
                const size_t need = 4 + m.payload.size();
                if (used + need > kMaxLegacyPayloadBytes) continue;
                MfrData md;
                md.CompanyId(m.companyId);
                md.Data(MakeBuffer(m.payload));
                adv.ManufacturerData().Append(md);
                used += need;
            }
            for (const auto& sd : ad.serviceData) {
                const size_t need = 4 + sd.second.size();
                if (used + need > kMaxLegacyPayloadBytes) continue;
                std::vector<uint8_t> buf;
                buf.reserve(2 + sd.second.size());
                buf.push_back(static_cast<uint8_t>(sd.first & 0xFF));
                buf.push_back(static_cast<uint8_t>(sd.first >> 8));
                buf.insert(buf.end(), sd.second.begin(), sd.second.end());
                DataSection sec;
                sec.DataType(0x16);
                sec.Data(MakeBuffer(buf));
                adv.DataSections().Append(sec);
                used += need;
            }
            if (includeCustomRaw) {
                for (const auto& r : ad.customRaw) {
                    const size_t need = 2 + r.second.size();
                    if (used + need > kMaxLegacyPayloadBytes) continue;
                    DataSection sec;
                    sec.DataType(r.first);
                    sec.Data(MakeBuffer(r.second));
                    adv.DataSections().Append(sec);
                    used += need;
                }
            }
            if (used == 0) return false;

            Publisher pub(adv);
            pub.Start();
            const auto st = pub.Status();
            if (st == PubStatus::Aborted) {
                try { pub.Stop(); } catch (...) {}
                if (logFn) {
                    char msg[160];
                    _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                                "intel-ble-fallback: WinRT Start aborted instance=%u", instanceId);
                    logFn(msg);
                }
                return false;
            }
            publishers_.emplace(instanceId, std::move(pub));
            if (logFn) {
                char msg[192];
                _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                            "intel-ble-fallback: WinRT publish OK instance=%u mfr=%zu svc=%zu bytes=%zu status=%d",
                            instanceId, ad.manufacturer.size(), ad.serviceData.size(), used, static_cast<int>(st));
                logFn(msg);
            }
            return true;
        } catch (const winrt::hresult_error& e) {
            if (logFn) {
                char msg[208];
                _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                            "intel-ble-fallback: WinRT publish exception instance=%u customRaw=%d hr=0x%08X",
                            instanceId, includeCustomRaw ? 1 : 0, static_cast<unsigned>(e.code()));
                logFn(msg);
            }
            return false;
        }
    }

    std::mutex mu_;
    bool aptReady_ = false;
    std::map<uint8_t, Publisher> publishers_;
};

// ---- IntelAdvHandleAdapter VTable Runtime Auto-Fallback Hook ----

using IntelStopFn = int (*)(void* self);
using IntelSendFn = int (*)(void* self, const HwBleAdvParam* param);

inline IntelStopFn g_origIntelForceStopAdv = nullptr;
inline IntelStopFn g_origIntelStopAdv = nullptr;
inline IntelSendFn g_origIntelSendAdv = nullptr;
inline LogFn g_bleLogFn = nullptr;
inline std::atomic<bool> g_fallbackActive{false};
inline std::atomic<bool> g_firstFallbackLogged{false};

inline uint8_t ReadInstanceId(void* self) {
    if (!self) return 0;
    return *(reinterpret_cast<const uint8_t*>(self) + 0x208);
}

inline int HookedIntelForceStopAdv(void* self) {
    if (g_fallbackActive.load(std::memory_order_acquire)) {
        WinRtBleFallback::Instance().Stop(ReadInstanceId(self));
        return 0;
    }
    return g_origIntelForceStopAdv ? g_origIntelForceStopAdv(self) : 0;
}

inline int HookedIntelStopAdv(void* self) {
    if (g_fallbackActive.load(std::memory_order_acquire)) {
        WinRtBleFallback::Instance().Stop(ReadInstanceId(self));
        return 0;
    }
    return g_origIntelStopAdv ? g_origIntelStopAdv(self) : 0;
}

inline int HookedIntelSendAdv(void* self, const HwBleAdvParam* param) {
    const uint8_t instId = ReadInstanceId(self);
    if (!g_fallbackActive.load(std::memory_order_acquire)) {
        // Native-first: on working Intel cards (AX200/AX201/AX210/AX211/BE200/BE211-fixed/etc.),
        // native succeeds (rc == 0) and we stay 100% transparent with zero behavior change.
        const int rc = g_origIntelSendAdv ? g_origIntelSendAdv(self, param) : 1;
        if (rc == 0) {
            hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(false, "intel_native_ok", g_bleLogFn);
            return 0;
        }
        g_fallbackActive.store(true, std::memory_order_release);
        if (!g_firstFallbackLogged.exchange(true) && g_bleLogFn) {
            char msg[224];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "intel-ble-fallback: native IntelAdvHandleAdapter::SendAdvertise failed (ret=%d, instance=%u); switching to Windows WinRT BLE publisher",
                        rc, instId);
            g_bleLogFn(msg);
        }
    }

    hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(true, "intel_native_failed_winrt_fallback", g_bleLogFn);
    if (WinRtBleFallback::Instance().Publish(instId, param, g_bleLogFn)) {
        return 0;
    }
    return 1;
}

// ---- Intel PCIe Bluetooth (BE211 / CNVio3) Extended Multi-Adv Version Fix ----
// HiConnectivityService.exe 1.0.0.31 GetBtDeviceInstanceId (0x140089FD0) only accepts
// Bluetooth device instance IDs starting with L"USB" or L"QCA_SHB", ignoring Intel's new
// PCIe-enumerated Bluetooth controllers (e.g. BE211 PCI\VEN_8086&DEV_E376). As a result,
// IsExtendedMultiAdvSupported (0x1400801B0) returns false and skips ApplSendAdvExtend (0xFC3B).
// This in-memory detour calls the original function first; only when it returns false do we
// verify Windows build >= 19041 (2004) and a present PCI\VEN_8086 Bluetooth driver >= 21.70.

using IsExtMultiAdvFn = bool (*)();
inline IsExtMultiAdvFn g_origIsExtMultiAdv = nullptr;
inline std::atomic<int> g_pcieBtFixResult{-1}; // -1=unchecked, 0=no, 1=yes

inline bool HasModernIntelPcieBtDriver(LogFn logFn) {
    const int cached = g_pcieBtFixResult.load(std::memory_order_acquire);
    if (cached >= 0) return cached == 1;

    // Check Windows build >= 19041 (Windows 10 2004 / Windows 11) via RtlGetVersion
    DWORD buildNum = 0;
    if (HMODULE hNtdll = GetModuleHandleW(L"ntdll.dll")) {
        using RtlGetVersionFn = LONG (WINAPI*)(PRTL_OSVERSIONINFOW);
        auto fnRtl = reinterpret_cast<RtlGetVersionFn>(GetProcAddress(hNtdll, "RtlGetVersion"));
        if (fnRtl) {
            RTL_OSVERSIONINFOW vi{};
            vi.dwOSVersionInfoSize = sizeof(vi);
            if (fnRtl(&vi) == 0) {
                buildNum = vi.dwBuildNumber;
            }
        }
    }
    if (buildNum < 19041u) {
        g_pcieBtFixResult.store(0, std::memory_order_release);
        return false;
    }

    // Dynamically load SetupAPI.dll so we add zero hard import dependency
    HMODULE hSetup = LoadLibraryW(L"setupapi.dll");
    if (!hSetup) {
        g_pcieBtFixResult.store(0, std::memory_order_release);
        return false;
    }
    using GetClassDevsWFn = HDEVINFO (WINAPI*)(const GUID*, PCWSTR, HWND, DWORD);
    using EnumDevInfoFn   = BOOL (WINAPI*)(HDEVINFO, DWORD, PSP_DEVINFO_DATA);
    using GetInstIdWFn    = BOOL (WINAPI*)(HDEVINFO, PSP_DEVINFO_DATA, PWSTR, DWORD, PDWORD);
    using GetDevPropWFn   = BOOL (WINAPI*)(HDEVINFO, PSP_DEVINFO_DATA, const DEVPROPKEY*, DEVPROPTYPE*, PBYTE, DWORD, PDWORD, DWORD);
    using DestroyListFn   = BOOL (WINAPI*)(HDEVINFO);

    auto fnClassDevs = reinterpret_cast<GetClassDevsWFn>(GetProcAddress(hSetup, "SetupDiGetClassDevsW"));
    auto fnEnum      = reinterpret_cast<EnumDevInfoFn>(GetProcAddress(hSetup, "SetupDiEnumDeviceInfo"));
    auto fnInstId    = reinterpret_cast<GetInstIdWFn>(GetProcAddress(hSetup, "SetupDiGetDeviceInstanceIdW"));
    auto fnProp      = reinterpret_cast<GetDevPropWFn>(GetProcAddress(hSetup, "SetupDiGetDevicePropertyW"));
    auto fnDestroy   = reinterpret_cast<DestroyListFn>(GetProcAddress(hSetup, "SetupDiDestroyDeviceInfoList"));

    bool matched = false;
    if (fnClassDevs && fnEnum && fnInstId && fnProp && fnDestroy) {
        // GUID_DEVCLASS_BLUETOOTH = {e0cbf06c-cd8b-4647-bb8a-263b43f0f974}
        static constexpr GUID kBtClassGuid = {
            0xe0cbf06c, 0xcd8b, 0x4647, { 0xbb, 0x8a, 0x26, 0x3b, 0x43, 0xf0, 0xf9, 0x74 }
        };
        // DEVPKEY_Device_DriverVersion = {a8b865dd-2e3d-4094-ad97-e593a70c75d6}, pid 3
        static constexpr DEVPROPKEY kKeyDriverVer = {
            { 0xa8b865dd, 0x2e3d, 0x4094, { 0xad, 0x97, 0xe5, 0x93, 0xa7, 0x0c, 0x75, 0xd6 } }, 3
        };

        HDEVINFO devs = fnClassDevs(&kBtClassGuid, nullptr, nullptr, DIGCF_PRESENT);
        if (devs != INVALID_HANDLE_VALUE) {
            SP_DEVINFO_DATA devInfo{};
            devInfo.cbSize = sizeof(devInfo);
            for (DWORD i = 0; fnEnum(devs, i, &devInfo); ++i) {
                wchar_t instId[512] = {};
                if (!fnInstId(devs, &devInfo, instId, 512, nullptr)) continue;
                // Match PCI\VEN_8086... (case-insensitive)
                if (_wcsnicmp(instId, L"PCI\\VEN_8086", 12) != 0) continue;

                DEVPROPTYPE propType = 0;
                wchar_t verStr[128] = {};
                DWORD reqSize = 0;
                if (!fnProp(devs, &devInfo, &kKeyDriverVer, &propType,
                            reinterpret_cast<PBYTE>(verStr), sizeof(verStr), &reqSize, 0)) {
                    continue;
                }
                unsigned major = 0, minor = 0;
                if (swscanf_s(verStr, L"%u.%u", &major, &minor) >= 2) {
                    if (major > 21u || (major == 21u && minor >= 70u)) {
                        matched = true;
                        if (logFn) {
                            char msg[256];
                            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                                        "intel-ble-pcie-fix: detected %ls (driver %ls, Win build %lu); enabling native ApplSendAdvExtend (0xFC3B)",
                                        instId, verStr, buildNum);
                            logFn(msg);
                        }
                        break;
                    }
                }
            }
            fnDestroy(devs);
        }
    }
    FreeLibrary(hSetup);
    g_pcieBtFixResult.store(matched ? 1 : 0, std::memory_order_release);
    return matched;
}

inline bool HookedIsExtendedMultiAdvSupported() {
    if (g_origIsExtMultiAdv && g_origIsExtMultiAdv()) {
        return true;
    }
    return HasModernIntelPcieBtDriver(g_bleLogFn);
}

inline bool InstallIntelExtendedAdvVersionFix(HMODULE hMain, LogFn logFn) {
    if (!hMain) return false;
    g_bleLogFn = logFn;

    auto base = reinterpret_cast<BYTE*>(hMain);
    auto dos = reinterpret_cast<PIMAGE_DOS_HEADER>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;

    // Exact 18-byte prologue fingerprint for HiConnectivityService.exe 1.0.0.31 @ 0x1400801B0:
    //   40 53                               push rbx
    //   48 81 EC 90 01 00 00                sub rsp, 190h
    //   48 C7 44 24 30 FE FF FF FF          mov qword ptr [rsp+30h], -2
    constexpr DWORD kFnRva = 0x801B0;
    constexpr size_t kPrologueLen = 18;
    if (nt->OptionalHeader.SizeOfImage < kFnRva + kPrologueLen) return false;

    static constexpr BYTE kExpected[kPrologueLen] = {
        0x40, 0x53,
        0x48, 0x81, 0xEC, 0x90, 0x01, 0x00, 0x00,
        0x48, 0xC7, 0x44, 0x24, 0x30, 0xFE, 0xFF, 0xFF, 0xFF
    };
    BYTE* fn = base + kFnRva;
    if (memcmp(fn, kExpected, kPrologueLen) != 0) {
        return false;
    }

    auto* tramp = static_cast<BYTE*>(VirtualAlloc(nullptr, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE));
    if (!tramp) return false;

    memcpy(tramp, kExpected, kPrologueLen);
    tramp[kPrologueLen + 0] = 0xFF;
    tramp[kPrologueLen + 1] = 0x25;
    tramp[kPrologueLen + 2] = 0x00;
    tramp[kPrologueLen + 3] = 0x00;
    tramp[kPrologueLen + 4] = 0x00;
    tramp[kPrologueLen + 5] = 0x00;
    const uint64_t resumeAddr = reinterpret_cast<uint64_t>(fn + kPrologueLen);
    memcpy(tramp + kPrologueLen + 6, &resumeAddr, sizeof(resumeAddr));

    DWORD oldTrampProt = 0;
    VirtualProtect(tramp, 64, PAGE_EXECUTE_READ, &oldTrampProt);
    FlushInstructionCache(GetCurrentProcess(), tramp, 64);
    g_origIsExtMultiAdv = reinterpret_cast<IsExtMultiAdvFn>(tramp);

    DWORD oldProt = 0;
    if (!VirtualProtect(fn, kPrologueLen, PAGE_EXECUTE_READWRITE, &oldProt)) {
        return false;
    }
    BYTE patch[kPrologueLen] = {
        0xFF, 0x25, 0x00, 0x00, 0x00, 0x00,
        0, 0, 0, 0, 0, 0, 0, 0,
        0x90, 0x90, 0x90, 0x90
    };
    const uint64_t hookAddr = reinterpret_cast<uint64_t>(&HookedIsExtendedMultiAdvSupported);
    memcpy(patch + 6, &hookAddr, sizeof(hookAddr));
    memcpy(fn, patch, kPrologueLen);
    FlushInstructionCache(GetCurrentProcess(), fn, kPrologueLen);
    VirtualProtect(fn, kPrologueLen, oldProt, &oldProt);
    return true;
}

// ---- QualcommAdvHandleAdapter VTable Runtime Auto-Fallback Hook ----
// Exact ABI verified from HiConnectivityService.exe 1.0.0.31:
//   vtable @ 0x14014EBA8, instanceId @ this + 0x10 (verified at 0x1400598F0)
//   Native-first (\\.\ATHAMPFL IOCTL 0x2A0504) -> standard 0xFD54 HCI -> WinRT BLE fallback.

inline IntelStopFn g_origQcaForceStopAdv = nullptr;
inline IntelStopFn g_origQcaStopAdv = nullptr;
inline IntelSendFn g_origQcaSendAdv = nullptr;
inline std::atomic<int> g_qcaMode{0}; // 0=native, 1=fd54, 2=winrt

inline uint8_t ReadQcaInstanceId(void* self) {
    if (!self) return 0;
    return *(reinterpret_cast<const uint8_t*>(self) + 0x10);
}

inline int HookedQcaForceStopAdv(void* self) {
    const int mode = g_qcaMode.load(std::memory_order_acquire);
    if (mode == 1) {
        hwpcmod_bth_hci::BthMultiAdvFd54::Instance().Stop(ReadQcaInstanceId(self));
        return 0;
    }
    if (mode == 2) {
        WinRtBleFallback::Instance().Stop(ReadQcaInstanceId(self));
        return 0;
    }
    return g_origQcaForceStopAdv ? g_origQcaForceStopAdv(self) : 0;
}

inline int HookedQcaStopAdv(void* self) {
    const int mode = g_qcaMode.load(std::memory_order_acquire);
    if (mode == 1) {
        hwpcmod_bth_hci::BthMultiAdvFd54::Instance().Stop(ReadQcaInstanceId(self));
        return 0;
    }
    if (mode == 2) {
        WinRtBleFallback::Instance().Stop(ReadQcaInstanceId(self));
        return 0;
    }
    return g_origQcaStopAdv ? g_origQcaStopAdv(self) : 0;
}

inline int HookedQcaSendAdv(void* self, const HwBleAdvParam* param) {
    const uint8_t instId = ReadQcaInstanceId(self);
    int mode = g_qcaMode.load(std::memory_order_acquire);
    if (mode == 0) {
        const int rc = g_origQcaSendAdv ? g_origQcaSendAdv(self, param) : 1;
        if (rc == 0) {
            hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(false, "qca_native_ok", g_bleLogFn);
            return 0;
        }
        if (g_bleLogFn) {
            char msg[224];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "qca-ble-fallback: native QualcommAdvHandleAdapter::SendAdvertise failed (ret=%d, instance=%u); probing 0xFD54 HCI",
                        rc, instId);
            g_bleLogFn(msg);
        }
        mode = 1;
    }

    if (mode == 1 && param && param->advData && param->advLen > 0) {
        if (hwpcmod_bth_hci::BthMultiAdvFd54::Instance().Publish(
                instId, param->advData, param->advLen,
                param->scanRspData, param->scanRspLen,
                param->minInterval, param->maxInterval, g_bleLogFn)) {
            g_qcaMode.store(1, std::memory_order_release);
            hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(false, "qca_fd54_ok", g_bleLogFn);
            return 0;
        }
        g_qcaMode.store(2, std::memory_order_release);
    }

    hwpcmod_bth_hci::UpdateRuntimeBleFallbackFlag(true, "qca_native_and_fd54_failed_winrt_fallback", g_bleLogFn);
    if (WinRtBleFallback::Instance().Publish(instId, param, g_bleLogFn)) {
        return 0;
    }
    return 1;
}

inline bool InstallQualcommBleVtableHook(HMODULE hMain, LogFn logFn) {
    if (!hMain) return false;
    g_bleLogFn = logFn;

    auto base = reinterpret_cast<BYTE*>(hMain);
    auto dos = reinterpret_cast<PIMAGE_DOS_HEADER>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;

    constexpr DWORD kVtableRva = 0x14EBA8;
    if (nt->OptionalHeader.SizeOfImage < kVtableRva + 7 * sizeof(uintptr_t)) return false;

    static constexpr DWORD kExpectedSlots[7] = {
        0x592F0, 0x59320, 0x59490, 0x59600, 0x59830, 0x59A70, 0x5A100
    };
    auto vtable = reinterpret_cast<uintptr_t*>(base + kVtableRva);
    const uintptr_t imgBase = reinterpret_cast<uintptr_t>(base);
    for (int i = 0; i < 7; ++i) {
        if (vtable[i] != imgBase + kExpectedSlots[i]) {
            return false;
        }
    }

    DWORD oldProt = 0;
    if (!VirtualProtect(&vtable[3], 3 * sizeof(uintptr_t), PAGE_READWRITE, &oldProt)) {
        return false;
    }
    g_origQcaForceStopAdv = reinterpret_cast<IntelStopFn>(vtable[3]);
    g_origQcaStopAdv      = reinterpret_cast<IntelStopFn>(vtable[4]);
    g_origQcaSendAdv      = reinterpret_cast<IntelSendFn>(vtable[5]);
    vtable[3] = reinterpret_cast<uintptr_t>(&HookedQcaForceStopAdv);
    vtable[4] = reinterpret_cast<uintptr_t>(&HookedQcaStopAdv);
    vtable[5] = reinterpret_cast<uintptr_t>(&HookedQcaSendAdv);
    VirtualProtect(&vtable[3], 3 * sizeof(uintptr_t), oldProt, &oldProt);
    return true;
}

inline bool InstallIntelBleVtableHook(HMODULE hMain, LogFn logFn) {
    if (!hMain) return false;
    g_bleLogFn = logFn;

    auto base = reinterpret_cast<BYTE*>(hMain);
    auto dos = reinterpret_cast<PIMAGE_DOS_HEADER>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;

    // Exact fingerprint for HiConnectivityService.exe 1.0.0.31 IntelAdvHandleAdapter vtable @ 0x14014E680
    constexpr DWORD kVtableRva = 0x14E680;
    if (nt->OptionalHeader.SizeOfImage < kVtableRva + 7 * sizeof(uintptr_t)) return false;

    static constexpr DWORD kExpectedSlots[7] = {
        0x56700, 0x56730, 0x568A0, 0x56A80, 0x56D70, 0x56FB0, 0x576A0
    };
    auto vtable = reinterpret_cast<uintptr_t*>(base + kVtableRva);
    const uintptr_t imgBase = reinterpret_cast<uintptr_t>(base);
    for (int i = 0; i < 7; ++i) {
        if (vtable[i] != imgBase + kExpectedSlots[i]) {
            return false;
        }
    }

    DWORD oldProt = 0;
    if (!VirtualProtect(&vtable[3], 3 * sizeof(uintptr_t), PAGE_READWRITE, &oldProt)) {
        return false;
    }
    g_origIntelForceStopAdv = reinterpret_cast<IntelStopFn>(vtable[3]);
    g_origIntelStopAdv      = reinterpret_cast<IntelStopFn>(vtable[4]);
    g_origIntelSendAdv      = reinterpret_cast<IntelSendFn>(vtable[5]);
    vtable[3] = reinterpret_cast<uintptr_t>(&HookedIntelForceStopAdv);
    vtable[4] = reinterpret_cast<uintptr_t>(&HookedIntelStopAdv);
    vtable[5] = reinterpret_cast<uintptr_t>(&HookedIntelSendAdv);
    VirtualProtect(&vtable[3], 3 * sizeof(uintptr_t), oldProt, &oldProt);
    return true;
}

} // namespace hwpcmod_intel_ble
