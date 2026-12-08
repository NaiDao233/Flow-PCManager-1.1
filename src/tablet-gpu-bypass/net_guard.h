#pragma once
// HwPcMod Phase 1 Network Guard:
//   1. VPN / TUN / TAP / VM virtual adapter isolation for GetAdaptersInfo & GetAdaptersAddresses
//      (protects HwDistributedMainService / libnstackx_util, HwMdcCenter / SynergyService,
//       and HiConnectivityService from Clash/Mihomo/sing-box/EasyTier/aTrust/Tailscale/ZeroTier/
//       WireGuard/VMware/Hyper-V/WSL route & broadcast hijacking).
//   2. Cross-process WiFiCx P2P SoftAP normalization (192.168.137.1 / 192.168.49.1 ->
//      "Microsoft Wi-Fi Direct Virtual Adapter #9") so libnstackx_util!GetInterfaceNameByIP
//      and SynergyService classify WiFiCx SoftAP as "p2p" instead of "wlan".
//   3. Real physical LAN IPv4 resolver for libsoftbus_adapter!GetNetworkIpByIfName
//      (replaces Huawei's Windows -1 stub so DSoftBus LNN gets real physical Wi-Fi or Ethernet
//       LAN IPv4 instead of 127.0.0.1, enabling wired-desktop & Co-LAN SoftBus resilience).

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <string>

namespace hw_netguard {

using LogFn = void (*)(const char*);
inline LogFn g_logFn = nullptr;

using GetAdaptersInfoFn = ULONG (WINAPI*)(PIP_ADAPTER_INFO, PULONG);
using GetAdaptersAddressesFn = ULONG (WINAPI*)(ULONG, ULONG, PVOID, PIP_ADAPTER_ADDRESSES, PULONG);
using GetNetworkIpByIfNameFn = int32_t (__cdecl*)(const char*, char*, char*, uint32_t);
using IsWifiActiveFn = int32_t (__cdecl*)();
using Hid2dIsWifiActiveFn = int32_t (__cdecl*)(bool*);

// Exact 32-byte SessionAttribute layout verified from libhosdmsdp.dll (0x18005EDE2..0x18005EE12)
// where [rsp+40h..rsp+5Fh] sits immediately before stack canary at [rsp+60h].
struct HwSoftBusSessionAttr {
    int32_t dataType;
    int32_t linkTypeNum;
    int32_t linkType[4];
    int32_t fastTransOrReserved;
    int32_t streamType;
};
static_assert(sizeof(HwSoftBusSessionAttr) == 32, "SessionAttribute must be 32 bytes");

using OpenSessionFn = int32_t (__cdecl*)(
    const char* mySessionName,
    const char* peerSessionName,
    const char* peerNetworkId,
    const char* groupId,
    const HwSoftBusSessionAttr* attr);

inline GetAdaptersInfoFn g_origGetAdaptersInfo = nullptr;
inline GetAdaptersAddressesFn g_origGetAdaptersAddresses = nullptr;
inline GetNetworkIpByIfNameFn g_origGetNetworkIpByIfName = nullptr;
inline IsWifiActiveFn g_origIsWifiActive = nullptr;
inline Hid2dIsWifiActiveFn g_origHid2dIsWifiActive = nullptr;
inline OpenSessionFn g_origDmsdpOpenSession = nullptr;

inline GetAdaptersInfoFn GetRealGetAdaptersInfo() {
    if (g_origGetAdaptersInfo) return g_origGetAdaptersInfo;
    HMODULE h = GetModuleHandleW(L"iphlpapi.dll");
    if (!h) h = LoadLibraryW(L"iphlpapi.dll");
    return h ? reinterpret_cast<GetAdaptersInfoFn>(GetProcAddress(h, "GetAdaptersInfo")) : nullptr;
}

inline GetAdaptersAddressesFn GetRealGetAdaptersAddresses() {
    if (g_origGetAdaptersAddresses) return g_origGetAdaptersAddresses;
    HMODULE h = GetModuleHandleW(L"iphlpapi.dll");
    if (!h) h = LoadLibraryW(L"iphlpapi.dll");
    return h ? reinterpret_cast<GetAdaptersAddressesFn>(GetProcAddress(h, "GetAdaptersAddresses")) : nullptr;
}

inline void LogMsg(const char* msg) {
    if (g_logFn) g_logFn(msg);
}

inline bool IsDisabledByFlag() {
    return GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\net-guard\\disabled.flag") != INVALID_FILE_ATTRIBUTES;
}

inline bool IsLanIpHookDisabled() {
    if (GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\net-guard\\no-lan-ip.flag") != INVALID_FILE_ATTRIBUTES) {
        return true;
    }
    return false;
}

inline bool IsLanFirstEnabled() {
    return GetFileAttributesW(L"C:\\ProgramData\\HwPcMod\\net-guard\\lan-first.flag") != INVALID_FILE_ATTRIBUTES;
}

inline bool ContainsAsciiI(const char* hay, const char* needle) {
    if (!hay || !needle || !*needle) return false;
    const size_t nlen = std::strlen(needle);
    for (const char* p = hay; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i]) {
            unsigned char a = static_cast<unsigned char>(p[i]);
            unsigned char b = static_cast<unsigned char>(needle[i]);
            if (std::tolower(a) != std::tolower(b)) break;
            ++i;
        }
        if (i == nlen) return true;
    }
    return false;
}

