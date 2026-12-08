@echo off
setlocal
set "ROOT=%~dp0"
set "CSC=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\Roslyn\csc.exe"
if not exist "%CSC%" set "CSC=C:\Program Files\Microsoft Visual Studio\2022\Community\MSBuild\Current\Bin\Roslyn\csc.exe"
if not exist "%CSC%" set "CSC=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
set "FW=C:\Windows\Microsoft.NET\Framework64\v4.0.30319"

if not exist "%ROOT%build" mkdir "%ROOT%build"

echo === Compiling PopupGuard.exe (v2) ===
"%CSC%" /nologo /target:winexe /platform:x64 /optimize+ /utf8output ^
  /out:"%ROOT%build\PopupGuard.exe" ^
  /reference:"%FW%\System.dll" ^
  /reference:"%FW%\System.Core.dll" ^
  /reference:"%FW%\System.Drawing.dll" ^
  /reference:"%FW%\System.Windows.Forms.dll" ^
  "%ROOT%PopupGuard.cs"
if errorlevel 1 exit /b 1

echo === Compiling PopupGuardRecords.exe (v2) ===
"%CSC%" /nologo /target:winexe /platform:x64 /optimize+ /utf8output ^
  /out:"%ROOT%build\PopupGuardRecords.exe" ^
  /reference:"%FW%\System.dll" ^
  /reference:"%FW%\System.Core.dll" ^
  /reference:"%FW%\System.Drawing.dll" ^
  /reference:"%FW%\System.Windows.Forms.dll" ^
  "%ROOT%PopupGuardRecords.cs"
if errorlevel 1 exit /b 1

echo === Compiling PopupGuardUserLauncher.exe (v2) ===
"%CSC%" /nologo /target:winexe /platform:x64 /optimize+ /utf8output ^
  /out:"%ROOT%build\PopupGuardUserLauncher.exe" ^
  /reference:"%FW%\System.dll" ^
  /reference:"%FW%\System.Core.dll" ^
  "%ROOT%PopupGuardUserLauncher.cs"
if errorlevel 1 exit /b 1

echo Built PopupGuard v2 binaries under "%ROOT%build"
exit /b 0
