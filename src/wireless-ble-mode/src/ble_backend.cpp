// SPDX-License-Identifier: AGPL-3.0-or-later
#include "ble_backend.h"

#include <mutex>
#include "common.h"

#if __has_include(<winrt/Windows.Foundation.h>) && __has_include(<winrt/Windows.Devices.Bluetooth.Advertisement.h>)
#define HWN_P_HAS_WINRT 1
#include <winrt/Windows.Devices.Bluetooth.Advertisement.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.Streams.h>
#else
#define HWN_P_HAS_WINRT 0
#endif

namespace hwnp {

#if HWN_P_HAS_WINRT

using namespace winrt;
using namespace Windows::Devices::Bluetooth::Advertisement;
using Windows::Storage::Streams::DataWriter;
using Windows::Storage::Streams::IBuffer;

namespace {

IBuffer MakeBuffer(const std::vector<uint8_t>& bytes) {
    DataWriter writer;
    writer.WriteBytes(array_view<const uint8_t>(bytes));
    return writer.DetachBuffer();
}

// 把一条原始 AD structure（未归类的）也塞进 DataSections
void AppendRawSection(BluetoothLEAdvertisement* adv, uint8_t type, const std::vector<uint8_t>& value) {
    BluetoothLEAdvertisementDataSection section;
    section.DataType(type);
    section.Data(MakeBuffer(value));
    adv->DataSections().Append(section);
}

// Windows WinRT BluetoothLEAdvertisementPublisher forbids reserved AD types in DataSections
// (throws E_INVALIDARG / E_ACCESSDENIED for Flags, UUID lists, LocalName, TxPower, etc.).
bool IsWinRtAllowedRawType(uint8_t type) {
    if (type == 0x16 || type == 0x20 || type == 0x21) return true;  // Service Data (16/32/128-bit)
    if (type <= 0x1F || type == 0x24 || type == 0x3D || type == 0xFF) return false;
    return true;
}

BluetoothLEAdvertisement BuildWinRtAdvertisement(const AdvertisingData& ad, bool includeCustomRaw,
                                                 size_t maxPayloadBytes, bool allowTrimToFit,
                                                 size_t* outPayloadBytes, bool* outDroppedAny) {
    BluetoothLEAdvertisement adv;
    size_t used = 0;
    bool dropped = false;

    for (const auto& m : ad.manufacturer) {
        const size_t entryBytes = 2 + 2 + m.payload.size();  // len + type(0xFF) + companyId(2) + data
        if (used + entryBytes > maxPayloadBytes) {
            if (allowTrimToFit && used + 4 < maxPayloadBytes) {
                const size_t avail = maxPayloadBytes - used - 4;
                std::vector<uint8_t> trimmed(m.payload.begin(),
                                             m.payload.begin() + (avail < m.payload.size() ? avail : m.payload.size()));
                BluetoothLEManufacturerData md;
                md.CompanyId(m.companyId);
                md.Data(MakeBuffer(trimmed));
                adv.ManufacturerData().Append(md);
                used += 4 + trimmed.size();
            } else {
                dropped = true;
            }
            continue;
        }
        BluetoothLEManufacturerData md;
        md.CompanyId(m.companyId);
        md.Data(MakeBuffer(m.payload));
        adv.ManufacturerData().Append(md);
        used += entryBytes;
    }

    for (const auto& sd : ad.serviceData) {
        const size_t entryBytes = 2 + 2 + sd.second.size();  // len + type(0x16) + uuid16(2) + data
        if (used + entryBytes > maxPayloadBytes) {
            if (allowTrimToFit && used + 4 < maxPayloadBytes) {
                const size_t avail = maxPayloadBytes - used - 4;
                std::vector<uint8_t> payload;
                payload.reserve(2 + avail);
                payload.push_back(static_cast<uint8_t>(sd.first & 0xFF));
                payload.push_back(static_cast<uint8_t>(sd.first >> 8));
                payload.insert(payload.end(), sd.second.begin(),
                               sd.second.begin() + (avail < sd.second.size() ? avail : sd.second.size()));
                AppendRawSection(&adv, 0x16, payload);
                used += 2 + payload.size();
            } else {
                dropped = true;
            }
            continue;
        }
        std::vector<uint8_t> payload;
        payload.reserve(2 + sd.second.size());
        payload.push_back(static_cast<uint8_t>(sd.first & 0xFF));
        payload.push_back(static_cast<uint8_t>(sd.first >> 8));
        payload.insert(payload.end(), sd.second.begin(), sd.second.end());
        AppendRawSection(&adv, 0x16, payload);
        used += entryBytes;
    }

    if (includeCustomRaw) {
        for (const auto& r : ad.raw) {
            if (!IsWinRtAllowedRawType(r.first)) continue;
            const size_t entryBytes = 2 + r.second.size();
            if (used + entryBytes > maxPayloadBytes) {
                dropped = true;
                continue;
            }
            AppendRawSection(&adv, r.first, r.second);
            used += entryBytes;
        }
    }

    if (outPayloadBytes) *outPayloadBytes = used;
    if (outDroppedAny) *outDroppedAny = dropped;
    return adv;
}

}  // namespace

struct BleBackend::Impl {
    std::mutex mu;
    bool winrtReady = false;
    bool available = false;
    std::map<uint8_t, BluetoothLEAdvertisementPublisher> publishers;
};

BleBackend::BleBackend() : impl_(new Impl()) {
    try {
        // MTA：电脑管家是多线程服务，避免 STA 消息泵依赖
        init_apartment(apartment_type::multi_threaded);
        impl_->winrtReady = true;
    } catch (const hresult_error& e) {
        // RPC_E_CHANGED_MODE (0x80010106) means apartment is already initialized on this thread; WinRT still works!
        if (e.code() == HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED) ||
            static_cast<uint32_t>(e.code()) == 0x80010106u) {
            impl_->winrtReady = true;
        } else {
            Log("BleBackend: init_apartment failed, hr=0x%08X (%ls)", static_cast<unsigned>(e.code()),
                e.message().c_str());
        }
    }
    impl_->available = impl_->winrtReady;
    Log("BleBackend: winrtReady=%d", impl_->winrtReady ? 1 : 0);
}

