cmake_minimum_required(VERSION 3.20)
project(HwNicPatch LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

if(NOT MSVC)
    message(WARNING "本项目按 MSVC 编写（C++/WinRT）；其它编译器可能可以编译，但需要自行准备 Windows SDK 与 cppwinrt 头文件")
endif()

add_library(RealtekBTHuawei SHARED
    src/proxy_bt.cpp
    src/ad_parse.cpp
    src/ble_backend.cpp
    src/common.cpp
    src/forwarder.cpp
    src/lab_hook.cpp
    src/RealtekBTHuawei.def
)

target_include_directories(RealtekBTHuawei PRIVATE src)

# Windows SDK 需要的库
target_link_libraries(RealtekBTHuawei PRIVATE
    setupapi
    ole32
    oleaut32
    runtimeobject
    windowsapp
    advapi32
    user32
)

# 输出名必须和原厂 DLL 完全一致
set_target_properties(RealtekBTHuawei PROPERTIES
    OUTPUT_NAME "RealtekBTHuawei"
    PREFIX ""
    SUFFIX ".dll"
)

if(MSVC)
    target_compile_options(RealtekBTHuawei PRIVATE /W4 /permissive- /Zc:__cplusplus /utf-8)
    target_compile_definitions(RealtekBTHuawei PRIVATE _CRT_SECURE_NO_WARNINGS UNICODE _UNICODE)
endif()
