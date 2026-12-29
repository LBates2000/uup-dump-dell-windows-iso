@echo off
REM File: Models\optiplex-790\SetupComplete.cmd
REM Version: v2026.12.28.2
REM Target: Dell OptiPlex 790 (System ID 04AD)
REM Purpose:
REM   1. Pin legacy Dell Intel MEI (heci.inf) & SOL (mesrl.inf) drivers and block Windows Update overwrites
REM   2. Execute staged setupComplete DUP installers (3H23X Intel RST, NGH46 Intel IPT) via installers.json

set "LOG_FILE=%SystemRoot%\Temp\OptiPlex790_SetupComplete.log"
echo [%DATE% %TIME%] Starting OptiPlex 790 post-install SetupComplete tasks... > "%LOG_FILE%"

REM 1. Locate and install staged Dell Intel Management Engine Interface (heci.inf) & SOL (mesrl.inf) drivers
for /f "delims=" %%F in ('dir /b /s "%SystemRoot%\INF\oem*.inf" 2^>nul') do (
    findstr /i /c:"PCI\VEN_8086&DEV_1C3A" "%%F" >nul 2>&1
    if not errorlevel 1 (
        echo [%DATE% %TIME%] Found matching Intel MEI INF: %%F >> "%LOG_FILE%"
        pnputil /add-driver "%%F" /install >> "%LOG_FILE%" 2>&1
    )
    findstr /i /c:"PCI\VEN_8086&DEV_1C3D" "%%F" >nul 2>&1
    if not errorlevel 1 (
        echo [%DATE% %TIME%] Found matching Intel AMT SOL INF: %%F >> "%LOG_FILE%"
        pnputil /add-driver "%%F" /install >> "%LOG_FILE%" 2>&1
    )
)

REM 2. Apply Device Installation Restrictions (DenyDeviceIDs) to prevent Windows Update from overwriting MEI/SOL
set "POLICY_KEY=HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions"
reg add "%POLICY_KEY%" /v DenyDeviceIDs /t REG_DWORD /d 1 /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%" /v DenyDeviceIDsRetroactive /t REG_DWORD /d 0 /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 1 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3A" /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 2 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3A&SUBSYS_04AD1028" /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 3 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3D" /f >> "%LOG_FILE%" 2>&1
reg add "%POLICY_KEY%\DenyDeviceIDs" /v 4 /t REG_SZ /d "PCI\VEN_8086&DEV_1C3D&SUBSYS_04AD1028" /f >> "%LOG_FILE%" 2>&1

REM 3. Execute staged SetupCompleteInstallers (3H23X Intel RST & NGH46 Intel IPT) listed in installers.json
set "INSTALLERS_DIR=%~dp0SetupCompleteInstallers"
set "MANIFEST_JSON=%INSTALLERS_DIR%\installers.json"

if exist "%MANIFEST_JSON%" (
    echo [%DATE% %TIME%] Found installers.json - executing staged SetupComplete DUP packages... >> "%LOG_FILE%"
    powershell -NoProfile -ExecutionPolicy Bypass -Command ^
        "$dir = '%INSTALLERS_DIR%';" ^
        "$items = Get-Content -LiteralPath '%MANIFEST_JSON%' -Raw | ConvertFrom-Json;" ^
        "foreach ($item in @($items)) {" ^
        "  $exe = Join-Path $dir $item.FileName;" ^
        "  if (Test-Path -LiteralPath $exe) {" ^
        "    Add-Content -LiteralPath '%LOG_FILE%' -Value ('[' + (Get-Date) + '] Running ' + $item.FileName + ' ' + $item.SilentArgs);" ^
        "    $p = Start-Process -FilePath $exe -ArgumentList $item.SilentArgs -Wait -PassThru;" ^
        "    Add-Content -LiteralPath '%LOG_FILE%' -Value ('[' + (Get-Date) + '] ExitCode: ' + $p.ExitCode);" ^
        "  }" ^
        "}"
) else (
    echo [%DATE% %TIME%] No installers.json found in %INSTALLERS_DIR%. >> "%LOG_FILE%"
)

echo [%DATE% %TIME%] Completed OptiPlex 790 SetupComplete tasks. >> "%LOG_FILE%"
exit /b 0
