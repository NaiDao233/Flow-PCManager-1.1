#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <set>

namespace hwpcmod_bth_hci {

using LogFn = void (*)(const char* msg);

// Writes or clears C:\ProgramData\HwPcMod\share-channel\runtime-ble-fallback.flag
// strictly based on empirical runtime BLE HCI results (zero hardware model whitelist).
inline void UpdateRuntimeBleFallbackFlag(bool fallbackNeeded, const char* reason, LogFn logFn = nullptr) {
    // -1 = unknown/uninitialized, 0 = native ok (flag absent), 1 = fallback needed (flag present)
    static std::atomic<int> s_lastState{-1};
    const int desired = fallbackNeeded ? 1 : 0;
    if (s_lastState.exchange(desired, std::memory_order_acq_rel) == desired) {
        return;
    }

    constexpr const wchar_t* kFlagDir1 = L"C:\\ProgramData\\HwPcMod";
    constexpr const wchar_t* kFlagDir2 = L"C:\\ProgramData\\HwPcMod\\share-channel";
    constexpr const wchar_t* kFlagPath = L"C:\\ProgramData\\HwPcMod\\share-channel\\runtime-ble-fallback.flag";

    if (!fallbackNeeded) {
        DeleteFileW(kFlagPath);
        if (logFn) {
            char msg[192];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "share-channel: native BLE HCI OK (%s); cleared runtime-ble-fallback.flag",
                        reason ? reason : "ok");
            logFn(msg);
        }
        return;
    }

    CreateDirectoryW(kFlagDir1, nullptr);
    CreateDirectoryW(kFlagDir2, nullptr);
    HANDLE h = CreateFileW(kFlagPath, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h != INVALID_HANDLE_VALUE) {
        SYSTEMTIME st{};
        GetLocalTime(&st);
        char body[256];
        int n = _snprintf_s(body, sizeof(body), _TRUNCATE,
                            "fallback=1\r\nreason=%s\r\ntime=%04u-%02u-%02u %02u:%02u:%02u\r\n",
                            reason ? reason : "winrt_fallback",
                            st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond);
        if (n > 0) {
            DWORD written = 0;
            WriteFile(h, body, static_cast<DWORD>(n), &written, nullptr);
        }
        CloseHandle(h);
    }
    if (logFn) {
        char msg[224];
        _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                    "share-channel: native BLE HCI unavailable (%s); wrote runtime-ble-fallback.flag",
                    reason ? reason : "winrt_fallback");
        logFn(msg);
    }
}

// Standard Windows IOCTL_BTH_HCI_VENDOR_COMMAND = 0x00410050
// Verified against Windows SDK <bthioctl.h> & HiConnectivityService.exe 0x14007CA10..0x14007CF9F.
constexpr DWORD kIoctlBthHciVendorCommand = 0x00410050u;
constexpr uint16_t kOpcodeGoogleMultiAdv = 0xFD54u;

#pragma pack(push, 1)
struct BthFindRadioParamsLite {
    DWORD dwSize;
};

struct BthRadioInfoLite {
    DWORD dwSize;
    uint64_t address;
    wchar_t szName[248];
    ULONG ulClassofDevice;
    USHORT lmpSubversion;
    USHORT manufacturer;
};

struct BthVendorCmdHdr {
    ULONG    manufacturerId;
    UCHAR    lmpVersion;
    BOOLEAN  matchAnySinglePattern;
    USHORT   opCode;
    UCHAR    totalParameterLength;
};
#pragma pack(pop)

static_assert(sizeof(BthVendorCmdHdr) == 9, "BthVendorCmdHdr must be 9 bytes");

using FindFirstRadioFn = HANDLE (WINAPI*)(const BthFindRadioParamsLite*, HANDLE*);
using FindRadioCloseFn = BOOL (WINAPI*)(HANDLE);
using GetRadioInfoFn   = DWORD (WINAPI*)(HANDLE, BthRadioInfoLite*);