inline bool ContainsWideI(const wchar_t* hay, const wchar_t* needle) {
    if (!hay || !needle || !*needle) return false;
    const size_t nlen = std::wcslen(needle);
    for (const wchar_t* p = hay; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i]) {
            wchar_t a = p[i];
            wchar_t b = needle[i];
            if (a >= L'A' && a <= L'Z') a = static_cast<wchar_t>(a + 32);
            if (b >= L'A' && b <= L'Z') b = static_cast<wchar_t>(b + 32);
            if (a != b) break;
            ++i;
        }
        if (i == nlen) return true;
    }
    return false;
}

inline bool IsHuaweiOrMsSoftApIp(const char* ip) {
    if (!ip || !*ip) return false;
    return std::strncmp(ip, "192.168.137.", 12) == 0 ||
           std::strncmp(ip, "192.168.49.", 11) == 0;
}

inline bool IsValidUsableIpv4(const char* ip) {
    if (!ip || !*ip) return false;
    if (std::strcmp(ip, "0.0.0.0") == 0) return false;
    if (std::strncmp(ip, "127.", 4) == 0) return false;
    if (std::strncmp(ip, "169.254.", 8) == 0) return false;
    return true;
}

// RFC 2544 benchmark range (198.18.0.0/15) is the standard Clash / Mihomo / sing-box Fake-IP TUN range.
inline bool IsFakeIpRange(const char* ip) {
    if (!ip) return false;
    unsigned a = 0, b = 0, c = 0, d = 0;
    if (sscanf_s(ip, "%u.%u.%u.%u", &a, &b, &c, &d) != 4) return false;
    if (a == 198 && (b == 18 || b == 19)) return true;
    return false;
}

// Check if IPv4 is in 100.64.0.0/10 CGNAT range (commonly used by Tailscale / EasyTier / ZeroTier).
inline bool IsCgnatRange(const char* ip) {
    if (!ip) return false;
    unsigned a = 0, b = 0, c = 0, d = 0;
    if (sscanf_s(ip, "%u.%u.%u.%u", &a, &b, &c, &d) != 4) return false;
    return (a == 100 && b >= 64 && b <= 127);
}

inline bool IsUsbTetherNameA(const char* text) {
    if (!text || !*text) return false;
    return ContainsAsciiI(text, "Remote NDIS") ||
           ContainsAsciiI(text, "USB NCM") ||
           ContainsAsciiI(text, "RNDIS") ||
           ContainsAsciiI(text, "HUAWEI Mobile");
}

inline bool IsUsbTetherNameW(const wchar_t* text) {
    if (!text || !*text) return false;
    return ContainsWideI(text, L"Remote NDIS") ||
           ContainsWideI(text, L"USB NCM") ||
           ContainsWideI(text, L"RNDIS") ||
           ContainsWideI(text, L"HUAWEI Mobile");
}

inline bool IsVpnOrVirtualNameA(const char* text) {
    if (!text || !*text) return false;
    // Never classify Microsoft Wi-Fi Direct Virtual Adapter or Phone USB RNDIS/NCM tethering as VPN/VM!
    if (ContainsAsciiI(text, "Wi-Fi Direct") || ContainsAsciiI(text, "WiFi Direct")) return false;
    if (IsUsbTetherNameA(text)) return false;

    static const char* const kBlocked[] = {
        "sing-tun", "singbox", "sing_tun", "wintun", "clash", "mihomo", "metacubex",
        "nekobox", "nekoray", "v2ray", "shadowsocks", "xray", "tun2socks",
        "easytier", "tailscale", "zerotier", "wireguard", "nordlynx", "surfshark",
        "expressvpn", "protonvpn", "mullvad", "warp", "cloudflare",
        "atrust", "sangfor", "easyconnect", "anyconnect", "fortinet", "fortissl",
        "globalprotect", "pulse secure", "ivanti", "array ssl", "softether",
        "openvpn", "tap-windows", "tap0901", "openvpn data channel", "vpn",
        "vmware", "vmnet", "virtualbox", "vbox", "hyper-v", "vethernet", "wsl",
        "radmin", "hamachi", "npcap", "loopback", "teredo", "isatap", "6to4",
        "bluetooth device (personal area network)", "wan miniport", "kernel debug",
        "meta tunnel", "flclash", "verge", "hiddify", "v2rayn",
        "netease uu", "uu_tap", "leigod", "biubiu"
    };
    for (const char* kw : kBlocked) {
        if (ContainsAsciiI(text, kw)) return true;
    }
    return false;
}

