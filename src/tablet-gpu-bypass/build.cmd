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

echo === Assembling wts_thunks.asm ===
ml64 /nologo /c /Fo build\wts_thunks.obj wts_thunks.asm
if errorlevel 1 exit /b 1

echo === Compiling wtsapi32.dll (CFG-enabled, static CRT /MT) ===
cl /nologo /O2 /MT /std:c++17 /W4 /utf-8 /guard:cf /EHsc /c wtsapi32_proxy.cpp /Fo:build\wtsapi32_proxy.obj
if errorlevel 1 exit /b 1

link /nologo /DLL /GUARD:CF /DEF:wtsapi32.def /OPT:REF /OPT:ICF /OUT:build\wtsapi32.dll build\wtsapi32_proxy.obj build\wts_thunks.obj kernel32.lib
if errorlevel 1 exit /b 1

echo === Compiling CFG-enabled live integration test ===
cl /nologo /O2 /MT /std:c++17 /W4 /utf-8 /guard:cf /EHsc test_tablet_gpu_bypass.cpp /Fe:build\test_tablet_gpu_bypass.exe /Fo:build\test_tablet_gpu_bypass.obj /link /GUARD:CF wtsapi32.lib ws2_32.lib
if errorlevel 1 exit /b 1

echo === Running live integration test against real signed MultiMediaCodec.dll ===
pushd build
test_tablet_gpu_bypass.exe
set RC=%errorlevel%
popd
exit /b %RC%
