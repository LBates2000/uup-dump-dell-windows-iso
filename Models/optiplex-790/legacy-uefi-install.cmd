@echo off
setlocal EnableDelayedExpansion
REM File: Models\optiplex-790\legacy-uefi-install.cmd
REM Version: v2027.01.01.1
REM Purpose: When OptiPlex 790 boots WinPE via Legacy MBR (PEFirmwareType=1) onto a freshly GPT-partitioned
REM          Disk 0 (S: = EFI, W: = Windows), applies install.wim/esd via DISM, stages unattend.xml,
REM          registers UEFI boot files via bcdboot /f UEFI, and reboots into native UEFI Windows 11.

set "INSTALL_FROM=%~1"
set "MEDIA_ROOT=%~2"
set "LOG_FILE=%~3"

if not defined LOG_FILE set "LOG_FILE=%TEMP%\winpe-partition.log"

echo [Legacy-UEFI Bridge] Checking WinPE firmware mode... >> "%LOG_FILE%"
set "FW_TYPE="
for /f "tokens=3" %%A in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control" /v PEFirmwareType 2^>nul') do set "FW_TYPE=%%A"
echo [Legacy-UEFI Bridge] PEFirmwareType=!FW_TYPE! (0x1=BIOS, 0x2=UEFI) >> "%LOG_FILE%"

if /I not "!FW_TYPE!"=="0x1" (
    echo [Legacy-UEFI Bridge] Already booted in UEFI mode. Returning to standard Setup... >> "%LOG_FILE%"
    exit /b 10
)

if not exist "S:\" (
    echo [Legacy-UEFI Bridge] EFI partition S:\ not found. Returning to standard Setup... >> "%LOG_FILE%"
    exit /b 10
)
if not exist "W:\" (
    echo [Legacy-UEFI Bridge] Windows partition W:\ not found. Returning to standard Setup... >> "%LOG_FILE%"
    exit /b 10
)
if not defined INSTALL_FROM (
    echo [Legacy-UEFI Bridge] INSTALL_FROM is empty. Returning to standard Setup... >> "%LOG_FILE%"
    exit /b 10
)

echo.
echo ============================================================================
echo  OptiPlex 790 Legacy-to-UEFI Automated GPT Deployment
echo  Applying Windows 11 image directly to W:\ and configuring UEFI boot on S:\
echo ============================================================================
echo [Legacy-UEFI Bridge] Applying !INSTALL_FROM! (Index 1) to W:\ ...
echo [Legacy-UEFI Bridge] Running dism /Apply-Image /ImageFile:"!INSTALL_FROM!" /Index:1 /ApplyDir:W:\ >> "%LOG_FILE%"

dism.exe /Apply-Image /ImageFile:"!INSTALL_FROM!" /Index:1 /ApplyDir:W:\
if errorlevel 1 (
    echo [Error] DISM Apply-Image failed with code %ERRORLEVEL%!
    echo [Error] DISM Apply-Image failed with code %ERRORLEVEL% >> "%LOG_FILE%"
    pause
    exit /b 1
)

if defined MEDIA_ROOT (
    if exist "!MEDIA_ROOT!\autounattend.xml" (
        echo [Legacy-UEFI Bridge] Staging autounattend.xml to W:\Windows\Panther\unattend.xml ...
        echo [Legacy-UEFI Bridge] Staging autounattend.xml to W:\Windows\Panther\unattend.xml >> "%LOG_FILE%"
        if not exist "W:\Windows\Panther" mkdir "W:\Windows\Panther"
        copy /y "!MEDIA_ROOT!\autounattend.xml" "W:\Windows\Panther\unattend.xml" >nul
    )
)

echo [Legacy-UEFI Bridge] Writing UEFI boot files and NVRAM entry to S:\ ...
echo [Legacy-UEFI Bridge] Running bcdboot W:\Windows /s S: /f UEFI >> "%LOG_FILE%"
bcdboot.exe W:\Windows /s S: /f UEFI
if errorlevel 1 (
    echo [Error] bcdboot /f UEFI failed with code %ERRORLEVEL%!
    echo [Error] bcdboot /f UEFI failed with code %ERRORLEVEL% >> "%LOG_FILE%"
    pause
    exit /b 1
)

echo [Legacy-UEFI Bridge] Deployment complete! >> "%LOG_FILE%"
echo.
echo ============================================================================
echo  Windows 11 image and UEFI bootloader successfully installed!
echo  Remove your USB flash drive now, then press any key to reboot into UEFI...
echo ============================================================================
pause >nul
wpeutil reboot
exit /b 0