inline bool IsVpnOrVirtualNameW(const wchar_t* text) {
    if (!text || !*text) return false;
    if (ContainsWideI(text, L"Wi-Fi Direct") || ContainsWideI(text, L"WiFi Direct")) return false;
    if (IsUsbTetherNameW(text)) return false;

    static const wchar_t* const kBlocked[] = {
        L"sing-tun", L"singbox", L"sing_tun", L"wintun", L"clash", L"mihomo", L"metacubex",
        L"nekobox", L"nekoray", L"v2ray", L"shadowsocks", L"xray", L"tun2socks",
        L"easytier", L"tailscale", L"zerotier", L"wireguard", L"nordlynx", L"surfshark",
        L"expressvpn", L"protonvpn", L"mullvad", L"warp", L"cloudflare",
        L"atrust", L"sangfor", L"easyconnect", L"anyconnect", L"fortinet", L"fortissl",
        L"globalprotect", L"pulse secure", L"ivanti", L"array ssl", L"softether",
        L"openvpn", L"tap-windows", L"tap0901", L"vpn",
        L"vmware", L"vmnet", L"virtualbox", L"vbox", L"hyper-v", L"vethernet", L"wsl",
        L"radmin", L"hamachi", L"npcap", L"loopback", L"teredo", L"isatap", L"6to4",
        L"bluetooth device (personal area network)", L"wan miniport", L"kernel debug",
        L"meta tunnel", L"flclash", L"verge", L"hiddify", L"v2rayn",
        L"netease uu", L"uu_tap", L"leigod", L"biubiu"
    };
    for (const wchar_t* kw : kBlocked) {
        if (ContainsWideI(text, kw)) return true;
    }
    return false;
}

inline bool IsAdapterInfoVpnOrVirtual(const IP_ADAPTER_INFO* a) {
    if (!a) return false;
    if (ContainsAsciiI(a->Description, "Wi-Fi Direct")) return false;
    if (IsUsbTetherNameA(a->Description)) return false;
    const char* ip = a->IpAddressList.IpAddress.String;
    if (IsHuaweiOrMsSoftApIp(ip)) return false;

    // Non-physical interface types (PropVirtual=53, Tunnel=131, Loopback=24, Other=1 with non-WiFi/Eth)
    if (a->Type == IF_TYPE_PROP_VIRTUAL || a->Type == IF_TYPE_TUNNEL ||
        a->Type == MIB_IF_TYPE_LOOPBACK || a->Type == MIB_IF_TYPE_PPP) {
        return true;
    }
    if (IsFakeIpRange(ip)) return true;
    if (IsVpnOrVirtualNameA(a->Description) || IsVpnOrVirtualNameA(a->AdapterName)) return true;
    // Unknown/Other interface type carrying CGNAT IP is almost always a TUN overlay (sing-box/Tailscale/EasyTier)
    if (a->Type != IF_TYPE_IEEE80211 && a->Type != MIB_IF_TYPE_ETHERNET && IsCgnatRange(ip)) {
        return true;
    }
    return false;
}

inline bool IsAdapterAddrVpnOrVirtual(const IP_ADAPTER_ADDRESSES* a) {
    if (!a) return false;
    if (ContainsWideI(a->Description, L"Wi-Fi Direct") || ContainsWideI(a->FriendlyName, L"Wi-Fi Direct")) {
        return false;
    }
    if (IsUsbTetherNameW(a->Description) || IsUsbTetherNameW(a->FriendlyName)) {
        return false;
    }
    if (a->IfType == IF_TYPE_PROP_VIRTUAL || a->IfType == IF_TYPE_TUNNEL ||
        a->IfType == IF_TYPE_SOFTWARE_LOOPBACK || a->IfType == IF_TYPE_PPP) {
        return true;
    }
    if (IsVpnOrVirtualNameW(a->Description) || IsVpnOrVirtualNameW(a->FriendlyName)) return true;
    // Check unicast IPv4 addresses for Fake-IP 198.18.0.0/15
    for (const IP_ADAPTER_UNICAST_ADDRESS* ua = a->FirstUnicastAddress; ua; ua = ua->Next) {
        if (ua->Address.lpSockaddr && ua->Address.lpSockaddr->sa_family == AF_INET) {
            const auto* sin = reinterpret_cast<const sockaddr_in*>(ua->Address.lpSockaddr);
            const uint8_t b0 = static_cast<uint8_t>(sin->sin_addr.S_un.S_un_b.s_b1);
            const uint8_t b1 = static_cast<uint8_t>(sin->sin_addr.S_un.S_un_b.s_b2);
            if (b0 == 198 && (b1 == 18 || b1 == 19)) return true;
            if (a->IfType != IF_TYPE_IEEE80211 && a->IfType != IF_TYPE_ETHERNET_CSMACD &&
                b0 == 100 && b1 >= 64 && b1 <= 127) {
                return true;
            }
        }
    }
    return false;
}

// Cross-process WiFiCx SoftAP normalization + VPN/Virtual adapter filtering on IP_ADAPTER_INFO list.
// Operates IN-PLACE on caller's buffer (relinking Next pointers safely without freeing caller memory).
// Returns how many adapters were filtered out and how many WiFiCx P2P adapters were normalized.
struct SanitizeStats {
    int filteredVpn = 0;
    int normalizedWfd = 0;
    int kept = 0;
};

