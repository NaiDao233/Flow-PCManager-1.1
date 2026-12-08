// SPDX-License-Identifier: AGPL-3.0-or-later
#include "common.h"

#include <setupapi.h>
#include <devguid.h>
#include <initguid.h>

#include <cstdarg>
#include <mutex>
#include <vector>

#pragma comment(lib, "setupapi.lib")

namespace hwnp {
namespace {

constexpr const wchar_t* kLogDir = L"C:\\ProgramData\\HwPcMod\\ble-mode";
constexpr const wchar_t* kLogFile = L"C:\\ProgramData\\HwPcMod\\ble-mode\\proxy.log";

std::mutex g_logMutex;
FILE* g_logFile = nullptr;
Vendor g_vendor = Vendor::Unknown;
std::wstring g_hardwareId;

void OpenLogLocked() {
    if (g_logFile) return;
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod", nullptr);
    CreateDirectoryW(kLogDir, nullptr);
    g_logFile = _wfopen(kLogFile, L"a");
    if (!g_logFile) {
        OutputDebugStringW(L"HwNicPatch: cannot open log file\n");
    }
}

// 从硬件 ID 里取出 USB\VID_xxxx / PCI\VEN_xxxx
bool ExtractIds(const std::wstring& hwid, unsigned* vid, unsigned* pid, bool* isPci) {
    *vid = 0;
    *pid = 0;
    *isPci = false;
    const wchar_t* vidTag = wcsstr(hwid.c_str(), L"VID_");
    if (!vidTag) {
        vidTag = wcsstr(hwid.c_str(), L"VEN_");
        if (vidTag) *isPci = true;
    }
    if (!vidTag) return false;
    *vid = static_cast<unsigned>(wcstoul(vidTag + 4, nullptr, 16));
    const wchar_t* pidTag = wcsstr(hwid.c_str(), L"PID_");
    if (!pidTag) pidTag = wcsstr(hwid.c_str(), L"DEV_");
    if (pidTag) *pid = static_cast<unsigned>(wcstoul(pidTag + 4, nullptr, 16));
    return true;
}

Vendor VendorFromVid(unsigned vid) {
    switch (vid) {
        case 0x0BDA:  // Realtek
            return Vendor::Realtek;
        case 0x8087:  // Intel
            return Vendor::Intel;
        case 0x0E8D:  // MediaTek (USB)
        case 0x14C3:  // MediaTek (PCI)
        case 0x0489:  // Foxconn / MediaTek
            return Vendor::MediaTek;
        case 0x0CF3:  // Qualcomm Atheros (USB)
        case 0x04CA:  // Lite-On / Qualcomm
        case 0x17CB:  // Qualcomm (PCI)
            return Vendor::Qualcomm;
        default:
            return Vendor::Other;
    }
}

static bool ContainsInsensitive(const std::wstring& hay, const wchar_t* needle) {
    if (!needle || !*needle) return false;
    const size_t nLen = wcslen(needle);
    if (hay.size() < nLen) return false;
    for (size_t i = 0; i + nLen <= hay.size(); ++i) {
        bool ok = true;
        for (size_t j = 0; j < nLen; ++j) {
            wchar_t a = hay[i + j];
            wchar_t b = needle[j];
            if (a >= L'A' && a <= L'Z') a = static_cast<wchar_t>(a + 32);
            if (b >= L'A' && b <= L'Z') b = static_cast<wchar_t>(b + 32);
            if (a != b) { ok = false; break; }
        }
        if (ok) return true;
    }
    return false;
}

static std::wstring ReadDevPropString(HDEVINFO devs, SP_DEVINFO_DATA* data, DWORD prop) {
    wchar_t buf[512]{};
    DWORD type = 0, size = 0;
    if (!SetupDiGetDeviceRegistryPropertyW(devs, data, prop, &type,
                                           reinterpret_cast<PBYTE>(buf), sizeof(buf) - sizeof(wchar_t), &size)) {
        return {};
    }
    return std::wstring(buf);
}

// 枚举蓝牙类设备，优先找出带 USB\VID_ / PCI\VEN_ 的蓝牙无线电适配器
void DetectAdapter() {
    HDEVINFO devs = SetupDiGetClassDevsW(&GUID_DEVCLASS_BLUETOOTH, nullptr, nullptr, DIGCF_PRESENT);
    if (devs == INVALID_HANDLE_VALUE) {
        Log("DetectAdapter: SetupDiGetClassDevs failed, err=%lu", GetLastError());
        return;
    }
    SP_DEVINFO_DATA data{};
    data.cbSize = sizeof(data);
    for (DWORD i = 0; SetupDiEnumDeviceInfo(devs, i, &data); ++i) {
        wchar_t buf[1024]{};
        DWORD type = 0, size = 0;
        if (!SetupDiGetDeviceRegistryPropertyW(devs, &data, SPDRP_HARDWAREID, &type,
                                               reinterpret_cast<PBYTE>(buf), sizeof(buf), &size)) {
            continue;
        }
        std::wstring hwid(buf);
        // Only inspect actual host Bluetooth radio controllers (USB\ or PCI\), not paired BTHENUM peripherals.
        if (!ContainsInsensitive(hwid, L"USB\\") && !ContainsInsensitive(hwid, L"PCI\\")) continue;
        unsigned vid = 0, pid = 0;
        bool pci = false;
        if (!ExtractIds(hwid, &vid, &pid, &pci)) continue;
        std::wstring desc = ReadDevPropString(devs, &data, SPDRP_FRIENDLYNAME);
        if (desc.empty()) desc = ReadDevPropString(devs, &data, SPDRP_DEVICEDESC);
        g_hardwareId = hwid;
        g_vendor = VendorFromVid(vid);
        // OEM-rebranded modules (e.g. AzureWave VID_13D3 used by both Realtek 8922AE and MediaTek RZ616)
        if (g_vendor == Vendor::Other && !desc.empty()) {
            if (ContainsInsensitive(desc, L"Realtek")) g_vendor = Vendor::Realtek;
            else if (ContainsInsensitive(desc, L"MediaTek") || ContainsInsensitive(desc, L"RZ6") ||
                     ContainsInsensitive(desc, L"RZ7") || ContainsInsensitive(desc, L"MT79")) {
                g_vendor = Vendor::MediaTek;
            } else if (ContainsInsensitive(desc, L"Intel")) g_vendor = Vendor::Intel;
            else if (ContainsInsensitive(desc, L"Qualcomm") || ContainsInsensitive(desc, L"FastConnect")) {
                g_vendor = Vendor::Qualcomm;
            }
        }
        Log("DetectAdapter: hwid=%ls desc=%ls vid=%04X pid=%04X pci=%d -> %s", hwid.c_str(),
            desc.c_str(), vid, pid, pci ? 1 : 0, VendorName(g_vendor));
        break;
    }
    SetupDiDestroyDeviceInfoList(devs);
    if (g_vendor == Vendor::Unknown) {
        Log("DetectAdapter: 未找到带 VID 的蓝牙设备，按 Unknown 处理");
    }
}

}  // namespace

const char* VendorName(Vendor v) {
    switch (v) {
        case Vendor::Realtek: return "Realtek";
        case Vendor::Intel: return "Intel";
        case Vendor::MediaTek: return "MediaTek";
        case Vendor::Qualcomm: return "Qualcomm";
        case Vendor::Other: return "Other";
        default: return "Unknown";
    }
}

void Init(const wchar_t* moduleName) {
    {
        std::lock_guard<std::mutex> lock(g_logMutex);
        OpenLogLocked();
    }
    Log("================ HwNicPatch loaded (%ls) ================", moduleName ? moduleName : L"?");
}

Vendor AdapterVendor() {
    static std::once_flag once;
    std::call_once(once, [] {
        // Note: Do NOT hold g_logMutex here — DetectAdapter() calls Log() which acquires g_logMutex.
        // std::call_once already guarantees thread-safe one-time initialization.
        DetectAdapter();
    });
    return g_vendor;
}

const std::wstring& AdapterHardwareId() {
    AdapterVendor();
    return g_hardwareId;
}

void Log(const char* fmt, ...) {
    std::lock_guard<std::mutex> lock(g_logMutex);
    OpenLogLocked();
    if (!g_logFile) return;

    SYSTEMTIME st;
    GetLocalTime(&st);
    std::fprintf(g_logFile, "[%04d-%02d-%02d %02d:%02d:%02d.%03d] ", st.wYear, st.wMonth, st.wDay,
                 st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);

    va_list ap;
    va_start(ap, fmt);
    std::vfprintf(g_logFile, fmt, ap);
    va_end(ap);
    std::fputc('\n', g_logFile);
    std::fflush(g_logFile);
}

void LogHex(const char* tag, const void* data, size_t len, size_t maxBytes) {
    if (!data || !len) {
        Log("%s: <empty>", tag);
        return;
    }
    const uint8_t* p = static_cast<const uint8_t*>(data);
    size_t n = len < maxBytes ? len : maxBytes;
    std::string out;
    out.reserve(n * 3 + 32);
    char tmp[8];
    for (size_t i = 0; i < n; ++i) {
        std::snprintf(tmp, sizeof(tmp), "%02X ", p[i]);
        out += tmp;
    }
    if (n < len) {
        std::snprintf(tmp, sizeof(tmp), "... (%zu/%zu)", n, len);
        out += tmp;
    }
    Log("%s: %s", tag, out.c_str());
}

}  // namespace hwnp
