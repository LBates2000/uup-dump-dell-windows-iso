@echo off
REM File: Models\optiplex-790\SetupComplete.cmd
REM Version: v2026.12.28.1
REM Target: Dell OptiPlex 790 (System ID 04AD) - Pin Legacy Dell Intel MEI Driver & Block Windows Update Overwrites

set "LOG_FILE=%SystemRoot%\Temp\OptiPlex790_SetupComplete.log"
echo [%DATE% %TIME%] Starting OptiPlex 790 post-install driver pinning... > "%LOG_FILE%"

REM 1. Locate and install staged Dell Intel Management Engine Interface (heci.inf) driver
for /f "delims=" %%F in ('dir /b /s "%SystemRoot%\INF\oem*.inf" 2^>nul') do (
    findstr /i /c:"PCI\VEN_8086&DEV_1C3A" "%%F" >nul 2>&1
    if not errorlevel 1 (
        echo [%DATE% %TIME%] Found matching Intel MEI INF: %%F >> "%LOG_FILE%"
        pnputil /add-driver "%%F" /install >> "%LOG_FILE%" 2>&1
    )
)

REM 2. Apply Device Installation Restrictions (DenyDeviceIDs) to prevent Windows Update from overwriting MEI
set "POLICY_KEY=HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions"
reg add "%POLICY_KEY%" /v DenyDeviceIDs /t REG_DWORD /d 1 /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%" /v DenyDeviceIDsRetroactive /t REG_DWORD /d 0 /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 1 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3A" /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 2 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3A&SUBSYS_04AD1028" /f >> "%LOG_FILE%" 2>&1

echo [%DATE% %TIME%] Completed OptiPlex 790 driver pinning policy. >> "%LOG_FILE%"
exit /b 0
