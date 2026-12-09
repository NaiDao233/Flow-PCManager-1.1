// Comprehensive CFG-enabled live unit + integration test for HwPcMod wtsapi32.dll:
//   - WTS API forwarding under /guard:cf
//   - MultiMediaCodec.dll in-memory ConditionCheck::IsUsingDisCreteCard() -> false (disk Sig=Valid)
//   - Live VPN/TUN isolation (filters real singbox_tun / Clash / EasyTier / VMware / aTrust!)
//   - Simulated WiFiCx P2P SoftAP normalization + live libnstackx_util.dll!GetInterfaceNameByIP("p2p")
//   - Live libsoftbus_server.dll!GetNetworkIpByIfName("eth0"/"wlan0") -> real physical LAN IPv4!

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <wtsapi32.h>

#include <cstdio>
#include <cstdint>
#include <cstring>
#include <vector>

#include "net_guard.h"

#pragma comment(lib, "wtsapi32.lib")
#pragma comment(lib, "iphlpapi.lib")

static IP_ADAPTER_INFO MakeAdapter(const char* name, const char* desc, UINT type, const char* ip, const char* gw = "0.0.0.0") {
    IP_ADAPTER_INFO a{};
    std::snprintf(a.AdapterName, sizeof(a.AdapterName), "%s", name);
    std::snprintf(a.Description, sizeof(a.Description), "%s", desc);
    a.Type = type;
    std::snprintf(a.IpAddressList.IpAddress.String, sizeof(a.IpAddressList.IpAddress.String), "%s", ip);
    std::snprintf(a.IpAddressList.IpMask.String, sizeof(a.IpAddressList.IpMask.String), "255.255.255.0");
    std::snprintf(a.GatewayList.IpAddress.String, sizeof(a.GatewayList.IpAddress.String), "%s", gw);
    return a;
}