inline SanitizeStats SanitizeAdapterInfoList(PIP_ADAPTER_INFO head) {
    SanitizeStats st{};
    if (!head) return st;

    // Pass 1: check if there is already a native "Microsoft Wi-Fi Direct Virtual Adapter"
    // that ACTUALLY holds the active SoftAP IP (192.168.137.x / 192.168.49.x).
    // An idle/disconnected MS WFD adapter (0.0.0.0) must NOT suppress Pass 2 WiFiCx normalization!
    bool hasNativeMsWfdWithSoftApIp = false;
    int totalCount = 0;
    int nonVpnCount = 0;
    for (PIP_ADAPTER_INFO p = head; p; p = p->Next) {
        totalCount++;
        if (ContainsAsciiI(p->Description, "Microsoft Wi-Fi Direct Virtual Adapter") &&
            IsHuaweiOrMsSoftApIp(p->IpAddressList.IpAddress.String)) {
            hasNativeMsWfdWithSoftApIp = true;
        }
        if (!IsAdapterInfoVpnOrVirtual(p)) {
            nonVpnCount++;
        }
    }

    // Pass 2: WiFiCx SoftAP description normalization (so libnstackx_util!GetInterfaceNameByIP
    // and SynergyService classify 192.168.137.1 / 192.168.49.1 WiFiCx adapters as "p2p"!)
    if (!hasNativeMsWfdWithSoftApIp) {
        for (PIP_ADAPTER_INFO p = head; p; p = p->Next) {
            if (p->Type != IF_TYPE_IEEE80211) continue;
            const char* ip = p->IpAddressList.IpAddress.String;
            if (IsHuaweiOrMsSoftApIp(ip)) {
                std::snprintf(p->Description, sizeof(p->Description), "Microsoft Wi-Fi Direct Virtual Adapter #9");
                st.normalizedWfd++;
                break;
            }
        }
    }

    // Pass 3: Filter out VPN/TUN/VM virtual adapters ONLY if at least 1 real non-VPN adapter remains!
    if (nonVpnCount > 0 && nonVpnCount < totalCount) {
        // If head itself is VPN/virtual, swap the first non-VPN node's contents into head so caller's
        // original head pointer remains valid and points to a real adapter!
        if (IsAdapterInfoVpnOrVirtual(head)) {
            PIP_ADAPTER_INFO prevReal = head;
            PIP_ADAPTER_INFO firstReal = head->Next;
            while (firstReal && IsAdapterInfoVpnOrVirtual(firstReal)) {
                prevReal = firstReal;
                firstReal = firstReal->Next;
            }
            if (firstReal) {
                // Save linkage, swap payloads carefully:
                // head will hold *firstReal (with Next pointing to the remaining nodes after firstReal
                // and skipping the dropped VPN nodes before it).
                PIP_ADAPTER_INFO afterReal = firstReal->Next;
                // Count dropped nodes before firstReal (including original head)
                int droppedPrefix = 0;
                for (PIP_ADAPTER_INFO q = head; q && q != firstReal; q = q->Next) droppedPrefix++;
                st.filteredVpn += droppedPrefix;

                // Copy firstReal into head; fix IpAddressList.Next if it pointed inside firstReal
                IP_ADAPTER_INFO copy = *firstReal;
                // Note: IpAddressList / GatewayList / DhcpServer in GetAdaptersInfo rarely chain extra
                // nodes, and if they do those pointers point to other offsets in the caller's flat buffer
                // (not inside *firstReal itself), so shallow struct copy preserves external pointers cleanly!
                copy.Next = afterReal;
                *head = copy;
                (void)prevReal;
            }
        }
        // Now head is guaranteed non-VPN; unlink remaining VPN nodes after head.
        PIP_ADAPTER_INFO cur = head;
        st.kept = 1;
        while (cur && cur->Next) {
            if (IsAdapterInfoVpnOrVirtual(cur->Next)) {
                cur->Next = cur->Next->Next;
                st.filteredVpn++;
            } else {
                cur = cur->Next;
                st.kept++;
            }
        }
    } else {
        st.kept = totalCount;
    }
    return st;
}

// Same safe in-place filtering for GetAdaptersAddresses linked list (used by libnstackx_congestion, nfonehop).
inline SanitizeStats SanitizeAdapterAddressesList(PIP_ADAPTER_ADDRESSES head) {
    SanitizeStats st{};
    if (!head) return st;
    int totalCount = 0;
    int nonVpnCount = 0;
    for (PIP_ADAPTER_ADDRESSES p = head; p; p = p->Next) {
        totalCount++;
        if (!IsAdapterAddrVpnOrVirtual(p)) nonVpnCount++;
    }
    if (nonVpnCount > 0 && nonVpnCount < totalCount) {
        if (IsAdapterAddrVpnOrVirtual(head)) {
            PIP_ADAPTER_ADDRESSES firstReal = head->Next;
            int droppedPrefix = 1;
            while (firstReal && IsAdapterAddrVpnOrVirtual(firstReal)) {
                firstReal = firstReal->Next;
                droppedPrefix++;
            }
            if (firstReal) {
                PIP_ADAPTER_ADDRESSES afterReal = firstReal->Next;
                IP_ADAPTER_ADDRESSES copy = *firstReal;
                copy.Next = afterReal;
                *head = copy;
                st.filteredVpn += droppedPrefix;
            }
        }
        PIP_ADAPTER_ADDRESSES cur = head;
        st.kept = 1;
        while (cur && cur->Next) {
            if (IsAdapterAddrVpnOrVirtual(cur->Next)) {
                cur->Next = cur->Next->Next;
                st.filteredVpn++;
            } else {
                cur = cur->Next;
                st.kept++;
            }
        }
    } else {
        st.kept = totalCount;
    }
    return st;
}

