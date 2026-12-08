// LabHook: GATT activation tracing only. No behavior change.
// Hooks RoGetActivationFactory IAT in the host process and logs class/IID/HRESULT.
#include <windows.h>
#include <roapi.h>
#include <combaseapi.h>
#include <cstdarg>
#include <cstdio>
#include <cwchar>
#include <cstring>
#include <mutex>
#include <string>

namespace hwnp {
namespace {

using RoGetActivationFactoryFn = HRESULT(WINAPI*)(HSTRING, REFIID, void**);
using WindowsGetStringRawBufferFn = PCWSTR(WINAPI*)(HSTRING, UINT32*);
using StringFromGUID2Fn = int(WINAPI*)(REFGUID, LPOLESTR, int);
using RtlCaptureStackBackTraceFn = USHORT(WINAPI*)(ULONG, ULONG, PVOID*, PULONG);

std::mutex g_traceMutex;
FILE* g_traceFile = nullptr;
RoGetActivationFactoryFn g_originalRoGetActivationFactory = nullptr;
WindowsGetStringRawBufferFn g_getStringRawBuffer = nullptr;
StringFromGUID2Fn g_stringFromGUID2 = nullptr;
RtlCaptureStackBackTraceFn g_captureStack = nullptr;

void OpenTrace() {
    std::lock_guard<std::mutex> lock(g_traceMutex);
    if (g_traceFile) return;
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod", nullptr);
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod\\lab", nullptr);
    CreateDirectoryW(L"C:\\ProgramData\\HwPcMod\\lab\\proto", nullptr);
    g_traceFile = _wfopen(L"C:\\ProgramData\\HwPcMod\\lab\\proto\\gatt-activation.jsonl", L"a");
}

void TraceLine(const char* fmt, ...) {
    OpenTrace();
    std::lock_guard<std::mutex> lock(g_traceMutex);
    if (!g_traceFile) return;
    va_list ap;
    va_start(ap, fmt);
    std::vfprintf(g_traceFile, fmt, ap);
    va_end(ap);
    std::fputc('\n', g_traceFile);
    std::fflush(g_traceFile);
}

std::string GuidText(REFIID iid) {
    if (!g_stringFromGUID2) return "?";
    wchar_t buf[64] = {};
    if (g_stringFromGUID2(iid, buf, 64) <= 0) return "?";
    char out[128] = {};
    WideCharToMultiByte(CP_UTF8, 0, buf, -1, out, sizeof(out), nullptr, nullptr);
    return out;
}

std::string PcText(void* pc) {
    if (!pc) return "?";
    HMODULE mod = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            reinterpret_cast<LPCWSTR>(pc), &mod) || !mod) {
        return "?";
    }
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(mod, path, MAX_PATH);
    const wchar_t* name = wcsrchr(path, L'\\');
    name = name ? name + 1 : path;
    char nameUtf8[128] = {};
    WideCharToMultiByte(CP_UTF8, 0, name, -1, nameUtf8, sizeof(nameUtf8), nullptr, nullptr);
    char buf[192] = {};
    std::snprintf(buf, sizeof(buf), "%s+0x%llX", nameUtf8,
                  static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(pc) -
                                                  reinterpret_cast<uintptr_t>(mod)));
    return buf;
}

HRESULT WINAPI HookRoGetActivationFactory(HSTRING classId, REFIID iid, void** factory) {
    if (!g_originalRoGetActivationFactory) return E_FAIL;
    if (!g_getStringRawBuffer || !classId) {
        return g_originalRoGetActivationFactory(classId, iid, factory);
    }
    const wchar_t* raw = g_getStringRawBuffer(classId, nullptr);
    char cls[256] = {};
    if (raw) WideCharToMultiByte(CP_UTF8, 0, raw, -1, cls, sizeof(cls), nullptr, nullptr);

    void* frames[8] = {};
    ULONG hash = 0;
    USHORT count = 0;
    if (g_captureStack) count = g_captureStack(0, 8, frames, &hash);

    const HRESULT hr = g_originalRoGetActivationFactory(classId, iid, factory);

    char stack[512] = {};
    size_t used = 0;
    for (USHORT i = 0; i < count && used + 80 < sizeof(stack); ++i) {
        const std::string pc = PcText(frames[i]);
        const int n = std::snprintf(stack + used, sizeof(stack) - used, "%s%s", i ? " | " : "", pc.c_str());
        if (n <= 0) break;
        used += static_cast<size_t>(n);
    }
    TraceLine("{\"ts\":%llu,\"pid\":%lu,\"class\":\"%s\",\"iid\":\"%s\",\"hr\":%ld,\"factory\":\"%p\",\"stack\":\"%s\"}",
              static_cast<unsigned long long>(GetTickCount64()), GetCurrentProcessId(),
              cls, GuidText(iid).c_str(), static_cast<long>(hr), factory ? *factory : nullptr, stack);
    return hr;
}