class BthMultiAdvFd54 {
public:
    static BthMultiAdvFd54& Instance() {
        static BthMultiAdvFd54 inst;
        return inst;
    }

    // Attempts to publish full AdvData + ScanResponse via standard Windows
    // IOCTL_BTH_HCI_VENDOR_COMMAND (0x410050) + Google LE_Multi_Advt (0xFD54).
    // Returns false immediately (and latches unsupported_) if radio/driver does not support 0xFD54.
    bool Publish(uint8_t rawInstanceId,
                 const uint8_t* advData, size_t advLen,
                 const uint8_t* scanRspData, size_t scanRspLen,
                 uint32_t minIntervalMs, uint32_t maxIntervalMs,
                 LogFn logFn) {
        if (!advData || advLen == 0 || advLen > 31) return false;
        if (scanRspData && scanRspLen > 31) scanRspLen = 31;

        std::lock_guard<std::mutex> lock(mu_);
        if (unsupported_) return false;
        if (!EnsureRadioLocked(logFn)) return false;

        // Clamp instance ID into Google Multi-Adv typical range 1..4
        const uint8_t inst = (rawInstanceId >= 1 && rawInstanceId <= 4) ? rawInstanceId : static_cast<uint8_t>((rawInstanceId % 4) + 1);

        // Disable prior instance cleanly (ignore status if not previously enabled)
        uint8_t disableCmd[3] = { 0x05, 0x00, inst };
        uint8_t hciStatus = 0xFF;
        DWORD winErr = 0;
        (void)SendFd54Locked(disableCmd, sizeof(disableCmd), &hciStatus, &winErr);

        // Sub-opcode 0x01: LE_Multi_Advt_Param (24 bytes)
        uint16_t minUnits = static_cast<uint16_t>((minIntervalMs > 0 ? minIntervalMs : 100u) * 16u / 10u);
        uint16_t maxUnits = static_cast<uint16_t>((maxIntervalMs > 0 ? maxIntervalMs : 125u) * 16u / 10u);
        if (minUnits < 0x0020) minUnits = 0x0020;
        if (minUnits > 0x4000) minUnits = 0x4000;
        if (maxUnits < minUnits) maxUnits = minUnits;
        if (maxUnits > 0x4000) maxUnits = 0x4000;

        uint8_t paramCmd[24] = {};
        paramCmd[0] = 0x01; // Sub-opcode: Set Multi-Adv Parameters
        paramCmd[1] = static_cast<uint8_t>(minUnits & 0xFF);
        paramCmd[2] = static_cast<uint8_t>((minUnits >> 8) & 0xFF);
        paramCmd[3] = static_cast<uint8_t>(maxUnits & 0xFF);
        paramCmd[4] = static_cast<uint8_t>((maxUnits >> 8) & 0xFF);
        paramCmd[5] = 0x00; // ADV_IND (connectable & scannable undirected)
        paramCmd[6] = 0x00; // Own address type: Public
        // [7..12] Own address (6 bytes, 0 for public)
        // [13] Peer addr type = 0, [14..19] Peer addr = 0
        paramCmd[20] = 0x07; // All 3 advertising channels (37, 38, 39)
        paramCmd[21] = 0x00; // Filter policy: allow scan & connect from any
        paramCmd[22] = inst; // Adv instance
        paramCmd[23] = 0xF9; // Tx power (-7 dBm)

        if (!SendFd54Locked(paramCmd, sizeof(paramCmd), &hciStatus, &winErr) || hciStatus != 0x00) {
            MarkUnsupportedLocked("SetParam", winErr, hciStatus, logFn);
            return false;
        }

        // Sub-opcode 0x02: LE_Multi_Advt_Data (34 bytes)
        uint8_t dataCmd[34] = {};
        dataCmd[0] = 0x02;
        dataCmd[1] = static_cast<uint8_t>(advLen);
        memcpy(dataCmd + 2, advData, advLen);
        dataCmd[33] = inst;
        if (!SendFd54Locked(dataCmd, sizeof(dataCmd), &hciStatus, &winErr) || hciStatus != 0x00) {
            MarkUnsupportedLocked("SetAdvData", winErr, hciStatus, logFn);
            return false;
        }

        // Sub-opcode 0x03: LE_Multi_Advt_Scan_Resp_Data (34 bytes)
        if (scanRspData && scanRspLen > 0) {
            uint8_t scanCmd[34] = {};
            scanCmd[0] = 0x03;
            scanCmd[1] = static_cast<uint8_t>(scanRspLen);
            memcpy(scanCmd + 2, scanRspData, scanRspLen);
            scanCmd[33] = inst;
            if (!SendFd54Locked(scanCmd, sizeof(scanCmd), &hciStatus, &winErr) || hciStatus != 0x00) {
                MarkUnsupportedLocked("SetScanRsp", winErr, hciStatus, logFn);
                return false;
            }
        }

        // Sub-opcode 0x05: LE_Multi_Advt_Enable (3 bytes)
        uint8_t enableCmd[3] = { 0x05, 0x01, inst };
        if (!SendFd54Locked(enableCmd, sizeof(enableCmd), &hciStatus, &winErr) || hciStatus != 0x00) {
            MarkUnsupportedLocked("Enable", winErr, hciStatus, logFn);
            return false;
        }

        activeInstances_.insert(inst);
        if (!loggedSuccess_ && logFn) {
            loggedSuccess_ = true;
            char msg[224];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "bth-fd54: native 0xFD54 multi-adv OK! mfr=0x%04X inst=%u advLen=%zu scanRspLen=%zu",
                        manufacturerId_, inst, advLen, scanRspLen);
            logFn(msg);
        }
        return true;
    }

    void Stop(uint8_t rawInstanceId) {
        std::lock_guard<std::mutex> lock(mu_);
        if (hRadio_ == INVALID_HANDLE_VALUE || unsupported_) return;
        const uint8_t inst = (rawInstanceId >= 1 && rawInstanceId <= 4) ? rawInstanceId : static_cast<uint8_t>((rawInstanceId % 4) + 1);
        if (activeInstances_.erase(inst) == 0) return;
        uint8_t disableCmd[3] = { 0x05, 0x00, inst };
        uint8_t st = 0;
        DWORD err = 0;
        (void)SendFd54Locked(disableCmd, sizeof(disableCmd), &st, &err);
    }

    void StopAll() {
        std::lock_guard<std::mutex> lock(mu_);
        if (hRadio_ != INVALID_HANDLE_VALUE) {
            for (uint8_t inst : activeInstances_) {
                uint8_t disableCmd[3] = { 0x05, 0x00, inst };
                uint8_t st = 0;
                DWORD err = 0;
                (void)SendFd54Locked(disableCmd, sizeof(disableCmd), &st, &err);
            }
            activeInstances_.clear();
            CloseHandle(hRadio_);
            hRadio_ = INVALID_HANDLE_VALUE;
        }
    }