// Real Windows physical LAN IPv4 resolver for libsoftbus_adapter.dll!GetNetworkIpByIfName:
//   int32_t GetNetworkIpByIfName(const char* ifName, char* ip, char* netmask, uint32_t len)
// Replaces Huawei's stub (mov eax, -1; ret) on Windows so DSoftBus LNN gets the true physical
// Wi-Fi or Ethernet LAN IPv4 (strictly excluding VPN/TUN/VM virtual adapters and SoftAP 192.168.137.x).
inline int32_t ResolveRealLanIpByIfName(const char* ifName, char* ipOut, char* maskOut, uint32_t len) {
    if (!ifName || !ipOut || len < 8) return -1;

    GetAdaptersInfoFn realGetAdapters = GetRealGetAdaptersInfo();
    if (!realGetAdapters) return -1;

    ULONG bufLen = 16384;
    PIP_ADAPTER_INFO buf = static_cast<PIP_ADAPTER_INFO>(HeapAlloc(GetProcessHeap(), 0, bufLen));
    if (!buf) return -1;

    DWORD rc = realGetAdapters(buf, &bufLen);
    if (rc == ERROR_BUFFER_OVERFLOW) {
        HeapFree(GetProcessHeap(), 0, buf);
        buf = static_cast<PIP_ADAPTER_INFO>(HeapAlloc(GetProcessHeap(), 0, bufLen));
        if (!buf) return -1;
        rc = realGetAdapters(buf, &bufLen);
    }
    if (rc != ERROR_SUCCESS) {
        HeapFree(GetProcessHeap(), 0, buf);
        return -1;
    }

    const bool wantWifi = (std::strncmp(ifName, "wlan", 4) == 0);
    const bool wantEth  = (std::strncmp(ifName, "eth", 3) == 0);

    const IP_ADAPTER_INFO* bestWifi = nullptr;
    const IP_ADAPTER_INFO* bestEth  = nullptr;
    const IP_ADAPTER_INFO* bestUsb  = nullptr;

    for (const IP_ADAPTER_INFO* a = buf; a; a = a->Next) {
        if (IsAdapterInfoVpnOrVirtual(a)) continue;
        const char* ip = a->IpAddressList.IpAddress.String;
        if (!IsValidUsableIpv4(ip)) continue;
        if (IsHuaweiOrMsSoftApIp(ip)) continue;  // Never report P2P SoftAP as LAN wlan0/eth0
        if (ContainsAsciiI(a->Description, "Wi-Fi Direct")) continue;

        const bool hasGateway = IsValidUsableIpv4(a->GatewayList.IpAddress.String);

        if (IsUsbTetherNameA(a->Description)) {
            if (!bestUsb || (hasGateway && !IsValidUsableIpv4(bestUsb->GatewayList.IpAddress.String))) {
                bestUsb = a;
            }
        } else if (a->Type == IF_TYPE_IEEE80211) {
            if (!bestWifi || (hasGateway && !IsValidUsableIpv4(bestWifi->GatewayList.IpAddress.String))) {
                bestWifi = a;
            }
        } else if (a->Type == MIB_IF_TYPE_ETHERNET) {
            if (!bestEth || (hasGateway && !IsValidUsableIpv4(bestEth->GatewayList.IpAddress.String))) {
                bestEth = a;
            }
        }
    }

    // Policy:
    // - "eth0": return physical Ethernet (or USB RNDIS/NCM tethering if no Ethernet).
    // - "wlan0": return physical Wi-Fi; if no Wi-Fi is up (wired-only desktop or USB-tethered PC!),
    //   fall back cleanly to physical Ethernet or USB RNDIS/NCM so SoftBus LAN always gets a real LAN IPv4.
    const IP_ADAPTER_INFO* chosen = nullptr;
    if (wantEth) {
        chosen = bestEth ? bestEth : bestUsb;
    } else if (wantWifi) {
        chosen = bestWifi ? bestWifi : (bestEth ? bestEth : bestUsb);
    } else {
        chosen = bestWifi ? bestWifi : (bestEth ? bestEth : bestUsb);
    }

    int32_t ret = -1;
    if (chosen) {
        const char* ip = chosen->IpAddressList.IpAddress.String;
        const char* mask = chosen->IpAddressList.IpMask.String;
        if (std::strlen(ip) < len) {
            std::snprintf(ipOut, len, "%s", ip);
            if (maskOut && len > 0 && mask && *mask) {
                std::snprintf(maskOut, len, "%s", mask);
            }
            ret = 0;

            static char s_lastLogged[128] = {};
            char curTag[128]{};
            std::snprintf(curTag, sizeof(curTag), "%s=%s", ifName, ip);
            if (std::strcmp(s_lastLogged, curTag) != 0) {
                std::snprintf(s_lastLogged, sizeof(s_lastLogged), "%s", curTag);
                char msg[256]{};
                std::snprintf(msg, sizeof(msg),
                    "softbus-lan-ip: GetNetworkIpByIfName(%s) -> %s (%s)",
                    ifName, ip, chosen->Description);
                LogMsg(msg);
            }
        }
    }

    HeapFree(GetProcessHeap(), 0, buf);
    return ret;
}