bool PatchIat(HMODULE module, const char* targetDll, const char* targetName, void* replacement,
              void** original) {
    if (!module) return false;
    auto* base = reinterpret_cast<unsigned char*>(module);
    auto* dos = reinterpret_cast<IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto* nt = reinterpret_cast<IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;
    auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress || !dir.Size) return false;
    auto* desc = reinterpret_cast<IMAGE_IMPORT_DESCRIPTOR*>(base + dir.VirtualAddress);
    for (; desc->Name; ++desc) {
        const char* dll = reinterpret_cast<const char*>(base + desc->Name);
        if (_stricmp(dll, targetDll) != 0) continue;
        auto* thunk = reinterpret_cast<IMAGE_THUNK_DATA*>(base + (desc->OriginalFirstThunk ? desc->OriginalFirstThunk : desc->FirstThunk));
        auto* iat = reinterpret_cast<IMAGE_THUNK_DATA*>(base + desc->FirstThunk);
        for (; thunk->u1.AddressOfData; ++thunk, ++iat) {
            if (IMAGE_SNAP_BY_ORDINAL(thunk->u1.Ordinal)) continue;
            auto* byName = reinterpret_cast<IMAGE_IMPORT_BY_NAME*>(base + thunk->u1.AddressOfData);
            if (strcmp(reinterpret_cast<const char*>(byName->Name), targetName) != 0) continue;
            DWORD oldProtect = 0;
            if (!VirtualProtect(&iat->u1.Function, sizeof(void*), PAGE_READWRITE, &oldProtect)) return false;
            if (original) *original = reinterpret_cast<void*>(iat->u1.Function);
            iat->u1.Function = reinterpret_cast<ULONG_PTR>(replacement);
            VirtualProtect(&iat->u1.Function, sizeof(void*), oldProtect, &oldProtect);
            return true;
        }
    }
    return false;
}

DWORD WINAPI TraceThread(LPVOID) {
    HMODULE combase = GetModuleHandleW(L"api-ms-win-core-winrt-l1-1-0.dll");
    if (!combase) combase = GetModuleHandleW(L"combase.dll");
    if (!combase) return 0;
    g_getStringRawBuffer = reinterpret_cast<WindowsGetStringRawBufferFn>(
        GetProcAddress(GetModuleHandleW(L"api-ms-win-core-winrt-string-l1-1-0.dll"), "WindowsGetStringRawBuffer"));
    if (!g_getStringRawBuffer) {
        g_getStringRawBuffer = reinterpret_cast<WindowsGetStringRawBufferFn>(
            GetProcAddress(combase, "WindowsGetStringRawBuffer"));
    }
    g_stringFromGUID2 = reinterpret_cast<StringFromGUID2Fn>(GetProcAddress(GetModuleHandleW(L"ole32.dll"), "StringFromGUID2"));
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (ntdll) g_captureStack = reinterpret_cast<RtlCaptureStackBackTraceFn>(GetProcAddress(ntdll, "RtlCaptureStackBackTrace"));

    HMODULE mainModule = GetModuleHandleW(nullptr);
    void* original = nullptr;
    if (!PatchIat(mainModule, "api-ms-win-core-winrt-l1-1-0.dll", "RoGetActivationFactory",
                  reinterpret_cast<void*>(&HookRoGetActivationFactory), &original)) {
        TraceLine("{\"ts\":%llu,\"error\":\"iat patch failed\",\"pid\":%lu}",
                  static_cast<unsigned long long>(GetTickCount64()), GetCurrentProcessId());
        return 0;
    }
    g_originalRoGetActivationFactory = reinterpret_cast<RoGetActivationFactoryFn>(original);
    TraceLine("{\"ts\":%llu,\"event\":\"hook installed\",\"pid\":%lu,\"original\":\"%p\"}",
              static_cast<unsigned long long>(GetTickCount64()), GetCurrentProcessId(), original);
    return 0;
}

}  // namespace

void StartGattActivationTrace() {
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    const wchar_t* name = wcsrchr(path, L'\\');
    name = name ? name + 1 : path;
    if (_wcsicmp(name, L"HiConnectivityService.exe") != 0) return;
    HANDLE thread = CreateThread(nullptr, 0, TraceThread, nullptr, 0, nullptr);
    if (thread) CloseHandle(thread);
}

}  // namespace hwnp
