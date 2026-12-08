#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <iphlpapi.h>
#include <cstdio>
#include <cstring>
#include <vector>
#include "normalize.h"
#include "intel_ble_fallback.h"

using namespace hwpcmod_p2p;

static IP_ADAPTER_INFO MakeAdapter(
    const char* desc, DWORD type, const char* ip,
    BYTE m0, BYTE m1, BYTE m2, BYTE m3, BYTE m4, BYTE m5, DWORD idx)
{
    IP_ADAPTER_INFO a{};
    strncpy_s(a.Description, desc, _TRUNCATE);
    a.Type = type;
    a.AddressLength = 6;
    a.Address[0] = m0; a.Address[1] = m1; a.Address[2] = m2;
    a.Address[3] = m3; a.Address[4] = m4; a.Address[5] = m5;
    a.Index = idx;
    strncpy_s(a.IpAddressList.IpAddress.String, ip, _TRUNCATE);
    return a;
}

static void Link(std::vector<IP_ADAPTER_INFO>& v) {
    for (size_t i = 0; i < v.size(); ++i) {
        v[i].Next = (i + 1 < v.size()) ? &v[i + 1] : nullptr;
    }
}

static int g_failures = 0;
#define EXPECT(cond, msg) do { \
    if (!(cond)) { printf("FAIL: %s\n", msg); ++g_failures; } \
    else { printf("PASS: %s\n", msg); } \
} while (0)

