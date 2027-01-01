@echo off
setlocal EnableDelayedExpansion
REM File: Scripts\Invoke-ModelPartition.cmd
REM Version: v2027.01.01.4
REM Purpose: Logs WinPE execution to USB root (\winpe-partition.log), checks Disk 0 partitions using
REM          native cmd.exe parsing, runs model partition.cmd ONLY if Disk 0 has no existing partitions,
REM          invokes optional model legacy-uefi-install.cmd if booted via Legacy BIOS onto GPT,
REM          and otherwise launches X:\sources\setup.exe with start /wait.

set "EXPECTED_MEDIA_ID=__BUILD_MEDIA_ID__"
set "PART_SCRIPT=%SystemRoot%\Setup\Scripts\partition.cmd"
set "LEGACY_BRIDGE=%SystemRoot%\Setup\Scripts\legacy-uefi-install.cmd"
set "LOG_FILE=%TEMP%\winpe-partition.log"
set "DID_AUTO_PART=0"

echo === Invoke-ModelPartition v2027.01.01.4 === > "%LOG_FILE%"
echo EXPECTED_MEDIA_ID=%EXPECTED_MEDIA_ID% >> "%LOG_FILE%"

REM Pass 1: Match exact build_media.id stamp injected into the ISO by build.yml
set "MEDIA_ROOT="
for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if not defined MEDIA_ROOT (
        if exist "%%D:\sources\build_media.id" (
            for /f "usebackq delims=" %%I in ("%%D:\sources\build_media.id") do (
                echo Checking %%D:\sources\build_media.id -> [%%I] >> "%LOG_FILE%"
                if "%%I"=="!EXPECTED_MEDIA_ID!" set "MEDIA_ROOT=%%D:"
            )
        )
    )
)

REM Pass 2: Fallback if booted from media without build_media.id
if not defined MEDIA_ROOT (
    for %%D in (D E F G H I J K L M N O P Q R S T U V W Y Z C) do (
        if not defined MEDIA_ROOT (
            if exist "%%D:\sources\setup.exe" (
                if exist "%%D:\sources\install.wim" set "MEDIA_ROOT=%%D:"
                if not defined MEDIA_ROOT if exist "%%D:\sources\install.swm" set "MEDIA_ROOT=%%D:"
                if not defined MEDIA_ROOT if exist "%%D:\sources\install.esd" set "MEDIA_ROOT=%%D:"
            )
        )
    )
)

if defined MEDIA_ROOT (
    copy /y "%LOG_FILE%" "!MEDIA_ROOT!\winpe-partition.log" >nul 2>&1
    set "LOG_FILE=!MEDIA_ROOT!\winpe-partition.log"
)

echo [Info] MEDIA_ROOT=!MEDIA_ROOT!
echo [Info] MEDIA_ROOT=!MEDIA_ROOT! >> "%LOG_FILE%"

if not exist "%PART_SCRIPT%" (
    echo [Info] No model-specific partition.cmd found. Skipping auto-partition...
    echo [Info] No model-specific partition.cmd found. >> "%LOG_FILE%"
    goto :LAUNCH_SETUP
)

echo [Info] Model-specific partition.cmd detected. Checking Disk 0 partitions via DiskPart...
echo [Info] Checking Disk 0 partitions via DiskPart... >> "%LOG_FILE%"
set "CHECK_DP=%TEMP%\dp_check_disk0.txt"
(
    echo select disk 0
    echo detail disk
    echo exit
) > "%CHECK_DP%"

diskpart /s "%CHECK_DP%" > "%TEMP%\dp_detail.txt" 2>&1
type "%TEMP%\dp_detail.txt" >> "%LOG_FILE%"

set "HAS_PARTS=0"
for /f "tokens=1-6" %%A in (%TEMP%\dp_detail.txt) do (
    if /I "%%A"=="Volume" (
        if /I "%%C"=="Partition" set "HAS_PARTS=1"
        if /I "%%D"=="Partition" set "HAS_PARTS=1"
        if /I "%%E"=="Partition" set "HAS_PARTS=1"
    )
)
del /f /q "%CHECK_DP%" "%TEMP%\dp_detail.txt" >nul 2>&1

if "!HAS_PARTS!"=="1" (
    echo [Info] Existing partitions detected on Disk 0. Skipping auto-partition so you can use Setup wizard.
    echo [Info] Existing partitions detected on Disk 0. Skipping auto-partition. >> "%LOG_FILE%"
) else (
    echo [Info] Disk 0 is unpartitioned. Running default model partition layout...
    echo [Info] Disk 0 is unpartitioned. Running partition.cmd... >> "%LOG_FILE%"
    call "%PART_SCRIPT%" >> "%LOG_FILE%" 2>&1
    if not errorlevel 1 set "DID_AUTO_PART=1"
)

:LAUNCH_SETUP
set "INSTALL_FROM="
if defined MEDIA_ROOT (
    if exist "!MEDIA_ROOT!\sources\install.wim" set "INSTALL_FROM=!MEDIA_ROOT!\sources\install.wim"
    if not defined INSTALL_FROM if exist "!MEDIA_ROOT!\sources\install.swm" set "INSTALL_FROM=!MEDIA_ROOT!\sources\install.swm"
    if not defined INSTALL_FROM if exist "!MEDIA_ROOT!\sources\install.esd" set "INSTALL_FROM=!MEDIA_ROOT!\sources\install.esd"
)

set "UNATTEND_ARG="
if defined MEDIA_ROOT (
    if exist "!MEDIA_ROOT!\autounattend.xml" (
        set "UNATTEND_ARG=/unattend:!MEDIA_ROOT!\autounattend.xml"
    )
)

echo [Info] INSTALL_FROM=!INSTALL_FROM! UNATTEND_ARG=!UNATTEND_ARG! DID_AUTO_PART=!DID_AUTO_PART! >> "%LOG_FILE%"

if "!DID_AUTO_PART!"=="1" (
    if exist "%LEGACY_BRIDGE%" (
        call "%LEGACY_BRIDGE%" "!INSTALL_FROM!" "!MEDIA_ROOT!" "!LOG_FILE!"
        if not errorlevel 1 goto :EOF
    )
)

if defined INSTALL_FROM (
    echo [Info] Launching X:\sources\setup.exe /installfrom:"!INSTALL_FROM!" !UNATTEND_ARG! ...
    start /wait "" X:\sources\setup.exe /installfrom:"!INSTALL_FROM!" !UNATTEND_ARG!
) else (
    echo [Warning] Could not locate Windows installation media volume. Launching X:\sources\setup.exe ...
    start /wait "" X:\sources\setup.exe
)

set "SETUP_RC=%ERRORLEVEL%"
echo [Info] setup.exe exited with code !SETUP_RC! >> "%LOG_FILE%"
if not "!SETUP_RC!"=="0" (
    echo.
    echo [Error] setup.exe exited with code !SETUP_RC!. Log saved to !LOG_FILE!.
    echo Press any key to reboot...
    pause >nul
)
endlocal