// IAT patching helper (safe, read-only check before VirtualProtect, works on x64 PE modules).
inline bool PatchModuleIat(HMODULE mod, const char* targetDll, const char* targetFunc,
                           void* hookFn, void** outOrig) {
    if (!mod || !targetDll || !targetFunc || !hookFn) return false;
    auto* base = reinterpret_cast<uint8_t*>(mod);
    auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return false;
    auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return false;
    const auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress || !dir.Size) return false;

    auto* desc = reinterpret_cast<const IMAGE_IMPORT_DESCRIPTOR*>(base + dir.VirtualAddress);
    for (; desc->Name; ++desc) {
        const char* dllName = reinterpret_cast<const char*>(base + desc->Name);
        if (_stricmp(dllName, targetDll) != 0) continue;

        auto* origThunk = reinterpret_cast<const IMAGE_THUNK_DATA64*>(
            base + (desc->OriginalFirstThunk ? desc->OriginalFirstThunk : desc->FirstThunk));
        auto* iatThunk = reinterpret_cast<IMAGE_THUNK_DATA64*>(base + desc->FirstThunk);

        for (; origThunk->u1.AddressOfData; ++origThunk, ++iatThunk) {
            if (IMAGE_SNAP_BY_ORDINAL64(origThunk->u1.Ordinal)) continue;
            auto* ibn = reinterpret_cast<const IMAGE_IMPORT_BY_NAME*>(base + origThunk->u1.AddressOfData);
            if (std::strcmp(reinterpret_cast<const char*>(ibn->Name), targetFunc) != 0) continue;

            void* cur = reinterpret_cast<void*>(iatThunk->u1.Function);
            if (cur == hookFn) return true;
            if (outOrig && !*outOrig) *outOrig = cur;

            DWORD oldProt = 0;
            if (!VirtualProtect(&iatThunk->u1.Function, sizeof(void*), PAGE_READWRITE, &oldProt)) {
                return false;
            }
            iatThunk->u1.Function = reinterpret_cast<ULONGLONG>(hookFn);
            DWORD dummy = 0;
            VirtualProtect(&iatThunk->u1.Function, sizeof(void*), oldProt, &dummy);
            return true;
        }
    }
    return false;
}

inline ULONG WINAPI HookedGetAdaptersInfo(PIP_ADAPTER_INFO info, PULONG sizePtr) {
    GetAdaptersInfoFn realFn = GetRealGetAdaptersInfo();
    if (!realFn) return ERROR_PROC_NOT_FOUND;
    const ULONG rc = realFn(info, sizePtr);
    if (rc == ERROR_SUCCESS && info && !IsDisabledByFlag()) {
        const SanitizeStats st = SanitizeAdapterInfoList(info);
        static bool s_loggedOnce = false;
        if (!s_loggedOnce && (st.filteredVpn > 0 || st.normalizedWfd > 0)) {
            s_loggedOnce = true;
            char msg[192]{};
            std::snprintf(msg, sizeof(msg),
                "net-guard GetAdaptersInfo: filteredVpn=%d normalizedWfd=%d kept=%d",
                st.filteredVpn, st.normalizedWfd, st.kept);
            LogMsg(msg);
        }
    }
    return rc;
}

inline ULONG WINAPI HookedGetAdaptersAddresses(
    ULONG family, ULONG flags, PVOID reserved,
    PIP_ADAPTER_ADDRESSES addrs, PULONG sizePtr) {
    GetAdaptersAddressesFn realFn = GetRealGetAdaptersAddresses();
    if (!realFn) return ERROR_PROC_NOT_FOUND;
    const ULONG rc = realFn(family, flags, reserved, addrs, sizePtr);
    if (rc == ERROR_SUCCESS && addrs && !IsDisabledByFlag()) {
        const SanitizeStats st = SanitizeAdapterAddressesList(addrs);
        static bool s_loggedOnce = false;
        if (!s_loggedOnce && st.filteredVpn > 0) {
            s_loggedOnce = true;
            char msg[192]{};
            std::snprintf(msg, sizeof(msg),
                "net-guard GetAdaptersAddresses: filteredVpn=%d kept=%d",
                st.filteredVpn, st.kept);
            LogMsg(msg);
        }
    }
    return rc;
}

inline bool HasUsablePhysicalLanIpv4() {
    char ip[64]{};
    return ResolveRealLanIpByIfName("wlan0", ip, nullptr, sizeof(ip)) == 0 ||
           ResolveRealLanIpByIfName("eth0", ip, nullptr, sizeof(ip)) == 0;
}