int main() {
    setvbuf(stdout, nullptr, _IONBF, 0);
    int failures = 0;

    // [1] Verify local wtsapi32.dll proxy loaded (same directory as test exe)
    HMODULE hWts = GetModuleHandleW(L"wtsapi32.dll");
    wchar_t wtsPath[MAX_PATH]{};
    wchar_t exePath[MAX_PATH]{};
    GetModuleFileNameW(hWts, wtsPath, MAX_PATH);
    GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    std::printf("[1] Loaded wtsapi32.dll: %ls\n", wtsPath);
    const wchar_t* wtsSlash = wcsrchr(wtsPath, L'\\');
    const wchar_t* exeSlash = wcsrchr(exePath, L'\\');
    size_t wtsDirLen = wtsSlash ? static_cast<size_t>(wtsSlash - wtsPath) : 0;
    size_t exeDirLen = exeSlash ? static_cast<size_t>(exeSlash - exePath) : 0;
    if (!wtsDirLen || wtsDirLen != exeDirLen || _wcsnicmp(wtsPath, exePath, wtsDirLen) != 0) {
        std::printf("FAIL: did not load local wtsapi32.dll!\n");
        failures++;
    }

    // [2] Forwarded WTS APIs under /guard:cf
    PWTS_SESSION_INFOW sessions = nullptr;
    DWORD count = 0;
    BOOL okEnum = WTSEnumerateSessionsW(WTS_CURRENT_SERVER_HANDLE, 0, 1, &sessions, &count);
    std::printf("[2] WTSEnumerateSessionsW: ok=%d count=%lu\n", okEnum, count);
    if (!okEnum || !sessions || count == 0) { failures++; } else { WTSFreeMemory(sessions); }

    // [3] Unit test: SanitizeAdapterInfoList (VPN head + Clash + EasyTier + VMware + aTrust + WiFiCx SoftAP + STA)
    {
        std::vector<IP_ADAPTER_INFO> list = {
            MakeAdapter("singbox_tun", "sing-tun Tunnel", IF_TYPE_PROP_VIRTUAL, "172.19.0.1"),
            MakeAdapter("clash", "Clash Meta Tunnel", MIB_IF_TYPE_ETHERNET, "198.18.0.1"),
            MakeAdapter("easytier", "EasyTier Virtual Adapter", MIB_IF_TYPE_ETHERNET, "192.168.125.2"),
            MakeAdapter("vmware8", "VMware Virtual Ethernet Adapter for VMnet8", MIB_IF_TYPE_ETHERNET, "192.168.198.1"),
            MakeAdapter("atrust", "Sangfor aTrust VPN Adapter", MIB_IF_TYPE_ETHERNET, "10.20.30.40"),
            MakeAdapter("rtk_sta", "Realtek 8852BE-VT Wireless LAN WiFi 6 PCI-E NIC", IF_TYPE_IEEE80211, "192.168.1.55", "192.168.1.1"),
            MakeAdapter("rtk_go", "Realtek 8852BE-VT Wireless LAN WiFi 6 PCI-E NIC #4", IF_TYPE_IEEE80211, "192.168.137.1"),
        };
        for (size_t i = 0; i + 1 < list.size(); ++i) list[i].Next = &list[i + 1];
        auto st = hw_netguard::SanitizeAdapterInfoList(&list[0]);
        std::printf("[3] Synthetic VPN+WiFiCx sanitize: filteredVpn=%d normalizedWfd=%d kept=%d\n",
                    st.filteredVpn, st.normalizedWfd, st.kept);
        if (st.filteredVpn != 5 || st.normalizedWfd != 1 || st.kept != 2) {
            std::printf("FAIL: expected filteredVpn=5 normalizedWfd=1 kept=2!\n");
            failures++;
        }
        bool sawSta = false, sawNormP2p = false, sawVpn = false;
        for (PIP_ADAPTER_INFO p = &list[0]; p; p = p->Next) {
            std::printf("    kept: desc=%s ip=%s\n", p->Description, p->IpAddressList.IpAddress.String);
            if (std::strcmp(p->IpAddressList.IpAddress.String, "192.168.1.55") == 0) sawSta = true;
            if (std::strcmp(p->IpAddressList.IpAddress.String, "192.168.137.1") == 0 &&
                std::strstr(p->Description, "Microsoft Wi-Fi Direct Virtual Adapter")) sawNormP2p = true;
            if (hw_netguard::IsAdapterInfoVpnOrVirtual(p)) sawVpn = true;
        }
        if (!sawSta || !sawNormP2p || sawVpn) {
            std::printf("FAIL: synthetic list verification failed!\n");
            failures++;
        }
    }

    // [3b] Unit test: USB RNDIS/NCM tethering adapter is preserved alongside VPN filtering
    {
        std::vector<IP_ADAPTER_INFO> list = {
            MakeAdapter("singbox_tun", "sing-tun Tunnel", IF_TYPE_PROP_VIRTUAL, "172.19.0.1"),
            MakeAdapter("usb_ncm", "Remote NDIS based Internet Sharing Device", MIB_IF_TYPE_ETHERNET, "192.168.42.100", "192.168.42.129"),
        };
        list[0].Next = &list[1];
        auto st = hw_netguard::SanitizeAdapterInfoList(&list[0]);
        std::printf("[3b] Synthetic USB-RNDIS+VPN sanitize: filteredVpn=%d kept=%d ip=%s\n",
                    st.filteredVpn, st.kept, list[0].IpAddressList.IpAddress.String);
        if (st.filteredVpn != 1 || st.kept != 1 ||
            std::strcmp(list[0].IpAddressList.IpAddress.String, "192.168.42.100") != 0) {
            std::printf("FAIL: USB RNDIS/NCM adapter was wrongly filtered!\n");
            failures++;
        }
    }

    // [3c] Unit test: idle MS WFD (0.0.0.0) must NOT suppress WiFiCx SoftAP (192.168.137.1) normalization,
    // and game accelerator virtual adapter (NetEase UU) must be filtered.
    {
        std::vector<IP_ADAPTER_INFO> list = {
            MakeAdapter("uu_acc", "NetEase UU Virtual Adapter", MIB_IF_TYPE_ETHERNET, "10.99.0.2"),
            MakeAdapter("idle_wfd", "Microsoft Wi-Fi Direct Virtual Adapter #2", IF_TYPE_IEEE80211, "0.0.0.0"),
            MakeAdapter("wificx_go", "Intel(R) Wi-Fi 7 BE211 320MHz #2", IF_TYPE_IEEE80211, "192.168.137.1"),
            MakeAdapter("sta", "Intel(R) Wi-Fi 7 BE211 320MHz", IF_TYPE_IEEE80211, "192.168.31.88", "192.168.31.1"),
        };
        for (size_t i = 0; i + 1 < list.size(); ++i) list[i].Next = &list[i + 1];
        auto st = hw_netguard::SanitizeAdapterInfoList(&list[0]);
        std::printf("[3c] Idle MS-WFD + WiFiCx BE211 SoftAP + UU: filteredVpn=%d normalizedWfd=%d kept=%d\n",
                    st.filteredVpn, st.normalizedWfd, st.kept);
        bool sawNormGo = false;
        for (PIP_ADAPTER_INFO p = &list[0]; p; p = p->Next) {
            if (std::strcmp(p->IpAddressList.IpAddress.String, "192.168.137.1") == 0 &&
                std::strstr(p->Description, "Microsoft Wi-Fi Direct Virtual Adapter")) {
                sawNormGo = true;
            }
        }
        if (st.filteredVpn != 1 || st.normalizedWfd != 1 || st.kept != 3 || !sawNormGo) {
            std::printf("FAIL: idle MS-WFD suppressed WiFiCx SoftAP normalization or UU leaked!\n");
            failures++;
        }
    }

    // [4] Edge case: all-VPN list must NEVER become empty
    {
        std::vector<IP_ADAPTER_INFO> onlyVpn = {
            MakeAdapter("t1", "sing-tun Tunnel", IF_TYPE_PROP_VIRTUAL, "172.19.0.1"),
        };
        auto st = hw_netguard::SanitizeAdapterInfoList(&onlyVpn[0]);
        std::printf("[4] All-VPN safe fallback: filteredVpn=%d kept=%d\n", st.filteredVpn, st.kept);
        if (st.filteredVpn != 0 || st.kept != 1) {
            std::printf("FAIL: all-VPN fallback failed!\n");
            failures++;
        }
    }

    // [5] Live PC test: ResolveRealLanIpByIfName("eth0") and ("wlan0") on THIS PC (with live singbox_tun!)
    {
        char ipEth[64]{}, maskEth[64]{}, ipWlan[64]{}, maskWlan[64]{};
        int32_t rEth = hw_netguard::ResolveRealLanIpByIfName("eth0", ipEth, maskEth, sizeof(ipEth));
        int32_t rWlan = hw_netguard::ResolveRealLanIpByIfName("wlan0", ipWlan, maskWlan, sizeof(ipWlan));
        std::printf("[5] Live ResolveRealLanIpByIfName: eth0=%d(%s/%s) wlan0=%d(%s/%s)\n",
                    rEth, ipEth, maskEth, rWlan, ipWlan, maskWlan);
        if (rEth != 0 || rWlan != 0 || ipEth[0] == '\0' || hw_netguard::IsFakeIpRange(ipEth) ||
            std::strncmp(ipEth, "172.19.", 7) == 0) {
            std::printf("FAIL: ResolveRealLanIpByIfName returned invalid or VPN IP!\n");
            failures++;
        }
    }

    // [6] Live load of REAL libnstackx_util.dll -> verify LdrRegisterDllNotification hooked its IAT!
    SetDllDirectoryW(L"C:\\Program Files\\Huawei\\PCManager");
    {
        HMODULE hNstack = LoadLibraryW(L"C:\\Program Files\\Huawei\\PCManager\\libnstackx_util.dll");
        if (!hNstack) {
            std::printf("FAIL: LoadLibrary(libnstackx_util.dll) err=%lu\n", GetLastError());
            failures++;
        } else {
            // Exact ABI from prologue: int32_t GetInterfaceNameByIP(uint32_t ipNetOrder, char* ifName, size_t len)
            char ipEth[64]{};
            hw_netguard::ResolveRealLanIpByIfName("eth0", ipEth, nullptr, sizeof(ipEth));
            using GetIfNameByIpFn = int32_t (__cdecl*)(uint32_t, char*, size_t);
            auto fn = reinterpret_cast<GetIfNameByIpFn>(GetProcAddress(hNstack, "GetInterfaceNameByIP"));
            in_addr addr{};
            inet_pton(AF_INET, ipEth, &addr);
            char ifName[64]{};
            if (fn && ipEth[0]) {
                int32_t rc = fn(addr.s_addr, ifName, sizeof(ifName));
                std::printf("[6] Live libnstackx_util!GetInterfaceNameByIP(%s) -> rc=%d ifName='%s'\n",
                            ipEth, rc, ifName);
                if (rc != 0 || ifName[0] == '\0') {
                    std::printf("FAIL: libnstackx_util!GetInterfaceNameByIP failed!\n");
                    failures++;
                }
                // Verify VPN TUN IP (172.19.0.1 / 198.18.0.1) is invisible to libnstackx_util!
                in_addr vpnAddr{};
                inet_pton(AF_INET, "172.19.0.1", &vpnAddr);
                char vpnIf[64]{};
                int32_t rcVpn = fn(vpnAddr.s_addr, vpnIf, sizeof(vpnIf));
                std::printf("[6a] Live libnstackx_util!GetInterfaceNameByIP(172.19.0.1 VPN) -> rc=%d (expected !=0)\n", rcVpn);
                if (rcVpn == 0) {
                    std::printf("FAIL: VPN adapter leaked into libnstackx_util!\n");
                    failures++;
                }
            }
        }
    }

    // [6b] Live load of REAL libsoftbus_server.dll -> verify GetNetworkIpByIfName IAT is hooked!
    {
        HMODULE hSb = LoadLibraryW(L"C:\\Program Files\\Huawei\\PCManager\\libsoftbus_server.dll");
        std::printf("[6b] LoadLibrary(libsoftbus_server.dll) -> %p\n", static_cast<void*>(hSb));
        if (!hSb) {
            std::printf("FAIL: libsoftbus_server.dll load err=%lu\n", GetLastError());
            failures++;
        } else {
            // Verify libsoftbus_server's IAT entry for libsoftbus_adapter!GetNetworkIpByIfName now points
            // to our HookedGetNetworkIpByIfName (not the -1 stub) and returns real LAN IP!
            using GetNetIpFn = int32_t (__cdecl*)(const char*, char*, char*, uint32_t);
            auto* base = reinterpret_cast<uint8_t*>(hSb);
            auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
            auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
            auto* desc = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(
                base + nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
            GetNetIpFn hookedEntry = nullptr;
            for (; desc->Name; ++desc) {
                if (_stricmp(reinterpret_cast<const char*>(base + desc->Name), "libsoftbus_adapter.dll") != 0) continue;
                auto* ot = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->OriginalFirstThunk);
                auto* ft = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->FirstThunk);
                for (; ot->u1.AddressOfData; ++ot, ++ft) {
                    if (IMAGE_SNAP_BY_ORDINAL64(ot->u1.Ordinal)) continue;
                    auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + ot->u1.AddressOfData);
                    if (std::strcmp(reinterpret_cast<const char*>(ibn->Name), "GetNetworkIpByIfName") == 0) {
                        hookedEntry = reinterpret_cast<GetNetIpFn>(ft->u1.Function);
                        break;
                    }
                }
            }
            char sbIp[64]{};
            int32_t sbRc = hookedEntry ? hookedEntry("eth0", sbIp, nullptr, sizeof(sbIp)) : -99;
            std::printf("[6c] Live libsoftbus_server IAT GetNetworkIpByIfName('eth0') -> rc=%d ip='%s'\n", sbRc, sbIp);
            if (sbRc != 0 || sbIp[0] == '\0') {
                std::printf("FAIL: libsoftbus_server IAT GetNetworkIpByIfName not hooked or failed!\n");
                failures++;
            }

            // [6d] Verify libsoftbus_server IAT libwifi_sdk!IsWifiActive is hooked and returns 1
            using IsWifiFn = int32_t (__cdecl*)();
            IsWifiFn hookedWifi = nullptr;
            auto* desc2 = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(
                base + nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
            for (; desc2->Name; ++desc2) {
                if (_stricmp(reinterpret_cast<const char*>(base + desc2->Name), "libwifi_sdk.dll") != 0) continue;
                auto* ot = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc2->OriginalFirstThunk);
                auto* ft = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc2->FirstThunk);
                for (; ot->u1.AddressOfData; ++ot, ++ft) {
                    if (IMAGE_SNAP_BY_ORDINAL64(ot->u1.Ordinal)) continue;
                    auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + ot->u1.AddressOfData);
                    if (std::strcmp(reinterpret_cast<const char*>(ibn->Name), "IsWifiActive") == 0) {
                        hookedWifi = reinterpret_cast<IsWifiFn>(ft->u1.Function);
                        break;
                    }
                }
            }
            int32_t wifiRc = hookedWifi ? hookedWifi() : -99;
            std::printf("[6d] Live libsoftbus_server IAT IsWifiActive() -> %d\n", wifiRc);
            if (wifiRc != 1) {
                std::printf("FAIL: libsoftbus_server IAT IsWifiActive not hooked or != 1!\n");
                failures++;
            }
        }
    }

    // [6e] Live load of REAL SynergyService.dll -> verify Hid2dIsWifiActive IAT LAN fallback returns 0 + active=true!
    {
        SetDllDirectoryW(L"C:\\Program Files\\Huawei\\PCManager");
        HMODULE hSyn = LoadLibraryExW(
            L"C:\\Program Files\\Huawei\\PCManager\\plugins\\SynergyService.dll",
            nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (!hSyn) {
            hSyn = LoadLibraryW(L"C:\\Program Files\\Huawei\\PCManager\\plugins\\SynergyService.dll");
        }
        std::printf("[6e] LoadLibrary(SynergyService.dll) -> %p (err=%lu)\n",
                    static_cast<void*>(hSyn), hSyn ? 0UL : GetLastError());
        if (!hSyn) {
            // Also directly unit-test HookedHid2dIsWifiActive LAN fallback with a failing orig stub
            hw_netguard::g_origHid2dIsWifiActive = [](bool* out) -> int32_t { if (out) *out = false; return -1; };
            bool active = false;
            int32_t hrc = hw_netguard::HookedHid2dIsWifiActive(&active);
            std::printf("[6e-unit] HookedHid2dIsWifiActive(&active) LAN fallback -> rc=%d active=%d\n",
                        hrc, active ? 1 : 0);
            if (hrc != 0 || !active) {
                std::printf("FAIL: HookedHid2dIsWifiActive LAN fallback failed!\n");
                failures++;
            }
        } else {
            using Hid2dFn = int32_t (__cdecl*)(bool*);
            auto* base = reinterpret_cast<uint8_t*>(hSyn);
            auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
            auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
            auto* desc = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(
                base + nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
            Hid2dFn hookedHid2d = nullptr;
            for (; desc->Name; ++desc) {
                if (_stricmp(reinterpret_cast<const char*>(base + desc->Name), "HiConnectivitySDK.dll") != 0) continue;
                auto* ot = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->OriginalFirstThunk);
                auto* ft = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->FirstThunk);
                for (; ot->u1.AddressOfData; ++ot, ++ft) {
                    if (IMAGE_SNAP_BY_ORDINAL64(ot->u1.Ordinal)) continue;
                    auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + ot->u1.AddressOfData);
                    if (std::strcmp(reinterpret_cast<const char*>(ibn->Name),
                                    "?Hid2dIsWifiActive@Hid2dApi@@SA?AW4WifiErrorCode@@PEA_N@Z") == 0) {
                        hookedHid2d = reinterpret_cast<Hid2dFn>(ft->u1.Function);
                        break;
                    }
                }
            }
            bool active = false;
            int32_t hrc = hookedHid2d ? hookedHid2d(&active) : -99;
            std::printf("[6e] Live SynergyService IAT Hid2dIsWifiActive(&active) -> rc=%d active=%d\n",
                        hrc, active ? 1 : 0);
            if (hrc != 0 || !active) {
                std::printf("FAIL: SynergyService IAT Hid2dIsWifiActive LAN fallback failed!\n");
                failures++;
            }
        }
    }

    // [7] Live load of REAL MultiMediaCodec.dll -> verify in-memory IsUsingDisCreteCard() == false
    {
        HMODULE hCodec = LoadLibraryW(L"C:\\Program Files\\Huawei\\PCManager\\MultiMediaCodec.dll");
        if (!hCodec) {
            std::printf("FAIL: LoadLibrary(MultiMediaCodec.dll) err=%lu\n", GetLastError());
            failures++;
        } else {
            using IsDiscreteFn = bool (__fastcall*)(void*);
            auto fn = reinterpret_cast<IsDiscreteFn>(
                GetProcAddress(hCodec, "?IsUsingDisCreteCard@ConditionCheck@@QEAA_NXZ"));
            alignas(16) uint8_t dummyThis[64]{};
            bool res = fn ? fn(dummyThis) : true;
            std::printf("[7] Live MultiMediaCodec!IsUsingDisCreteCard() -> %s\n", res ? "true" : "false");
            if (res) {
                std::printf("FAIL: expected false!\n");
                failures++;
            }
        }
    }

    // [8] Live load of REAL MonSysPerfPlugin.dll -> verify cursor-teleport IAT hooks
    {
        HMODULE hMon = LoadLibraryExW(
            L"C:\\Program Files\\Huawei\\PCManager\\plugins\\MonSysPerfPlugin.dll",
            nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        std::printf("[8] LoadLibrary(MonSysPerfPlugin.dll) -> %p (err=%lu)\n",
                    static_cast<void*>(hMon), hMon ? 0ul : GetLastError());
        if (hMon) {
            auto* base = reinterpret_cast<uint8_t*>(hMon);
            auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
            auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
            auto* desc = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(
                base + nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
            HMODULE hUser32 = GetModuleHandleW(L"user32.dll");
            void* realInitTouch = hUser32 ? reinterpret_cast<void*>(GetProcAddress(hUser32, "InitializeTouchInjection")) : nullptr;
            void* realInjectTouch = hUser32 ? reinterpret_cast<void*>(GetProcAddress(hUser32, "InjectTouchInput")) : nullptr;
            void* realSetCursor = hUser32 ? reinterpret_cast<void*>(GetProcAddress(hUser32, "SetCursorPos")) : nullptr;
            void* iatInitTouch = nullptr;
            void* iatInjectTouch = nullptr;
            void* iatSetCursor = nullptr;
            for (; desc->Name; ++desc) {
                if (_stricmp(reinterpret_cast<const char*>(base + desc->Name), "USER32.dll") != 0) continue;
                auto* ot = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->OriginalFirstThunk);
                auto* ft = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->FirstThunk);
                for (; ot->u1.AddressOfData; ++ot, ++ft) {
                    if (IMAGE_SNAP_BY_ORDINAL64(ot->u1.Ordinal)) continue;
                    auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + ot->u1.AddressOfData);
                    const char* fn = reinterpret_cast<const char*>(ibn->Name);
                    if (std::strcmp(fn, "InitializeTouchInjection") == 0) iatInitTouch = reinterpret_cast<void*>(ft->u1.Function);
                    if (std::strcmp(fn, "InjectTouchInput") == 0) iatInjectTouch = reinterpret_cast<void*>(ft->u1.Function);
                    if (std::strcmp(fn, "SetCursorPos") == 0) iatSetCursor = reinterpret_cast<void*>(ft->u1.Function);
                }
            }
            const bool hooked1 = (iatInitTouch && iatInitTouch != realInitTouch);
            const bool hooked2 = (iatInjectTouch && iatInjectTouch != realInjectTouch);
            const bool hooked3 = (iatSetCursor && iatSetCursor != realSetCursor);
            using InitTouchFn = BOOL (WINAPI*)(UINT32, DWORD);
            BOOL rc = hooked1 ? reinterpret_cast<InitTouchFn>(iatInitTouch)(1, 1) : TRUE;
            std::printf("[8a] MonSysPerfPlugin IAT hooked: InitTouch=%d InjectTouch=%d SetCursorPos=%d; InitTouch(1,1)=%d\n",
                        hooked1 ? 1 : 0, hooked2 ? 1 : 0, hooked3 ? 1 : 0, rc);
            if (!hooked1 || !hooked2 || !hooked3 || rc != FALSE) {
                std::printf("FAIL: MonSysPerfPlugin cursor-fix IAT hook check failed!\n");
                failures++;
            }
        }
    }

    // [9] Live load of REAL libhosdmsdp.dll -> verify OpenSession IAT hook
    {
        HMODULE hDmsdp = LoadLibraryExW(
            L"C:\\Program Files\\Huawei\\PCManager\\libhosdmsdp.dll",
            nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
        std::printf("[9] LoadLibrary(libhosdmsdp.dll) -> %p (err=%lu)\n",
                    static_cast<void*>(hDmsdp), hDmsdp ? 0ul : GetLastError());
        if (hDmsdp) {
            auto* base = reinterpret_cast<uint8_t*>(hDmsdp);
            auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
            auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
            auto* desc = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(
                base + nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress);
            HMODULE hSbCli = GetModuleHandleW(L"libsoftbus_client.dll");
            void* realOpen = hSbCli ? reinterpret_cast<void*>(GetProcAddress(hSbCli, "OpenSession")) : nullptr;
            void* iatOpen = nullptr;
            for (; desc->Name; ++desc) {
                if (_stricmp(reinterpret_cast<const char*>(base + desc->Name), "libsoftbus_client.dll") != 0) continue;
                auto* ot = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->OriginalFirstThunk);
                auto* ft = reinterpret_cast<const IMAGE_THUNK_DATA64*>(base + desc->FirstThunk);
                for (; ot->u1.AddressOfData; ++ot, ++ft) {
                    if (IMAGE_SNAP_BY_ORDINAL64(ot->u1.Ordinal)) continue;
                    auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + ot->u1.AddressOfData);
                    if (std::strcmp(reinterpret_cast<const char*>(ibn->Name), "OpenSession") == 0) {
                        iatOpen = reinterpret_cast<void*>(ft->u1.Function);
                        break;
                    }
                }
            }
            const bool hooked = (iatOpen && iatOpen != realOpen);
            std::printf("[9a] libhosdmsdp IAT OpenSession hooked=%d (iat=%p real=%p)\n",
                        hooked ? 1 : 0, iatOpen, realOpen);
            if (!hooked) {
                std::printf("FAIL: libhosdmsdp IAT OpenSession not hooked!\n");
                failures++;
            }
        }
    }

    std::printf("RESULT: %s (failures=%d)\n", failures == 0 ? "ALL PASS" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}