BleBackend::~BleBackend() { StopAll(); }

BleBackend& BleBackend::Instance() {
    static BleBackend instance;
    return instance;
}

bool BleBackend::Available() const { return impl_ && impl_->available; }

bool BleBackend::Start(uint8_t handle, const AdvertisingData& ad, uint32_t intervalMs,
                       std::string* error) {
    if (!impl_->winrtReady) {
        if (error) *error = "winrt not ready";
        return false;
    }
    (void)intervalMs;

    std::lock_guard<std::mutex> lock(impl_->mu);

    // Always stop and release any prior publisher for this handle before starting a replacement
    auto prevIt = impl_->publishers.find(handle);
    if (prevIt != impl_->publishers.end()) {
        try {
            prevIt->second.Stop();
        } catch (...) {
        }
        impl_->publishers.erase(prevIt);
    }

    auto tryPublish = [&](bool includeCustomRaw, bool useExtended, bool allowTrimToFit,
                          std::string* errOut, bool* outDroppedAny) -> bool {
        // Legacy BLE adv packet max is 31 bytes; Windows prepends 3-byte Flags (02 01 xx),
        // leaving 28 bytes. BT 5.0 Extended Advertisement lifts this cap so 31-byte Huawei
        // Share 0xFDEE service-data packets publish intact without dropping.
        const size_t maxBytes = useExtended ? 240 : 28;
        size_t payloadBytes = 0;
        bool droppedAny = false;
        BluetoothLEAdvertisement adv = BuildWinRtAdvertisement(
            ad, includeCustomRaw, maxBytes, allowTrimToFit, &payloadBytes, &droppedAny);
        if (outDroppedAny) *outDroppedAny = droppedAny;
        if (payloadBytes == 0) {
            if (errOut) *errOut = "no WinRT-publishable AD sections (mfr/svcData)";
            return false;
        }
        const char* modeTag = useExtended ? "extended" : (allowTrimToFit ? "legacy-trimmed" : "legacy");
        try {
            BluetoothLEAdvertisementPublisher pub(adv);
            if (useExtended) {
                pub.UseExtendedAdvertisement(true);
            }
            pub.Start();
            auto status = pub.Status();
            Log("BleBackend::Start handle=%u mode=%s mfr=%zu svc=%zu bytes=%zu customRaw=%d status=%d",
                handle, modeTag, ad.manufacturer.size(), ad.serviceData.size(), payloadBytes,
                includeCustomRaw ? 1 : 0, static_cast<int>(status));
            if (status == BluetoothLEAdvertisementPublisherStatus::Aborted) {
                try { pub.Stop(); } catch (...) {}
                if (errOut) *errOut = "publisher aborted (adapter may not support advertising)";
                return false;
            }
            impl_->publishers.emplace(handle, std::move(pub));
            return true;
        } catch (const hresult_error& e) {
            if (errOut) {
                char buf[128];
                std::snprintf(buf, sizeof(buf), "hr=0x%08X", static_cast<unsigned>(e.code()));
                *errOut = buf;
            }
            Log("BleBackend::Start handle=%u mode=%s customRaw=%d failed hr=0x%08X (%ls)",
                handle, modeTag, includeCustomRaw ? 1 : 0, static_cast<unsigned>(e.code()), e.message().c_str());
            return false;
        }
    };

    // Detect if any section exceeds the 28-byte legacy WinRT cap (e.g. Huawei Share 31B 0xFDEE).
    size_t legacyProbeBytes = 0;
    bool legacyDroppedAny = false;
    (void)BuildWinRtAdvertisement(ad, true, 28, false, &legacyProbeBytes, &legacyDroppedAny);

    if (legacyDroppedAny) {
        // Prefer BT 5.0 Extended Advertisement first so the full 31B 0xFDEE payload publishes intact.
        Log("BleBackend::Start handle=%u legacy 28B cap exceeded (fit=%zuB), trying Extended Advertisement",
            handle, legacyProbeBytes);
        if (tryPublish(true, true, false, error, nullptr)) {
            return true;
        }
        if (!ad.raw.empty() && (!ad.manufacturer.empty() || !ad.serviceData.empty())) {
            if (tryPublish(false, true, false, error, nullptr)) {
                return true;
            }
        }
        // Extended Adv unsupported on older BT 4.x hardware: fall back to legacy (partial or trimmed).
        if (legacyProbeBytes > 0 && tryPublish(true, false, false, error, nullptr)) {
            return true;
        }
        Log("BleBackend::Start handle=%u extended adv unavailable, falling back to 28B trimmed legacy adv", handle);
        if (tryPublish(false, false, true, error, nullptr)) {
            return true;
        }
        return false;
    }

    if (tryPublish(true, false, false, error, nullptr)) {
        return true;
    }
    // If custom raw AD types were rejected by WinRT, retry with only ManufacturerData (0xFF) + ServiceData (0x16)
    if (!ad.raw.empty() && (!ad.manufacturer.empty() || !ad.serviceData.empty())) {
        Log("BleBackend::Start handle=%u retrying with mfr+svcData only", handle);
        return tryPublish(false, false, false, error, nullptr);
    }
    return false;
}