inline int32_t __cdecl HookedGetNetworkIpByIfName(
    const char* ifName, char* ip, char* netmask, uint32_t len) {
    if (!IsDisabledByFlag() && !IsLanIpHookDisabled()) {
        const int32_t r = ResolveRealLanIpByIfName(ifName, ip, netmask, len);
        if (r == 0) return 0;
    }
    if (g_origGetNetworkIpByIfName) {
        return g_origGetNetworkIpByIfName(ifName, ip, netmask, len);
    }
    return -1;
}

// Wired-only desktop / Wi-Fi-OFF SoftBus LAN gate bypass:
// Always calls real libwifi_sdk!IsWifiActive() first (zero impact when Wi-Fi is ON).
// Only when real Wi-Fi is OFF/absent AND a real physical Ethernet/USB-NCM LAN IPv4 is UP,
// reports active=1 so DSoftBus does not abort LAN/ETH session setup on wired desktops!
inline int32_t __cdecl HookedIsWifiActive() {
    int32_t realRc = g_origIsWifiActive ? g_origIsWifiActive() : 0;
    if (realRc == 1) return 1;
    if (!IsDisabledByFlag() && !IsLanIpHookDisabled() && HasUsablePhysicalLanIpv4()) {
        static bool s_logged = false;
        if (!s_logged) {
            s_logged = true;
            LogMsg("softbus-lan-wifi: libwifi_sdk!IsWifiActive virtualized 0->1 via active physical LAN");
        }
        return 1;
    }
    return realRc;
}

// Wired-only desktop / Wi-Fi-OFF SynergyService gate bypass:
// Calls real HiConnectivitySDK!Hid2dApi::Hid2dIsWifiActive(bool*) first.
// Only when real Wi-Fi is OFF/failed AND a real physical Ethernet/USB-NCM LAN IPv4 is UP,
// sets *outActive=true and returns 0 (WIFI_SUCCESS) so PreCheckWifiStatus does not block LAN!
inline int32_t __cdecl HookedHid2dIsWifiActive(bool* outActive) {
    int32_t realRc = g_origHid2dIsWifiActive ? g_origHid2dIsWifiActive(outActive) : -1;
    if (realRc == 0 && outActive && *outActive) return 0;
    if (!IsDisabledByFlag() && !IsLanIpHookDisabled() && outActive && HasUsablePhysicalLanIpv4()) {
        *outActive = true;
        static bool s_logged = false;
        if (!s_logged) {
            s_logged = true;
            LogMsg("softbus-lan-wifi: Hid2dApi::Hid2dIsWifiActive virtualized -> true via active physical LAN");
        }
        return 0;
    }
    return realRc;
}

// Pure-native SoftBus LAN-First experimental hook for libhosdmsdp.dll!OpenSession.
// Default (when lan-first.flag is absent): pure pass-through (zero behavior change).
// When C:\ProgramData\HwPcMod\net-guard\lan-first.flag exists: reorders DMSDP's
// linkType list [P2P(3), WLAN_5G(1), WLAN_2G(2)] -> [WLAN_5G(1), WLAN_2G(2), P2P(3)]
// so SoftBus prefers same-router LAN TCP/UDP before falling back to Wi-Fi Direct P2P.
inline int32_t __cdecl HookedDmsdpOpenSession(
    const char* mySessionName,
    const char* peerSessionName,
    const char* peerNetworkId,
    const char* groupId,
    const HwSoftBusSessionAttr* attr) {
    if (!g_origDmsdpOpenSession) return -1;
    if (!IsDisabledByFlag() && IsLanFirstEnabled() && attr &&
        attr->linkTypeNum >= 1 && attr->linkTypeNum <= 4) {
        HwSoftBusSessionAttr mod = *attr;
        bool hasP2p = false;
        for (int32_t i = 0; i < mod.linkTypeNum && i < 4; ++i) {
            if (mod.linkType[i] == 3) hasP2p = true;
        }
        if (hasP2p) {
            mod.linkTypeNum = 3;
            mod.linkType[0] = 1;  // LINK_TYPE_WIFI_WLAN_5G
            mod.linkType[1] = 2;  // LINK_TYPE_WIFI_WLAN_2G
            mod.linkType[2] = 3;  // LINK_TYPE_WIFI_P2P (fallback)
            mod.linkType[3] = 0;
            const int32_t rc = g_origDmsdpOpenSession(
                mySessionName, peerSessionName, peerNetworkId, groupId, &mod);
            char msg[256]{};
            std::snprintf(msg, sizeof(msg),
                "softbus-lan-first: DMSDP OpenSession(%s) dataType=%d [WLAN_5G,WLAN_2G,P2P] -> rc=%d",
                mySessionName ? mySessionName : "?", mod.dataType, rc);
            LogMsg(msg);
            return rc;
        }
    }
    return g_origDmsdpOpenSession(mySessionName, peerSessionName, peerNetworkId, groupId, attr);
}

