// HwPcMod Unified Signature-Safe In-Memory Proxy (wtsapi32.dll, CFG-enabled)
//
// Capabilities (all strictly in-memory; ALL official Huawei DLLs stay 100% signed on disk):
//   1. Tablet GPU Bypass (PCManager.exe, HwMdcCenter.exe, HwExScreen.exe):
//      Patches MultiMediaCodec.dll!ConditionCheck::IsUsingDisCreteCard() -> false in memory
//      so VerifyMirrorPEFiles passes on disk (no -903) AND hybrid-GPU tablet popup is eliminated.
//   2. VPN / TUN / VM Virtual Adapter Isolation & Cross-Process WiFiCx P2P Normalization
//      (HwDistributedMainService.exe, HwMdcCenter.exe, HiConnectivityService.exe):
//      Hooks IPHLPAPI!GetAdaptersInfo / GetAdaptersAddresses in libnstackx_util, nstackx_util,
//      libnstackx_congestion, nstackx_congestion, SynergyService, nfonehop, HiConnectivityService
//      to strip Clash/Mihomo/sing-box/EasyTier/aTrust/Tailscale/ZeroTier/WireGuard/VMware/Hyper-V
//      virtual adapters and normalize WiFiCx SoftAP (192.168.137.1) to "Wi-Fi Direct" ("p2p").
//   3. DSoftBus Real Physical LAN IPv4 Unlock (HwDistributedMainService.exe):
//      Replaces Huawei's Windows stub (-1) in libsoftbus_server!GetNetworkIpByIfName with a
//      real VPN-filtered physical Wi-Fi/Ethernet LAN IPv4 resolver.
//   4. MonSysPerfPlugin Cursor Teleport Root Fix (PCManager.exe):
//      IAT-hooks MonSysPerfPlugin.dll!{InitializeTouchInjection, InjectTouchInput, SetCursorPos}
//      to short-circuit Cgroup::DefaultState::ChangeRefreshRate's fake touch injection,
//      SetCursorPos snap-back, and InjectMouseInput(+1,+1) sequence on non-Huawei PCs.
//   5. Pure-Native SoftBus LAN-First Experimental Switch (HwMirror.exe / HwMdcCenter.exe):
//      Optional IAT hook on libhosdmsdp.dll!OpenSession (OFF by default; enabled only when
//      C:\ProgramData\HwPcMod\net-guard\lan-first.flag exists).

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <cwchar>

#include "wts_exports.inc"
#include "net_guard.h"

extern "C" {
void* g_wtsProcs[kWtsExportCount] = {};
}

