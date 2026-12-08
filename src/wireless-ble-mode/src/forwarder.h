// SPDX-License-Identifier: AGPL-3.0-or-later
#pragma once

#include <windows.h>

#include <string>

namespace hwnp {

// 把调用转发给改名后的原厂 DLL（例如 RealtekBTHuawei.orig.dll）。
// 只有在网卡是瑞昱时才走这条路，保证原厂功能零损失。
class Forwarder {
public:
    static Forwarder& Instance();

    bool LoadFor(const wchar_t* proxyModulePath, const wchar_t* originalFileName);
    FARPROC Get(const char* name) const;

    template <typename T>
    T GetAs(const char* name) const {
        return reinterpret_cast<T>(Get(name));
    }

    bool loaded() const { return module_ != nullptr; }
    const std::wstring& path() const { return path_; }

private:
    Forwarder() = default;
    HMODULE module_ = nullptr;
    std::wstring path_;
};

}  // namespace hwnp