private:
    bool EnsureRadioLocked(LogFn logFn) {
        if (hRadio_ != INVALID_HANDLE_VALUE) return true;
        if (!hBthApis_) {
            hBthApis_ = LoadLibraryW(L"BluetoothApis.dll");
            if (!hBthApis_) {
                unsupported_ = true;
                return false;
            }
        }
        auto fnFirst = reinterpret_cast<FindFirstRadioFn>(GetProcAddress(hBthApis_, "BluetoothFindFirstRadio"));
        auto fnClose = reinterpret_cast<FindRadioCloseFn>(GetProcAddress(hBthApis_, "BluetoothFindRadioClose"));
        auto fnInfo  = reinterpret_cast<GetRadioInfoFn>(GetProcAddress(hBthApis_, "BluetoothGetRadioInfo"));
        if (!fnFirst || !fnClose || !fnInfo) {
            unsupported_ = true;
            return false;
        }

        BthFindRadioParamsLite findParams{};
        findParams.dwSize = sizeof(findParams);
        HANDLE hRadio = INVALID_HANDLE_VALUE;
        HANDLE hFind = fnFirst(&findParams, &hRadio);
        if (!hFind || hRadio == INVALID_HANDLE_VALUE) {
            unsupported_ = true;
            if (logFn) logFn("bth-fd54: BluetoothFindFirstRadio found no active BT radio");
            return false;
        }
        fnClose(hFind);

        BthRadioInfoLite info{};
        info.dwSize = sizeof(info);
        if (fnInfo(hRadio, &info) != ERROR_SUCCESS) {
            CloseHandle(hRadio);
            unsupported_ = true;
            return false;
        }

        // Skip Intel (0x0002): HiConnectivityService already uses Intel's 0xFC3B / 0xFD54 path natively.
        if (info.manufacturer == 0x0002u) {
            CloseHandle(hRadio);
            unsupported_ = true;
            return false;
        }

        hRadio_ = hRadio;
        manufacturerId_ = info.manufacturer;
        return true;
    }

    bool SendFd54Locked(const uint8_t* payload, size_t payloadLen, uint8_t* outHciStatus, DWORD* outWinErr) {
        if (outHciStatus) *outHciStatus = 0xFF;
        if (outWinErr) *outWinErr = 0;
        if (hRadio_ == INVALID_HANDLE_VALUE || !payload || payloadLen == 0 || payloadLen > 64) return false;

        uint8_t inBuf[sizeof(BthVendorCmdHdr) + 64] = {};
        auto* hdr = reinterpret_cast<BthVendorCmdHdr*>(inBuf);
        hdr->manufacturerId = manufacturerId_;
        hdr->lmpVersion = 0;
        hdr->matchAnySinglePattern = TRUE;
        hdr->opCode = kOpcodeGoogleMultiAdv;
        hdr->totalParameterLength = static_cast<UCHAR>(payloadLen);
        memcpy(inBuf + sizeof(BthVendorCmdHdr), payload, payloadLen);

        uint8_t outBuf[256] = {};
        DWORD bytesRet = 0;
        BOOL ok = DeviceIoControl(
            hRadio_,
            kIoctlBthHciVendorCommand,
            inBuf,
            static_cast<DWORD>(sizeof(BthVendorCmdHdr) + payloadLen),
            outBuf,
            sizeof(outBuf),
            &bytesRet,
            nullptr);
        if (!ok) {
            if (outWinErr) *outWinErr = GetLastError();
            return false;
        }
        if (bytesRet >= 1 && outHciStatus) {
            *outHciStatus = outBuf[0];
        } else if (outHciStatus) {
            *outHciStatus = 0x00;
        }
        return true;
    }

    void MarkUnsupportedLocked(const char* step, DWORD winErr, uint8_t hciStatus, LogFn logFn) {
        unsupported_ = true;
        if (hRadio_ != INVALID_HANDLE_VALUE) {
            CloseHandle(hRadio_);
            hRadio_ = INVALID_HANDLE_VALUE;
        }
        activeInstances_.clear();
        if (logFn) {
            char msg[224];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "bth-fd54: 0xFD54 not supported by radio/driver (mfr=0x%04X step=%s winErr=%lu hciStatus=0x%02X); latching WinRT fallback",
                        manufacturerId_, step ? step : "?", winErr, hciStatus);
            logFn(msg);
        }
    }

    std::mutex mu_;
    HMODULE hBthApis_ = nullptr;
    HANDLE hRadio_ = INVALID_HANDLE_VALUE;
    uint16_t manufacturerId_ = 0;
    bool unsupported_ = false;
    bool loggedSuccess_ = false;
    std::set<uint8_t> activeInstances_;
};

} // namespace hwpcmod_bth_hci
