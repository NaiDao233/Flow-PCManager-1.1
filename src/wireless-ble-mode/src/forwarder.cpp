// SPDX-License-Identifier: AGPL-3.0-or-later
#include "forwarder.h"

#include "common.h"

namespace hwnp {

Forwarder& Forwarder::Instance() {
    static Forwarder f;
    return f;
}

bool Forwarder::LoadFor(const wchar_t* proxyModulePath, const wchar_t* originalFileName) {
    if (module_) return true;
    if (!proxyModulePath) return false;

    std::wstring dir(proxyModulePath);
    const size_t slash = dir.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return false;
    dir.resize(slash + 1);

    path_ = dir + (originalFileName ? originalFileName : L"");
    module_ = LoadLibraryW(path_.c_str());
    if (!module_) {
        const DWORD err = GetLastError();
        Log("Forwarder: LoadLibraryW(%ls) failed, err=%lu", path_.c_str(), err);
        return false;
    }
    Log("Forwarder: 已加载原厂 DLL %ls (base=%p)", path_.c_str(), module_);
    return true;
}

FARPROC Forwarder::Get(const char* name) const {
    if (!module_ || !name) return nullptr;
    FARPROC p = GetProcAddress(module_, name);
    if (!p) {
        Log("Forwarder: GetProcAddress(%s) 失败, err=%lu", name, GetLastError());
    }
    return p;
}

}  // namespace hwnp
