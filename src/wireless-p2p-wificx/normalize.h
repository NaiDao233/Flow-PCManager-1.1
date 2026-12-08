#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <iphlpapi.h>
#include <cstring>
#include <cstdio>

namespace hwpcmod_p2p {

static constexpr DWORD kIfTypeIeee80211 = 71;
static constexpr const char* kMsWfdPrefix = "Microsoft Wi-Fi Direct Virtual Adapter";
static constexpr const char* kMsWfdNormalized = "Microsoft Wi-Fi Direct Virtual Adapter #9";
static constexpr const char* kLegacyQualcommWcn =
    "Qualcomm WCN685x Wi-Fi 6E Dual Band Simultaneous (DBS) WiFiCx Network Adapter #";

enum class NormalizeAction {
    kNone,
    kNativePresent,
    kNormalizedByIp,
    kNormalizedByLaa
};

struct NormalizeResult {
    NormalizeAction action = NormalizeAction::kNone;
    char origDesc[132] = {};
    char matchedIp[32] = {};
    BYTE mac[8] = {};
    UINT macLen = 0;
    DWORD ifIndex = 0;
};

inline bool AdapterHasIp(const IP_ADAPTER_INFO* p, const char* targetIp) {
    if (!p || !targetIp || !targetIp[0] || strcmp(targetIp, "0.0.0.0") == 0) {
        return false;
    }
    for (const IP_ADDR_STRING* ip = &p->IpAddressList; ip != nullptr; ip = ip->Next) {
        if (strcmp(ip->IpAddress.String, targetIp) == 0) {
            return true;
        }
    }
    return false;
}

inline bool AdapterHasNonRoutedIpOnly(const IP_ADAPTER_INFO* p) {
    if (!p) return true;
    for (const IP_ADDR_STRING* ip = &p->IpAddressList; ip != nullptr; ip = ip->Next) {
        const char* s = ip->IpAddress.String;
        if (!s || !s[0] || strcmp(s, "0.0.0.0") == 0) continue;
        if (strncmp(s, "169.254.", 8) == 0) continue;
        return false;
    }
    return true;
}

inline bool IsLocallyAdministeredMac(const IP_ADAPTER_INFO* p) {
    return p && p->AddressLength >= 6 && ((p->Address[0] & 0x02) != 0);
}

inline bool HasSameBaseDescriptionPeer(const IP_ADAPTER_INFO* head, const IP_ADAPTER_INFO* self) {
    if (!head || !self) return false;
    for (const IP_ADAPTER_INFO* p = head; p != nullptr; p = p->Next) {
        if (p == self || p->Type != kIfTypeIeee80211) continue;
        // Compare prefix before any " #" suffix
        const char* a = self->Description;
        const char* b = p->Description;
        const char* ha = strstr(a, " #");
        const char* hb = strstr(b, " #");
        size_t la = ha ? static_cast<size_t>(ha - a) : strlen(a);
        size_t lb = hb ? static_cast<size_t>(hb - b) : strlen(b);
        if (la > 0 && la == lb && strncmp(a, b, la) == 0) {
            return true;
        }
    }
    return false;
}

inline void ApplyRewrite(IP_ADAPTER_INFO* p, NormalizeAction act, const char* ipStr, NormalizeResult* out) {
    if (out) {
        out->action = act;
        strncpy_s(out->origDesc, sizeof(out->origDesc), p->Description, _TRUNCATE);
        strncpy_s(out->matchedIp, sizeof(out->matchedIp), ipStr ? ipStr : "", _TRUNCATE);
        out->macLen = (p->AddressLength <= sizeof(out->mac)) ? p->AddressLength : sizeof(out->mac);
        if (out->macLen > 0) memcpy(out->mac, p->Address, out->macLen);
        out->ifIndex = p->Index;
    }
    strncpy_s(p->Description, sizeof(p->Description), kMsWfdNormalized, _TRUNCATE);
}

inline NormalizeResult NormalizeAdaptersList(
    PIP_ADAPTER_INFO head,
    const char* localSoftapIp,
    const BYTE* softApIdMac = nullptr,
    bool hasSoftApIdMac = false)
{
    NormalizeResult res;
    if (!head) return res;

    // Guard 1: If a native Microsoft WFD adapter or hardcoded legacy Qualcomm WCN685x adapter
    // is already present, stay completely transparent.
    for (PIP_ADAPTER_INFO p = head; p != nullptr; p = p->Next) {
        if (strstr(p->Description, kMsWfdPrefix) != nullptr ||
            strstr(p->Description, kLegacyQualcommWcn) != nullptr) {
            res.action = NormalizeAction::kNativePresent;
            return res;
        }
    }

    const char* effectiveIp = (localSoftapIp && localSoftapIp[0] && strcmp(localSoftapIp, "0.0.0.0") != 0)
        ? localSoftapIp
        : "192.168.137.1";

    // Pass 2A (Primary, vendor-agnostic): Match the active IEEE 802.11 adapter carrying the
    // Windows WlanSvc EapolKeyIpAddress (typically 192.168.137.1).
    for (PIP_ADAPTER_INFO p = head; p != nullptr; p = p->Next) {
        if (p->Type != kIfTypeIeee80211) continue;
        if (AdapterHasIp(p, effectiveIp)) {
            ApplyRewrite(p, NormalizeAction::kNormalizedByIp, effectiveIp, &res);
            return res;
        }
    }

    // Pass 2B (Pre-IP fallback for IsSupportVirtualAdapter / early checks):
    // Find a WiFiCx virtual port (IEEE 802.11 + locally administered MAC + peer STA Wi-Fi adapter).
    bool hasPrimaryNonLaaWifi = false;
    for (PIP_ADAPTER_INFO p = head; p != nullptr; p = p->Next) {
        if (p->Type == kIfTypeIeee80211 && p->AddressLength >= 6 && ((p->Address[0] & 0x02) == 0)) {
            hasPrimaryNonLaaWifi = true;
            break;
        }
    }

    PIP_ADAPTER_INFO bestCandidate = nullptr;
    for (PIP_ADAPTER_INFO p = head; p != nullptr; p = p->Next) {
        if (p->Type != kIfTypeIeee80211) continue;
        if (!IsLocallyAdministeredMac(p)) continue;
        if (!hasPrimaryNonLaaWifi && !HasSameBaseDescriptionPeer(head, p)) continue;
        if (!AdapterHasNonRoutedIpOnly(p)) continue;

        if (hasSoftApIdMac && softApIdMac && p->AddressLength >= 6 &&
            memcmp(p->Address, softApIdMac, 6) == 0) {
            bestCandidate = p;
            break;
        }
        if (!bestCandidate) {
            bestCandidate = p;
        }
    }

    // Pass 2C: If an LAA WiFiCx virtual port already has softApIdMac or a 192.168.137./192.168.173.
    // SoftAP subnet IP (e.g., LocalAddress differed or was updated late), normalize it too.
    if (!bestCandidate) {
        for (PIP_ADAPTER_INFO p = head; p != nullptr; p = p->Next) {
            if (p->Type != kIfTypeIeee80211) continue;
            if (!IsLocallyAdministeredMac(p)) continue;
            if (!hasPrimaryNonLaaWifi && !HasSameBaseDescriptionPeer(head, p)) continue;
            const bool macMatch = (hasSoftApIdMac && softApIdMac && p->AddressLength >= 6 &&
                                   memcmp(p->Address, softApIdMac, 6) == 0);
            const char* ip = p->IpAddressList.IpAddress.String;
            const bool softApSubnet = (ip && (strncmp(ip, "192.168.137.", 12) == 0 ||
                                              strncmp(ip, "192.168.173.", 12) == 0));
            if (macMatch || softApSubnet) {
                bestCandidate = p;
                if (macMatch) break;
            }
        }
    }

    if (bestCandidate) {
        ApplyRewrite(bestCandidate, NormalizeAction::kNormalizedByLaa,
                     bestCandidate->IpAddressList.IpAddress.String, &res);
    }
    return res;
}

} // namespace hwpcmod_p2p
