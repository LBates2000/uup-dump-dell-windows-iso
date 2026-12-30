@echo off
:: Version: v2026.12.29.4
setlocal
set "SCRIPT_VERSION=v2026.12.29.4"
set "SCRIPT=%~dp0New-NativeWindowsUsb.ps1"

title Native UEFI/GPT Windows USB Creator (%SCRIPT_VERSION%)

if not exist "%SCRIPT%" (
    echo [ERROR] Could not find "%SCRIPT%"
    echo Make sure New-NativeWindowsUsb.cmd and New-NativeWindowsUsb.ps1 are in the same folder.
    pause
    exit /b 1
)

:: Check for Administrator privileges; re-launch elevated if needed
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    if "%~1"=="" (
        powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    ) else (
        powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    )
    exit /b
)

:: Launch PowerShell in STA mode (required for OpenFileDialog) and forward any CLI arguments
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%SCRIPT%" %*
echo.
pause