namespace {

struct HwUnicodeString {
    USHORT Length;
    USHORT MaximumLength;
    PWSTR  Buffer;
};

struct HwLdrDllLoadedData {
    ULONG Flags;
    const HwUnicodeString* FullDllName;
    const HwUnicodeString* BaseDllName;
    PVOID DllBase;
    ULONG SizeOfImage;
};

struct HwLdrDllUnloadedData {
    ULONG Flags;
    const HwUnicodeString* FullDllName;
    const HwUnicodeString* BaseDllName;
    PVOID DllBase;
    ULONG SizeOfImage;
};

union HwLdrDllNotificationData {
    HwLdrDllLoadedData Loaded;
    HwLdrDllUnloadedData Unloaded;
};

constexpr ULONG kLdrDllNotificationReasonLoaded = 1;

using LdrDllNotificationFn = VOID (CALLBACK*)(
    ULONG NotificationReason,
    const HwLdrDllNotificationData* NotificationData,
    PVOID Context);

using LdrRegisterDllNotificationFn = LONG (NTAPI*)(
    ULONG Flags,
    LdrDllNotificationFn NotificationFunction,
    PVOID Context,
    PVOID* Cookie);

using LdrUnregisterDllNotificationFn = LONG (NTAPI*)(PVOID Cookie);

INIT_ONCE g_wtsInitOnce = INIT_ONCE_STATIC_INIT;
HMODULE g_realWts = nullptr;
PVOID g_ldrCookie = nullptr;

enum ProcessFlags : uint32_t {
    kProcNone        = 0,
    kProcGpuBypass   = 1u << 0,
    kProcNetGuard    = 1u << 1,
    kProcSoftbusLan  = 1u << 2,
    kProcCursorFix   = 1u << 3,
    kProcShareCompat = 1u << 4,
};
uint32_t g_procFlags = kProcNone;
wchar_t g_procName[64] = {};

static BOOL WINAPI MissingWtsStub() {
    SetLastError(ERROR_PROC_NOT_FOUND);
    return FALSE;
}

static BOOL CALLBACK InitRealWtsOnce(PINIT_ONCE, PVOID, PVOID*) {
    wchar_t sysDir[MAX_PATH]{};
    const UINT n = GetSystemDirectoryW(sysDir, MAX_PATH);
    if (n > 0 && n < MAX_PATH - 16) {
        wchar_t path[MAX_PATH]{};
        _snwprintf_s(path, MAX_PATH, _TRUNCATE, L"%s\\wtsapi32.dll", sysDir);
        g_realWts = LoadLibraryExW(path, nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    }
    if (!g_realWts) {
        g_realWts = LoadLibraryExW(L"wtsapi32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    }
    if (g_realWts) {
        for (size_t i = 0; i < kWtsExportCount; ++i) {
            FARPROC p = GetProcAddress(g_realWts, kWtsExportNames[i]);
            g_wtsProcs[i] = p ? reinterpret_cast<void*>(p) : reinterpret_cast<void*>(&MissingWtsStub);
        }
    } else {
        for (size_t i = 0; i < kWtsExportCount; ++i) {
            g_wtsProcs[i] = reinterpret_cast<void*>(&MissingWtsStub);
        }
    }
    return TRUE;
}

static void LogLine(const char* msg) {
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod", nullptr);
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod\\tablet-gpu", nullptr);
    HANDLE h = CreateFileW(
        L"C:\\ProgramData\\HwPcMod\\tablet-gpu\\inmem-bypass.log",
        FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        nullptr,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        nullptr);
    if (h == INVALID_HANDLE_VALUE) return;
    SYSTEMTIME st{};
    GetLocalTime(&st);
    char buf[640]{};
    const int len = std::snprintf(
        buf, sizeof(buf),
        "[%04u-%02u-%02u %02u:%02u:%02u.%03u] pid=%lu proc=%ls %s\r\n",
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds,
        static_cast<unsigned long>(GetCurrentProcessId()),
        g_procName[0] ? g_procName : L"?",
        msg ? msg : "");
    if (len > 0) {
        DWORD written = 0;
        WriteFile(h, buf, static_cast<DWORD>(len), &written, nullptr);
    }
    CloseHandle(h);
}

static bool WideEqualsI(const wchar_t* a, size_t aLen, const wchar_t* b) {
    size_t i = 0;
    for (; i < aLen && b[i] != L'\0'; ++i) {
        wchar_t ca = a[i];
        wchar_t cb = b[i];
        if (ca >= L'A' && ca <= L'Z') ca = static_cast<wchar_t>(ca + 32);
        if (cb >= L'A' && cb <= L'Z') cb = static_cast<wchar_t>(cb + 32);
        if (ca != cb) return false;
    }
    return (i == aLen && b[i] == L'\0');
}

static uint32_t DetectProcessFlags() {
    wchar_t exePath[MAX_PATH]{};
    const DWORD n = GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return kProcNone;
    const wchar_t* base = exePath;
    for (DWORD i = 0; i < n; ++i) {
        if (exePath[i] == L'\\' || exePath[i] == L'/') base = exePath + i + 1;
    }
    _snwprintf_s(g_procName, 64, _TRUNCATE, L"%s", base);
    const size_t baseLen = std::wcslen(base);

    if (WideEqualsI(base, baseLen, L"PCManager.exe")) {
        return kProcGpuBypass | kProcNetGuard | kProcCursorFix;
    }
    if (WideEqualsI(base, baseLen, L"HwExScreen.exe")) {
        return kProcGpuBypass | kProcNetGuard;
    }
    if (WideEqualsI(base, baseLen, L"HwMirror.exe")) {
        return kProcNetGuard;
    }
    if (WideEqualsI(base, baseLen, L"HwshareUI.exe")) {
        return kProcNetGuard | kProcShareCompat;
    }
    if (WideEqualsI(base, baseLen, L"HwMdcCenter.exe")) {
        return kProcGpuBypass | kProcNetGuard;
    }
    if (WideEqualsI(base, baseLen, L"HwDistributedMainService.exe")) {
        return kProcNetGuard | kProcSoftbusLan;
    }
    if (WideEqualsI(base, baseLen, L"HiConnectivityService.exe")) {
        return kProcNetGuard;
    }
    if (WideEqualsI(base, baseLen, L"test_tablet_gpu_bypass.exe")) {
        return kProcGpuBypass | kProcNetGuard | kProcSoftbusLan | kProcCursorFix;
    }
    return kProcNone;
}

static bool ContainsNoCaseW(const wchar_t* hay, const wchar_t* needle) {
    if (!hay || !needle || !needle[0]) return false;
    const size_t nLen = std::wcslen(needle);
    for (const wchar_t* p = hay; *p; ++p) {
        size_t i = 0;
        for (; i < nLen && p[i]; ++i) {
            wchar_t a = p[i], b = needle[i];
            if (a >= L'A' && a <= L'Z') a = static_cast<wchar_t>(a + 32);
            if (b >= L'A' && b <= L'Z') b = static_cast<wchar_t>(b + 32);
            if (a != b) break;
        }
        if (i == nLen) return true;
    }
    return false;
}

static bool IsShareCompatChannelEffective() {
    HANDLE h = CreateFileW(L"C:\\ProgramData\\HwPcMod\\share-channel\\mode.cfg",
                           GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h != INVALID_HANDLE_VALUE) {
        char buf[128]{};
        DWORD rd = 0;
        const BOOL ok = ReadFile(h, buf, sizeof(buf) - 1, &rd, nullptr);
        CloseHandle(h);
        if (ok && rd > 0) {
            buf[rd] = '\0';
            for (DWORD i = 0; i < rd; ++i) {
                if (buf[i] >= 'A' && buf[i] <= 'Z') buf[i] = static_cast<char>(buf[i] + 32);
            }
            if (strstr(buf, "native") || strstr(buf, "default")) return false;
            if (strstr(buf, "compat") || strstr(buf, "starriver")) return true;
        }
    }
    // Zero-whitelist auto policy: active ONLY when runtime BLE HCI empirically failed
    // or physical Wi-Fi/BT radio is missing.
    if (GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\share-channel\\runtime-ble-fallback.flag") != INVALID_FILE_ATTRIBUTES) {
        return true;
    }
    if (GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\share-channel\\no-native-radio.flag") != INVALID_FILE_ATTRIBUTES) {
        return true;
    }
    return false;
}

static bool FindShareCompatWorker(wchar_t* outPath, size_t outCap) {
    static const wchar_t* const kCandidates[] = {
        L"C:\\Program Files\\Huawei\\PCManager\\HwPcMod\\HwStarRiverWorker.exe",
        L"C:\\ProgramData\\HwPcMod\\bin\\HwStarRiverWorker.exe"
    };
    for (const wchar_t* p : kCandidates) {
        if (GetFileAttributesW(p) != INVALID_FILE_ATTRIBUTES) {
            _snwprintf_s(outPath, outCap, _TRUNCATE, L"%s", p);
            return true;
        }
    }
    return false;
}

static DWORD WINAPI ShareCompatHandoffThread(LPVOID) {
    wchar_t workerPath[MAX_PATH]{};
    if (!FindShareCompatWorker(workerPath, MAX_PATH)) return 0;

    const wchar_t* rawCmd = GetCommandLineW();
    if (ContainsNoCaseW(rawCmd, L"/shareclose") || ContainsNoCaseW(rawCmd, L"/hwshareWlanCheck")) {
        return 0;
    }

    // Build command line: "<workerPath>" --send-ui ["file1" ...]
    wchar_t cmdLine[8192]{};
    _snwprintf_s(cmdLine, 8192, _TRUNCATE, L"\"%s\" --send-ui", workerPath);

    if (HMODULE hShell = LoadLibraryW(L"shell32.dll")) {
        using CmdToArgvFn = LPWSTR* (WINAPI*)(LPCWSTR, int*);
        auto fnArgv = reinterpret_cast<CmdToArgvFn>(GetProcAddress(hShell, "CommandLineToArgvW"));
        if (fnArgv && rawCmd) {
            int argc = 0;
            LPWSTR* argv = fnArgv(rawCmd, &argc);
            if (argv) {
                for (int i = 1; i < argc; ++i) {
                    const wchar_t* a = argv[i];
                    if (!a || !a[0] || a[0] == L'/' || a[0] == L'-') continue;
                    if (GetFileAttributesW(a) != INVALID_FILE_ATTRIBUTES) {
                        const size_t cur = std::wcslen(cmdLine);
                        const size_t need = std::wcslen(a) + 4;
                        if (cur + need < 8190) {
                            _snwprintf_s(cmdLine + cur, 8192 - cur, _TRUNCATE, L" \"%s\"", a);
                        }
                    }
                }
                LocalFree(argv);
            }
        }
        FreeLibrary(hShell);
    }

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(workerPath, cmdLine, nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        LogLine("share-compat: redirected HwShareUI.exe -> HwStarRiverWorker.exe --send-ui");
        ExitProcess(0);
    }
    return 0;
}

static bool IsGpuBypassDisabledByFlag() {
    return GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\tablet-gpu\\disabled.flag") != INVALID_FILE_ATTRIBUTES;
}

static bool IsCursorFixDisabledByFlag() {
    return GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\tablet-gpu\\no-cursor-fix.flag") != INVALID_FILE_ATTRIBUTES;
}

using InitializeTouchInjectionFn = BOOL (WINAPI*)(UINT32 maxCount, DWORD dwMode);
using InjectTouchInputFn = BOOL (WINAPI*)(UINT32 count, const void* contacts);
using SetCursorPosFn = BOOL (WINAPI*)(int X, int Y);

InitializeTouchInjectionFn g_origMonSysInitTouch = nullptr;
InjectTouchInputFn g_origMonSysInjectTouch = nullptr;
SetCursorPosFn g_origMonSysSetCursorPos = nullptr;

static BOOL WINAPI HookedMonSysInitializeTouchInjection(UINT32 maxCount, DWORD dwMode) {
    if (IsCursorFixDisabledByFlag() && g_origMonSysInitTouch) {
        return g_origMonSysInitTouch(maxCount, dwMode);
    }
    static bool s_logged = false;
    if (!s_logged) {
        s_logged = true;
        LogLine("cursor-fix: blocked MonSysPerfPlugin!InitializeTouchInjection (short-circuited Cgroup ChangeRefreshRate)");
    }
    SetLastError(ERROR_NOT_SUPPORTED);
    return FALSE;
}

static BOOL WINAPI HookedMonSysInjectTouchInput(UINT32 count, const void* contacts) {
    if (IsCursorFixDisabledByFlag() && g_origMonSysInjectTouch) {
        return g_origMonSysInjectTouch(count, contacts);
    }
    static bool s_logged = false;
    if (!s_logged) {
        s_logged = true;
        LogLine("cursor-fix: blocked MonSysPerfPlugin!InjectTouchInput");
    }
    SetLastError(ERROR_NOT_SUPPORTED);
    return FALSE;
}

static BOOL WINAPI HookedMonSysSetCursorPos(int X, int Y) {
    if (IsCursorFixDisabledByFlag() && g_origMonSysSetCursorPos) {
        return g_origMonSysSetCursorPos(X, Y);
    }
    static bool s_logged = false;
    if (!s_logged) {
        s_logged = true;
        LogLine("cursor-fix: blocked MonSysPerfPlugin!SetCursorPos cursor snap-back");
    }
    return TRUE;
}

static void PatchMonSysPerfPluginModule(HMODULE hMod, const char* trigger) {
    if (!hMod || IsCursorFixDisabledByFlag()) return;
    const bool h1 = hw_netguard::PatchModuleIat(
        hMod, "USER32.dll", "InitializeTouchInjection",
        reinterpret_cast<void*>(&HookedMonSysInitializeTouchInjection),
        reinterpret_cast<void**>(&g_origMonSysInitTouch));
    const bool h2 = hw_netguard::PatchModuleIat(
        hMod, "USER32.dll", "InjectTouchInput",
        reinterpret_cast<void*>(&HookedMonSysInjectTouchInput),
        reinterpret_cast<void**>(&g_origMonSysInjectTouch));
    const bool h3 = hw_netguard::PatchModuleIat(
        hMod, "USER32.dll", "SetCursorPos",
        reinterpret_cast<void*>(&HookedMonSysSetCursorPos),
        reinterpret_cast<void**>(&g_origMonSysSetCursorPos));
    if (h1 || h2 || h3) {
        char msg[224]{};
        std::snprintf(msg, sizeof(msg),
            "cursor-fix(%s): hooked MonSysPerfPlugin.dll IAT (InitTouch=%d InjectTouch=%d SetCursorPos=%d, disk intact)",
            trigger, h1 ? 1 : 0, h2 ? 1 : 0, h3 ? 1 : 0);
        LogLine(msg);
    }
}

static void PatchMultiMediaCodecModule(HMODULE hMod, const char* trigger) {
    if (!hMod || IsGpuBypassDisabledByFlag()) return;

    FARPROC proc = GetProcAddress(hMod, "?IsUsingDisCreteCard@ConditionCheck@@QEAA_NXZ");
    if (!proc) return;

    uint8_t* fn = reinterpret_cast<uint8_t*>(proc);
    MEMORY_BASIC_INFORMATION mbi{};
    if (VirtualQuery(fn, &mbi, sizeof(mbi)) != sizeof(mbi)) return;
    const DWORD p = mbi.Protect & 0xFF;
    const bool isExec = (p == PAGE_EXECUTE || p == PAGE_EXECUTE_READ ||
                         p == PAGE_EXECUTE_READWRITE || p == PAGE_EXECUTE_WRITECOPY);
    if (!isExec) return;

    if (fn[0] == 0x32 && fn[1] == 0xC0 && fn[2] == 0xC3) return;
    if (!(fn[0] == 0x48 && fn[1] == 0x8B && fn[2] == 0xC4)) {
        char msg[160]{};
        std::snprintf(msg, sizeof(msg), "skip(%s): unexpected prologue %02X %02X %02X", trigger, fn[0], fn[1], fn[2]);
        LogLine(msg);
        return;
    }

    DWORD oldProt = 0;
    if (!VirtualProtect(fn, 3, PAGE_EXECUTE_READWRITE, &oldProt)) return;
    fn[0] = 0x32;
    fn[1] = 0xC0;
    fn[2] = 0xC3;
    DWORD dummy = 0;
    VirtualProtect(fn, 3, oldProt, &dummy);
    FlushInstructionCache(GetCurrentProcess(), fn, 3);

    char msg[160]{};
    std::snprintf(msg, sizeof(msg),
        "patched(%s): MultiMediaCodec!ConditionCheck::IsUsingDisCreteCard -> false (in-memory, disk intact)",
        trigger);
    LogLine(msg);
}

static VOID CALLBACK OnDllNotification(
    ULONG reason,
    const HwLdrDllNotificationData* data,
    PVOID) {
    if (reason != kLdrDllNotificationReasonLoaded || !data) return;
    const HwUnicodeString* base = data->Loaded.BaseDllName;
    if (!base || !base->Buffer || base->Length == 0) return;

    wchar_t nameBuf[128]{};
    const size_t chars = base->Length / sizeof(wchar_t);
    const size_t copyLen = chars < 127 ? chars : 127;
    std::wmemcpy(nameBuf, base->Buffer, copyLen);
    nameBuf[copyLen] = L'\0';

    HMODULE hMod = static_cast<HMODULE>(data->Loaded.DllBase);

    if ((g_procFlags & kProcGpuBypass) && WideEqualsI(nameBuf, copyLen, L"MultiMediaCodec.dll")) {
        PatchMultiMediaCodecModule(hMod, "ldr-notify");
    }
    if ((g_procFlags & kProcCursorFix) && WideEqualsI(nameBuf, copyLen, L"MonSysPerfPlugin.dll")) {
        PatchMonSysPerfPluginModule(hMod, "ldr-notify");
    }
    if (g_procFlags & kProcNetGuard) {
        hw_netguard::HookNetworkModule(hMod, nameBuf, (g_procFlags & kProcSoftbusLan) != 0);
    }
}

static void InstallProcessHooks() {
    hw_netguard::g_logFn = &LogLine;

    // 1) Scan already-mapped target modules immediately
    if (g_procFlags & kProcGpuBypass) {
        if (HMODULE existing = GetModuleHandleW(L"MultiMediaCodec.dll")) {
            PatchMultiMediaCodecModule(existing, "attach");
        }
    }
    if (g_procFlags & kProcCursorFix) {
        if (HMODULE existing = GetModuleHandleW(L"MonSysPerfPlugin.dll")) {
            PatchMonSysPerfPluginModule(existing, "attach");
        }
    }
    if (g_procFlags & kProcNetGuard) {
        const bool lanIp = (g_procFlags & kProcSoftbusLan) != 0;
        const size_t pLen = std::wcslen(g_procName);
        if (WideEqualsI(g_procName, pLen, L"HiConnectivityService.exe") ||
            WideEqualsI(g_procName, pLen, L"HwMirror.exe") ||
            WideEqualsI(g_procName, pLen, L"HwExScreen.exe") ||
            WideEqualsI(g_procName, pLen, L"HwshareUI.exe") ||
            WideEqualsI(g_procName, pLen, L"PCManager.exe")) {
            hw_netguard::HookNetworkModule(GetModuleHandleW(nullptr), g_procName, false);
        }
        static const wchar_t* const kNetModules[] = {
            L"libnstackx_util.dll",
            L"nstackx_util.dll",
            L"libnstackx_congestion.dll",
            L"nstackx_congestion.dll",
            L"SynergyService.dll",
            L"nfonehop.dll",
            L"libsoftbus_server.dll",
            L"SoftBus.dll",
            L"libsoftbus_client.dll",
            L"libsoftbus_adapter.dll",
            L"libCastEngine.dll",
            L"libhosdmsdp.dll",
            L"libdmsdp.dll",
            L"HiConnectivitySDK.dll",
            L"SynergyUtil.dll",
        };
        for (const wchar_t* m : kNetModules) {
            if (HMODULE hm = GetModuleHandleW(m)) {
                hw_netguard::HookNetworkModule(hm, m, lanIp);
            }
        }
    }

    // 2) Register ntdll DLL load notification for modules loaded after DllMain
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) return;
    auto regFn = reinterpret_cast<LdrRegisterDllNotificationFn>(
        GetProcAddress(ntdll, "LdrRegisterDllNotification"));
    if (regFn) {
        regFn(0, &OnDllNotification, nullptr, &g_ldrCookie);
    }
}

static void UninstallProcessHooks() {
    if (!g_ldrCookie) return;
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) return;
    auto unregFn = reinterpret_cast<LdrUnregisterDllNotificationFn>(
        GetProcAddress(ntdll, "LdrUnregisterDllNotification"));
    if (unregFn) {
        unregFn(g_ldrCookie);
    }
    g_ldrCookie = nullptr;
}

}  // namespace

extern "C" void* ResolveWtsProc(unsigned int index) {
    InitOnceExecuteOnce(&g_wtsInitOnce, &InitRealWtsOnce, nullptr, nullptr);
    if (index < kWtsExportCount && g_wtsProcs[index]) {
        return g_wtsProcs[index];
    }
    return reinterpret_cast<void*>(&MissingWtsStub);
}

BOOL APIENTRY DllMain(HMODULE hModule, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hModule);
        g_procFlags = DetectProcessFlags();
        if (g_procFlags != kProcNone) {
            InstallProcessHooks();
            if ((g_procFlags & kProcShareCompat) && IsShareCompatChannelEffective()) {
                wchar_t workerPath[MAX_PATH]{};
                if (FindShareCompatWorker(workerPath, MAX_PATH)) {
                    HANDLE hTh = CreateThread(nullptr, 0, &ShareCompatHandoffThread, nullptr, 0, nullptr);
                    if (hTh) CloseHandle(hTh);
                }
            }
        }
    } else if (reason == DLL_PROCESS_DETACH) {
        if (!reserved && g_procFlags != kProcNone) {
            UninstallProcessHooks();
        }
    }
    return TRUE;
}
