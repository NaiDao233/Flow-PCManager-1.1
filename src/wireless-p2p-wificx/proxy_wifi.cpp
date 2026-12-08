#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <iphlpapi.h>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include "normalize.h"
#include "exports_forward.h"
#include "intel_ble_fallback.h"

namespace {

using GetAdaptersInfoFn = ULONG (WINAPI*)(PIP_ADAPTER_INFO, PULONG);

GetAdaptersInfoFn g_origGetAdaptersInfo = nullptr;
char g_mode[16] = "auto";
bool g_verbose = false;
bool g_hookInstalled = false;
CRITICAL_SECTION g_logCs;
bool g_logCsInit = false;
char g_lastLoggedKey[256] = {};

void EnsureLogDir() {
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod", nullptr);
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod\\p2p", nullptr);
}

void RotateLogIfNeeded() {
    constexpr const wchar_t* kLogPath = L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log";
    WIN32_FILE_ATTRIBUTE_DATA data{};
    if (!GetFileAttributesExW(kLogPath, GetFileExInfoStandard, &data)) return;
    const ULONGLONG size = (static_cast<ULONGLONG>(data.nFileSizeHigh) << 32) | data.nFileSizeLow;
    if (size < 2ull * 1024 * 1024) return;
    DeleteFileW(L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log.2");
    MoveFileExW(L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log.1",
                L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log.2", MOVEFILE_REPLACE_EXISTING);
    MoveFileExW(kLogPath,
                L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log.1", MOVEFILE_REPLACE_EXISTING);
}

void WriteLogLine(const char* msg) {
    if (!g_logCsInit || !msg) return;
    EnterCriticalSection(&g_logCs);
    EnsureLogDir();
    RotateLogIfNeeded();
    HANDLE h = CreateFileW(
        L"C:\\ProgramData\\HwPcMod\\p2p\\proxy.log",
        FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        nullptr,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        nullptr);
    if (h != INVALID_HANDLE_VALUE) {
        SYSTEMTIME st{};
        GetLocalTime(&st);
        char buf[640];
        int n = _snprintf_s(
            buf, sizeof(buf), _TRUNCATE,
            "[%04u-%02u-%02u %02u:%02u:%02u.%03u] [wificx-p2p] %s\r\n",
            st.wYear, st.wMonth, st.wDay,
            st.wHour, st.wMinute, st.wSecond, st.wMilliseconds,
            msg);
        if (n > 0) {
            DWORD written = 0;
            WriteFile(h, buf, static_cast<DWORD>(n), &written, nullptr);
        }
        CloseHandle(h);
    }
    LeaveCriticalSection(&g_logCs);
}

bool IsTargetProcess() {
    wchar_t path[MAX_PATH] = {};
    DWORD len = GetModuleFileNameW(nullptr, path, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) return false;
    const wchar_t* base = wcsrchr(path, L'\\');
    base = base ? (base + 1) : path;
    return _wcsicmp(base, L"HiConnectivityService.exe") == 0;
}

void LoadP2pModeConfig() {
    wchar_t cfgPath[MAX_PATH] = L"C:\\ProgramData\\HwPcMod\\ble-mode.json";
    wchar_t envPath[MAX_PATH] = {};
    DWORD envLen = GetEnvironmentVariableW(L"HWPCMOD_P2P_CONFIG", envPath, MAX_PATH);
    if (envLen > 0 && envLen < MAX_PATH) {
        wcsncpy_s(cfgPath, envPath, _TRUNCATE);
    }

    HANDLE h = CreateFileW(cfgPath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return;

    char buf[1024] = {};
    DWORD rd = 0;
    if (ReadFile(h, buf, sizeof(buf) - 1, &rd, nullptr) && rd > 0) {
        buf[rd] = '\0';
        if (strstr(buf, "\"p2p\":\"native\"") || strstr(buf, "\"p2p\": \"native\"")) {
            strcpy_s(g_mode, "native");
        } else if (strstr(buf, "\"p2p\":\"compat\"") || strstr(buf, "\"p2p\": \"compat\"")) {
            strcpy_s(g_mode, "compat");
        } else if (strstr(buf, "\"p2p\":\"lab\"") || strstr(buf, "\"p2p\": \"lab\"")) {
            strcpy_s(g_mode, "lab");
            g_verbose = true;
        } else if (strstr(buf, "\"p2p\":\"auto\"") || strstr(buf, "\"p2p\": \"auto\"")) {
            strcpy_s(g_mode, "auto");
        }
    }
    CloseHandle(h);
}

void ReadLocalSoftapIp(char* outIp, size_t outSize) {
    strcpy_s(outIp, outSize, "192.168.137.1");
    static const char* kKeys[2] = {
        "SYSTEM\\CurrentControlSet\\Services\\WlanSvc\\Parameters\\EapolKeyIpAddress",
        "SYSTEM\\ControlSet001\\Services\\WlanSvc\\Parameters\\EapolKeyIpAddress"
    };
    for (const char* subKey : kKeys) {
        HKEY hKey = nullptr;
        if (RegOpenKeyExA(HKEY_LOCAL_MACHINE, subKey, 0, KEY_READ, &hKey) == ERROR_SUCCESS) {
            char val[64] = {};
            DWORD type = 0;
            DWORD cb = sizeof(val) - 1;
            const bool ok = (RegQueryValueExA(hKey, "LocalAddress", nullptr, &type,
                                              reinterpret_cast<LPBYTE>(val), &cb) == ERROR_SUCCESS &&
                             (type == REG_SZ || type == REG_EXPAND_SZ) &&
                             val[0] != '\0' && strcmp(val, "0.0.0.0") != 0);
            RegCloseKey(hKey);
            if (ok) {
                strcpy_s(outIp, outSize, val);
                return;
            }
        }
    }
}

bool ReadSoftApIdMac(BYTE outMac[6]) {
    HKEY hKey = nullptr;
    if (RegOpenKeyExA(HKEY_LOCAL_MACHINE, "SOFTWARE\\Huawei\\PCManager", 0, KEY_READ, &hKey) != ERROR_SUCCESS) {
        return false;
    }
    DWORD type = 0;
    DWORD cb = 6;
    bool ok = (RegQueryValueExA(hKey, "softApID", nullptr, &type, outMac, &cb) == ERROR_SUCCESS &&
               type == REG_BINARY && cb == 6);
    RegCloseKey(hKey);
    return ok;
}

bool SafeNormalizeAdapters(
    PIP_ADAPTER_INFO pAdapterInfo,
    const char* localIp,
    const BYTE* softApMac,
    bool hasSoftApMac,
    hwpcmod_p2p::NormalizeResult* outResult)
{
    __try {
        *outResult = hwpcmod_p2p::NormalizeAdaptersList(
            pAdapterInfo, localIp, softApMac, hasSoftApMac);
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

ULONG WINAPI HookedGetAdaptersInfo(PIP_ADAPTER_INFO pAdapterInfo, PULONG pOutBufLen) {
    if (!g_origGetAdaptersInfo) return ERROR_GEN_FAILURE;
    ULONG rc = g_origGetAdaptersInfo(pAdapterInfo, pOutBufLen);
    if (rc != ERROR_SUCCESS || !pAdapterInfo || !pOutBufLen || *pOutBufLen < sizeof(IP_ADAPTER_INFO)) {
        return rc;
    }

    char localIp[64] = {};
    ReadLocalSoftapIp(localIp, sizeof(localIp));
    BYTE softApMac[6] = {};
    bool hasSoftApMac = ReadSoftApIdMac(softApMac);

    hwpcmod_p2p::NormalizeResult nr;
    if (!SafeNormalizeAdapters(pAdapterInfo, localIp, softApMac, hasSoftApMac, &nr)) {
        WriteLogLine("normalize exception suppressed");
        return rc;
    }

    if (nr.action == hwpcmod_p2p::NormalizeAction::kNormalizedByIp ||
        nr.action == hwpcmod_p2p::NormalizeAction::kNormalizedByLaa) {
        char macStr[32] = {};
        if (nr.macLen >= 6) {
            _snprintf_s(macStr, sizeof(macStr), _TRUNCATE, "%02X-%02X-%02X-%02X-%02X-%02X",
                        nr.mac[0], nr.mac[1], nr.mac[2], nr.mac[3], nr.mac[4], nr.mac[5]);
        }
        const char* tag = (nr.action == hwpcmod_p2p::NormalizeAction::kNormalizedByIp) ? "ip" : "laa";
        char key[256] = {};
        _snprintf_s(key, sizeof(key), _TRUNCATE, "%s|%s|%s|%s|%lu",
                    tag, nr.origDesc, macStr, nr.matchedIp, nr.ifIndex);

        bool shouldLog = g_verbose;
        if (!shouldLog && g_logCsInit) {
            EnterCriticalSection(&g_logCs);
            if (strcmp(g_lastLoggedKey, key) != 0) {
                strcpy_s(g_lastLoggedKey, key);
                shouldLog = true;
            }
            LeaveCriticalSection(&g_logCs);
        }
        if (shouldLog) {
            char line[512] = {};
            _snprintf_s(line, sizeof(line), _TRUNCATE,
                        "normalize[%s]: orig=\"%s\" mac=%s ip=%s idx=%lu mode=%s -> %s",
                        tag, nr.origDesc, macStr, nr.matchedIp, nr.ifIndex, g_mode,
                        hwpcmod_p2p::kMsWfdNormalized);
            WriteLogLine(line);
        }
    }
    return rc;
}

bool PatchMainModuleGetAdaptersInfo() {
    HMODULE hMain = GetModuleHandleW(nullptr);
    if (!hMain) return false;

    auto base = reinterpret_cast<BYTE*>(hMain);
    auto dos = reinterpret_cast<PIMAGE_DOS_HEADER>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;

    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;

    auto& impDir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (impDir.VirtualAddress == 0 || impDir.Size == 0) return false;

    auto desc = reinterpret_cast<PIMAGE_IMPORT_DESCRIPTOR>(base + impDir.VirtualAddress);
    for (; desc->Name != 0; ++desc) {
        const char* dllName = reinterpret_cast<const char*>(base + desc->Name);
        if (_stricmp(dllName, "IPHLPAPI.DLL") != 0) continue;

        auto origThunk = reinterpret_cast<PIMAGE_THUNK_DATA>(
            base + (desc->OriginalFirstThunk ? desc->OriginalFirstThunk : desc->FirstThunk));
        auto iatThunk = reinterpret_cast<PIMAGE_THUNK_DATA>(base + desc->FirstThunk);

        for (; origThunk->u1.AddressOfData != 0; ++origThunk, ++iatThunk) {
            if (IMAGE_SNAP_BY_ORDINAL(origThunk->u1.Ordinal)) continue;
            auto ibn = reinterpret_cast<PIMAGE_IMPORT_BY_NAME>(base + origThunk->u1.AddressOfData);
            if (strcmp(reinterpret_cast<const char*>(ibn->Name), "GetAdaptersInfo") != 0) continue;

            DWORD oldProt = 0;
            if (!VirtualProtect(&iatThunk->u1.Function, sizeof(ULONG_PTR), PAGE_READWRITE, &oldProt)) {
                return false;
            }
            g_origGetAdaptersInfo = reinterpret_cast<GetAdaptersInfoFn>(iatThunk->u1.Function);
            iatThunk->u1.Function = reinterpret_cast<ULONG_PTR>(&HookedGetAdaptersInfo);
            VirtualProtect(&iatThunk->u1.Function, sizeof(ULONG_PTR), oldProt, &oldProt);
            return true;
        }
    }
    return false;
}

bool PatchUnknownWifiVendorFallback() {
    HMODULE hMain = GetModuleHandleW(nullptr);
    if (!hMain) return false;

    auto base = reinterpret_cast<BYTE*>(hMain);
    auto dos = reinterpret_cast<PIMAGE_DOS_HEADER>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;

    constexpr DWORD kSigRva  = 0x9CBC2;
    constexpr DWORD kSiteRva = 0x9CBC8;
    constexpr DWORD kCaveRva = 0x1449B0;
    if (nt->OptionalHeader.SizeOfImage < kCaveRva + 16) return false;

    // Exact fingerprint for HiConnectivityService.exe 1.0.0.31 GetWifiVendorType (0x14009ca10)
    // Only reached when hardwareId is non-empty and not in {VEN_8086, VEN_10EC, VEN_19E5, VEN_17CB}.
    static const BYTE kExpected[29] = {
        0x0F, 0x85, 0x78, 0xFF, 0xFF, 0xFF,
        0xE9, 0x21, 0xFF, 0xFF, 0xFF,
        0x8B, 0x5B, 0x40,
        0x48, 0x8B, 0xCF,
        0xE8, 0xB8, 0x09, 0xF7, 0xFF,
        0x8B, 0xC3,
        0xE9, 0x1C, 0xFF, 0xFF, 0xFF
    };
    if (memcmp(base + kSigRva, kExpected, sizeof(kExpected)) != 0) {
        return false;
    }

    BYTE* cave = base + kCaveRva;
    for (int i = 0; i < 16; ++i) {
        if (cave[i] != 0x00) return false;
    }

    // Cave at 0x1449B0: mov ebx, 1; jmp 0x9CBD0  (rel32 = 0x9CBD0 - 0x1449BA = 0xFFF58216)
    static const BYTE kCaveCode[10] = {
        0xBB, 0x01, 0x00, 0x00, 0x00,
        0xE9, 0x16, 0x82, 0xF5, 0xFF
    };
    // Site at 0x9CBC8: jmp 0x1449B0  (rel32 = 0x1449B0 - 0x9CBCD = 0x000A7DE3)
    static const BYTE kSiteJump[5] = {
        0xE9, 0xE3, 0x7D, 0x0A, 0x00
    };

    DWORD oldCaveProt = 0;
    if (!VirtualProtect(cave, sizeof(kCaveCode), PAGE_EXECUTE_READWRITE, &oldCaveProt)) {
        return false;
    }
    memcpy(cave, kCaveCode, sizeof(kCaveCode));
    FlushInstructionCache(GetCurrentProcess(), cave, sizeof(kCaveCode));
    VirtualProtect(cave, sizeof(kCaveCode), oldCaveProt, &oldCaveProt);

    BYTE* site = base + kSiteRva;
    DWORD oldSiteProt = 0;
    if (!VirtualProtect(site, sizeof(kSiteJump), PAGE_EXECUTE_READWRITE, &oldSiteProt)) {
        return false;
    }
    memcpy(site, kSiteJump, sizeof(kSiteJump));
    FlushInstructionCache(GetCurrentProcess(), site, sizeof(kSiteJump));
    VirtualProtect(site, sizeof(kSiteJump), oldSiteProt, &oldSiteProt);
    return true;
}

} // namespace

BOOL WINAPI DllMain(HINSTANCE hinstDLL, DWORD fdwReason, LPVOID lpReserved) {
    (void)lpReserved;
    if (fdwReason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinstDLL);
        InitializeCriticalSection(&g_logCs);
        g_logCsInit = true;

        if (!IsTargetProcess()) {
            return TRUE;
        }

        LoadP2pModeConfig();
        if (strcmp(g_mode, "native") == 0) {
            WriteLogLine("proxy loaded in HiConnectivityService.exe but p2p mode=native; no hook");
            return TRUE;
        }

        if (PatchMainModuleGetAdaptersInfo()) {
            g_hookInstalled = true;
            char msg[192] = {};
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "universal WiFiCx GetAdaptersInfo IAT hook installed: mode=%s orig=%p",
                        g_mode, reinterpret_cast<void*>(g_origGetAdaptersInfo));
            WriteLogLine(msg);
        } else {
            WriteLogLine("GetAdaptersInfo IAT patch failed");
        }

        if (PatchUnknownWifiVendorFallback()) {
            WriteLogLine("non-whitelist PCI Wi-Fi vendor fallback (MTK/RZ616/etc. -> wifiType=1) installed");
        } else {
            WriteLogLine("non-whitelist PCI Wi-Fi vendor fallback skipped (signature mismatch)");
        }

        if (hwpcmod_intel_ble::InstallIntelExtendedAdvVersionFix(GetModuleHandleW(nullptr), &WriteLogLine)) {
            WriteLogLine("Intel PCIe BT extended multi-adv version fix (0x1400801B0) installed");
        } else {
            WriteLogLine("Intel PCIe BT extended multi-adv version fix skipped (signature mismatch)");
        }

        if (hwpcmod_intel_ble::InstallIntelBleVtableHook(GetModuleHandleW(nullptr), &WriteLogLine)) {
            WriteLogLine("Intel BLE adv vtable auto-fallback hook installed (native-first, WinRT on error)");
        } else {
            WriteLogLine("Intel BLE adv vtable hook skipped (signature mismatch)");
        }

        if (hwpcmod_intel_ble::InstallQualcommBleVtableHook(GetModuleHandleW(nullptr), &WriteLogLine)) {
            WriteLogLine("Qualcomm BLE adv vtable auto-fallback hook installed (native -> 0xFD54 -> WinRT)");
        } else {
            WriteLogLine("Qualcomm BLE adv vtable hook skipped (signature mismatch)");
        }
    } else if (fdwReason == DLL_PROCESS_DETACH) {
        if (lpReserved == nullptr) {
            hwpcmod_bth_hci::BthMultiAdvFd54::Instance().StopAll();
            hwpcmod_intel_ble::WinRtBleFallback::Instance().StopAll();
        }
        if (g_logCsInit) {
            DeleteCriticalSection(&g_logCs);
            g_logCsInit = false;
        }
    }
    return TRUE;
}
