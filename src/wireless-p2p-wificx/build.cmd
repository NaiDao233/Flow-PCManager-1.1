@echo off
setlocal
set "VCVARS="
for %%P in (
  "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
  "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"
  "C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat"
  "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat"
) do if exist %%P set "VCVARS=%%~P"
if not defined VCVARS (
  echo ERROR: Visual Studio 2022 vcvars64.bat not found.
  exit /b 1
)
call "%VCVARS%" >nul
if errorlevel 1 exit /b 1

cd /d "%~dp0"
if not exist build mkdir build

echo === Compiling RealtekWiFi.dll (Universal WiFiCx P2P + Intel BLE Auto-Fallback Proxy, static CRT /MT) ===
cl /nologo /O2 /MT /std:c++17 /W4 /EHsc /permissive- /Zc:__cplusplus /LD proxy_wifi.cpp /Fe:build\RealtekWiFi.dll /Fo:build\proxy_wifi.obj /link /OPT:REF /OPT:ICF advapi32.lib windowsapp.lib ole32.lib
if errorlevel 1 exit /b 1

echo === Compiling test_proxy.exe ===
cl /nologo /O2 /MT /std:c++17 /W4 /EHsc /permissive- /Zc:__cplusplus test_proxy.cpp /Fe:build\test_proxy.exe /Fo:build\test_proxy.obj /link windowsapp.lib ole32.lib
if errorlevel 1 exit /b 1

echo === Copying official RealtekWiFi.dll as build\RealtekWiFi_orig.dll for export forwarding test ===
copy /Y "C:\Program Files\Huawei\PCManager\RealtekWiFi.dll" build\RealtekWiFi_orig.dll >nul
if errorlevel 1 exit /b 1

echo === Running unit and ordinal forwarding tests ===
pushd build
test_proxy.exe
set TEST_RC=%errorlevel%
popd
exit /b %TEST_RC%