void BleBackend::Stop(uint8_t handle) {
    std::lock_guard<std::mutex> lock(impl_->mu);
    auto it = impl_->publishers.find(handle);
    if (it == impl_->publishers.end()) return;
    try {
        it->second.Stop();
    } catch (const hresult_error& e) {
        Log("BleBackend::Stop handle=%u hr=0x%08X", handle, static_cast<unsigned>(e.code()));
    }
    impl_->publishers.erase(it);
}

void BleBackend::StopAll() {
    std::lock_guard<std::mutex> lock(impl_->mu);
    for (auto& kv : impl_->publishers) {
        try {
            kv.second.Stop();
        } catch (...) {
        }
    }
    impl_->publishers.clear();
}

#else  // !HWN_P_HAS_WINRT

struct BleBackend::Impl {};

BleBackend::BleBackend() : impl_(new Impl()) {
    Log("BleBackend: 未启用 WinRT（编译时没有 cppwinrt 头），广播后端不可用");
}
BleBackend::~BleBackend() = default;
BleBackend& BleBackend::Instance() {
    static BleBackend instance;
    return instance;
}
bool BleBackend::Available() const { return false; }
bool BleBackend::Start(uint8_t, const AdvertisingData&, uint32_t, std::string* error) {
    if (error) *error = "built without cppwinrt";
    return false;
}
void BleBackend::Stop(uint8_t) {}
void BleBackend::StopAll() {}

#endif

}  // namespace hwnp