int main() {
    // 1. Intel BE200 active SoftAP (WLAN + WLAN 5 with 192.168.137.1 + aTrust + Radmin)
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("Sangfor aTrust VNIC", MIB_IF_TYPE_ETHERNET, "192.168.137.1", 0x00,0x53,0x00,0x00,0x00,0x11, 22),
            MakeAdapter("Intel(R) Wi-Fi 7 BE200 320MHz", 71, "192.168.1.100", 0x00,0x53,0x01,0x00,0x00,0x01, 7),
            MakeAdapter("Intel(R) Wi-Fi 7 BE200 320MHz", 71, "192.168.137.1", 0x02,0x53,0x01,0x00,0x00,0x01, 14),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNormalizedByIp, "BE200 active SoftAP matched by IP");
        EXPECT(strcmp(v[0].Description, "Sangfor aTrust VNIC") == 0, "BE200 aTrust VPN (Type!=71) untouched");
        EXPECT(strcmp(v[1].Description, "Intel(R) Wi-Fi 7 BE200 320MHz") == 0, "BE200 STA adapter untouched");
        EXPECT(strcmp(v[2].Description, kMsWfdNormalized) == 0, "BE200 WFD GO adapter normalized");
    }

    // 2. Qualcomm FastConnect 6900 (2.0.0.1229 renamed INF!)
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("Qualcomm FastConnect 6900 Wi-Fi 6E Dual Band Simultaneous (DBS) WiFiCx Network Adapter", 71, "10.0.0.5", 0x00,0x53,0x02,0x00,0x00,0x01, 4),
            MakeAdapter("Qualcomm FastConnect 6900 Wi-Fi 6E Dual Band Simultaneous (DBS) WiFiCx Network Adapter #3", 71, "192.168.137.1", 0x02,0x53,0x02,0x00,0x00,0x01, 9),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNormalizedByIp, "Qualcomm FC6900 2.0.0.1229 matched by IP");
        EXPECT(strcmp(v[1].Description, kMsWfdNormalized) == 0, "Qualcomm FC6900 WFD GO normalized");
        EXPECT(strcmp(v[0].Description, kMsWfdNormalized) != 0, "Qualcomm FC6900 STA untouched");
    }

    // 3. MediaTek Wi-Fi 7 MT7925 (active SoftAP)
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("MediaTek Wi-Fi 7 MT7925 Wireless LAN Card", 71, "192.168.50.10", 0x00,0x53,0x03,0x00,0x00,0x01, 19),
            MakeAdapter("MediaTek Wi-Fi 7 MT7925 Wireless LAN Card #3", 71, "192.168.137.1", 0x02,0x53,0x03,0x00,0x00,0x02, 8),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNormalizedByIp, "MediaTek MT7925 matched by IP");
        EXPECT(strcmp(v[1].Description, kMsWfdNormalized) == 0, "MediaTek MT7925 WFD GO normalized");
    }

    // 4. Pre-IP fallback on Intel BE213 (IsSupportVirtualAdapter before SoftAP starts)
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("Intel(R) Wi-Fi 7 BE213 160MHz", 71, "192.168.1.50", 0x00,0x53,0x04,0x00,0x00,0x01, 5),
            MakeAdapter("Intel(R) Wi-Fi 7 BE213 160MHz", 71, "169.254.12.34", 0x02,0x53,0x04,0x00,0x00,0x01, 12),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNormalizedByLaa, "BE213 pre-IP fallback matched LAA virtual port");
        EXPECT(strcmp(v[0].Description, "Intel(R) Wi-Fi 7 BE213 160MHz") == 0, "BE213 STA untouched in pre-IP fallback");
        EXPECT(strcmp(v[1].Description, kMsWfdNormalized) == 0, "BE213 virtual port normalized in pre-IP fallback");
    }

    // 5. Native Intel AX210 / Realtek 8852BE/CE (has MS WFD) -> UNTOUCHED
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("Intel(R) Wi-Fi 6E AX210 160MHz", 71, "10.13.221.41", 0x00,0x53,0x05,0x00,0x00,0x01, 4),
            MakeAdapter("Microsoft Wi-Fi Direct Virtual Adapter #4", 71, "192.168.137.1", 0x02,0x53,0x05,0x00,0x00,0x01, 3),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNativePresent, "Native AX210/Realtek with MS WFD untouched");
        EXPECT(strcmp(v[1].Description, "Microsoft Wi-Fi Direct Virtual Adapter #4") == 0, "Native MS WFD description preserved");
    }

    // 6. Legacy Qualcomm WCN685x (2.0.0.1086) -> UNTOUCHED
    {
        std::vector<IP_ADAPTER_INFO> v = {
            MakeAdapter("Qualcomm WCN685x Wi-Fi 6E Dual Band Simultaneous (DBS) WiFiCx Network Adapter", 71, "192.168.1.2", 0x00,0x53,0x06,0x00,0x00,0x01, 4),
            MakeAdapter("Qualcomm WCN685x Wi-Fi 6E Dual Band Simultaneous (DBS) WiFiCx Network Adapter #3", 71, "192.168.137.1", 0x02,0x53,0x06,0x00,0x00,0x01, 9),
        };
        Link(v);
        auto r = NormalizeAdaptersList(v.data(), "192.168.137.1");
        EXPECT(r.action == NormalizeAction::kNativePresent, "Legacy Qualcomm WCN685x untouched");
    }

    // 7. Verify LoadLibrary + ordinal 68..77 export forwarding via RealtekWiFi_orig.dll in same dir
    {
        HMODULE h = LoadLibraryW(L"RealtekWiFi.dll");
        EXPECT(h != nullptr, "LoadLibrary(RealtekWiFi.dll) succeeded");
        if (h) {
            bool allOk = true;
            for (WORD ord = 68; ord <= 77; ++ord) {
                FARPROC fp = GetProcAddress(h, MAKEINTRESOURCEA(ord));
                if (!fp) {
                    printf("FAIL: ordinal %u unresolved (err=%lu)\n", ord, GetLastError());
                    allOk = false;
                }
            }
            EXPECT(allOk, "All HiConnectivityService imported ordinals 68..77 resolved via RealtekWiFi_orig.dll");
            FreeLibrary(h);
        }
    }

    // 8. Intel BLE Auto-Fallback: Native-First Transparency (AX201/AX210 native returns 0 -> fallback stays OFF)
    {
        struct MockIntelAdvObj {
            void* vtbl;
            uint8_t pad[0x200];
            uint8_t instanceId;
        };
        static int nativeSendRet = 0;
        static int nativeSendCalls = 0;
        static int nativeStopCalls = 0;

        auto mockSend = [](void*, const hwpcmod_intel_ble::HwBleAdvParam*) -> int {
            ++nativeSendCalls;
            return nativeSendRet;
        };
        auto mockStop = [](void*) -> int {
            ++nativeStopCalls;
            return 0;
        };
        auto testLog = [](const char* m) { printf("  [ble-log] %s\n", m); };

        hwpcmod_intel_ble::g_bleLogFn = testLog;
        hwpcmod_intel_ble::g_origIntelSendAdv = mockSend;
        hwpcmod_intel_ble::g_origIntelStopAdv = mockStop;
        hwpcmod_intel_ble::g_origIntelForceStopAdv = mockStop;
        hwpcmod_intel_ble::g_fallbackActive.store(false);
        hwpcmod_intel_ble::g_firstFallbackLogged.store(false);

        MockIntelAdvObj obj{};
        obj.instanceId = 5;
        const uint8_t hiplayAdv[] = {
            0x02, 0x01, 0x06,
            0x03, 0x03, 0xEE, 0xFD,
            0x0D, 0xFF, 0x7D, 0x02, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A
        };
        const uint8_t scanRsp[] = { 0x05, 0x09, 'M', 'A', 'T', 'E' };
        hwpcmod_intel_ble::HwBleAdvParam p{};
        p.advData = hiplayAdv;
        p.advLen = sizeof(hiplayAdv);
        p.scanRspData = scanRsp;
        p.scanRspLen = sizeof(scanRsp);

        nativeSendRet = 0;
        int rcNative = hwpcmod_intel_ble::HookedIntelSendAdv(&obj, &p);
        EXPECT(rcNative == 0 && !hwpcmod_intel_ble::g_fallbackActive.load() && nativeSendCalls == 1,
               "Intel native-first: working AX201/AX210 returns 0 and never triggers WinRT fallback");

        // 9. Failing Intel (AC 3165 err=1 / BE211 errCode=1238) -> seamless LIVE WinRT BLE fallback!
        nativeSendRet = 1238;
        int rcFallback1 = hwpcmod_intel_ble::HookedIntelSendAdv(&obj, &p);
        EXPECT(rcFallback1 == 0 && hwpcmod_intel_ble::g_fallbackActive.load(),
               "Intel failing HCI (1238/1) seamlessly falls back to LIVE WinRT BLE publisher");

        // Huawei Share 3 concurrent adv handles on fallback (ServiceData 0x16 0xFDEE)
        const uint8_t shareAdv1[] = { 0x02, 0x01, 0x06, 0x0B, 0x16, 0xEE, 0xFD, 0x0E, 0x50, 0x11, 0x22, 0x33, 0x44, 0xA6, 0xC9 };
        const uint8_t shareAdv2[] = { 0x02, 0x01, 0x06, 0x0B, 0x16, 0xEE, 0xFD, 0x0F, 0x48, 0x55, 0x66, 0x77, 0x88, 0x4B, 0x43 };
        const uint8_t shareAdv3[] = { 0x02, 0x01, 0x06, 0x0B, 0x16, 0xEE, 0xFD, 0x1E, 0xF4, 0x99, 0xAA, 0xBB, 0xCC, 0xBB, 0xF5 };
        MockIntelAdvObj o1{}, o2{}, o3{};
        o1.instanceId = 1; o2.instanceId = 2; o3.instanceId = 3;
        hwpcmod_intel_ble::HwBleAdvParam p1{shareAdv1, sizeof(shareAdv1)}, p2{shareAdv2, sizeof(shareAdv2)}, p3{shareAdv3, sizeof(shareAdv3)};
        int rs1 = hwpcmod_intel_ble::HookedIntelSendAdv(&o1, &p1);
        int rs2 = hwpcmod_intel_ble::HookedIntelSendAdv(&o2, &p2);
        int rs3 = hwpcmod_intel_ble::HookedIntelSendAdv(&o3, &p3);
        EXPECT(rs1 == 0 && rs2 == 0 && rs3 == 0, "Intel WinRT fallback publishes 3 concurrent Huawei Share advs");
        Sleep(100);
        int st1 = hwpcmod_intel_ble::HookedIntelStopAdv(&o1);
        int st2 = hwpcmod_intel_ble::HookedIntelStopAdv(&o2);
        int st3 = hwpcmod_intel_ble::HookedIntelForceStopAdv(&o3);
        int st5 = hwpcmod_intel_ble::HookedIntelStopAdv(&obj);
        EXPECT(st1 == 0 && st2 == 0 && st3 == 0 && st5 == 0, "Intel WinRT fallback Stop/ForceStop cleans up all handles");
    }

    printf("\nSummary: failures=%d\n", g_failures);
    return g_failures == 0 ? 0 : 1;
}
