@echo off
setlocal
set "ROOT=%~dp0"
set "ASSETS=%ROOT%..\..\assets"
set "CSC=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\Roslyn\csc.exe"
if not exist "%CSC%" set "CSC=C:\Program Files\Microsoft Visual Studio\2022\Community\MSBuild\Current\Bin\Roslyn\csc.exe"
if not exist "%CSC%" set "CSC=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
set "FW=C:\Windows\Microsoft.NET\Framework64\v4.0.30319"
set "WPF=%FW%\WPF"
set "ICON=%ASSETS%\Flow.ico"
set "BRAND=%ASSETS%\FlowBrand.png"

if not exist "%ROOT%build" mkdir "%ROOT%build"

"%CSC%" /nologo /nostdlib /target:winexe /platform:x64 /optimize+ /utf8output ^
  /win32icon:"%ICON%" ^
  /win32manifest:"%ROOT%app.manifest" ^
  /resource:"%BRAND%",Brand.png ^
  /out:"%ROOT%build\HwPcModMaintenance.exe" ^
  /reference:"%FW%\mscorlib.dll" ^
  /reference:"%FW%\System.dll" ^
  /reference:"%FW%\System.Core.dll" ^
  /reference:"%FW%\System.Xml.dll" ^
  /reference:"%FW%\System.Xaml.dll" ^
  /reference:"%FW%\System.Management.dll" ^
  /reference:"%FW%\System.ServiceProcess.dll" ^
  /reference:"%WPF%\PresentationFramework.dll" ^
  /reference:"%WPF%\PresentationCore.dll" ^
  /reference:"%WPF%\WindowsBase.dll" ^
  "%ROOT%Program.cs"

exit /b %errorlevel%