inline void HookNetworkModule(HMODULE mod, const wchar_t* baseName, bool enableLanIpHook) {
    if (!mod || !baseName || IsDisabledByFlag()) return;

    const bool isNstackUtil   = (_wcsicmp(baseName, L"libnstackx_util.dll") == 0 ||
                                 _wcsicmp(baseName, L"nstackx_util.dll") == 0);
    const bool isNstackCong   = (_wcsicmp(baseName, L"libnstackx_congestion.dll") == 0 ||
                                 _wcsicmp(baseName, L"nstackx_congestion.dll") == 0);
    const bool isSynergy      = (_wcsicmp(baseName, L"SynergyService.dll") == 0);
    const bool isOneHop       = (_wcsicmp(baseName, L"nfonehop.dll") == 0);
    const bool isHiConn       = (_wcsicmp(baseName, L"HiConnectivityService.exe") == 0 ||
                                 _wcsicmp(baseName, L"HiConnectivitySDK.dll") == 0);
    const bool isSoftbusSrv   = (_wcsicmp(baseName, L"libsoftbus_server.dll") == 0);
    const bool isCollabNetMod = (_wcsicmp(baseName, L"HwMirror.exe") == 0 ||
                                 _wcsicmp(baseName, L"HwExScreen.exe") == 0 ||
                                 _wcsicmp(baseName, L"HwshareUI.exe") == 0 ||
                                 _wcsicmp(baseName, L"PCManager.exe") == 0 ||
                                 _wcsicmp(baseName, L"SoftBus.dll") == 0 ||
                                 _wcsicmp(baseName, L"libsoftbus_client.dll") == 0 ||
                                 _wcsicmp(baseName, L"libsoftbus_adapter.dll") == 0 ||
                                 _wcsicmp(baseName, L"libCastEngine.dll") == 0 ||
                                 _wcsicmp(baseName, L"libhosdmsdp.dll") == 0 ||
                                 _wcsicmp(baseName, L"libdmsdp.dll") == 0 ||
                                 _wcsicmp(baseName, L"SynergyUtil.dll") == 0);

    if (isNstackUtil || isSynergy || isOneHop || isHiConn || isCollabNetMod) {
        if (PatchModuleIat(mod, "IPHLPAPI.DLL", "GetAdaptersInfo",
                           reinterpret_cast<void*>(&HookedGetAdaptersInfo),
                           reinterpret_cast<void**>(&g_origGetAdaptersInfo))) {
            char msg[192]{};
            std::snprintf(msg, sizeof(msg), "net-guard: hooked GetAdaptersInfo in %ls", baseName);
            LogMsg(msg);
        }
    }
    if (isNstackCong || isOneHop || isCollabNetMod || isHiConn) {
        if (PatchModuleIat(mod, "IPHLPAPI.DLL", "GetAdaptersAddresses",
                           reinterpret_cast<void*>(&HookedGetAdaptersAddresses),
                           reinterpret_cast<void**>(&g_origGetAdaptersAddresses))) {
            char msg[192]{};
            std::snprintf(msg, sizeof(msg), "net-guard: hooked GetAdaptersAddresses in %ls", baseName);
            LogMsg(msg);
        }
    }
    if (isSynergy && !IsLanIpHookDisabled()) {
        if (PatchModuleIat(mod, "HiConnectivitySDK.dll",
                           "?Hid2dIsWifiActive@Hid2dApi@@SA?AW4WifiErrorCode@@PEA_N@Z",
                           reinterpret_cast<void*>(&HookedHid2dIsWifiActive),
                           reinterpret_cast<void**>(&g_origHid2dIsWifiActive))) {
            LogMsg("net-guard: hooked SynergyService!Hid2dIsWifiActive -> LAN-aware fallback");
        }
    }
    if (enableLanIpHook && isSoftbusSrv && !IsLanIpHookDisabled()) {
        if (PatchModuleIat(mod, "libsoftbus_adapter.dll", "GetNetworkIpByIfName",
                           reinterpret_cast<void*>(&HookedGetNetworkIpByIfName),
                           reinterpret_cast<void**>(&g_origGetNetworkIpByIfName))) {
            LogMsg("net-guard: hooked libsoftbus_server!GetNetworkIpByIfName -> real physical LAN IPv4 resolver");
        }
        if (PatchModuleIat(mod, "libwifi_sdk.dll", "IsWifiActive",
                           reinterpret_cast<void*>(&HookedIsWifiActive),
                           reinterpret_cast<void**>(&g_origIsWifiActive))) {
            LogMsg("net-guard: hooked libsoftbus_server!IsWifiActive -> LAN-aware fallback");
        }
    }
    if (_wcsicmp(baseName, L"libhosdmsdp.dll") == 0) {
        if (PatchModuleIat(mod, "libsoftbus_client.dll", "OpenSession",
                           reinterpret_cast<void*>(&HookedDmsdpOpenSession),
                           reinterpret_cast<void**>(&g_origDmsdpOpenSession))) {
            LogMsg(IsLanFirstEnabled()
                ? "net-guard: hooked libhosdmsdp!OpenSession (LAN-First ACTIVE via lan-first.flag)"
                : "net-guard: hooked libhosdmsdp!OpenSession (passthrough; set lan-first.flag to enable LAN-First)");
        }
    }
}

}  // namespace hw_netguard
