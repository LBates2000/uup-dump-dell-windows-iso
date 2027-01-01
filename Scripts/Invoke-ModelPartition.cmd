@echo off
setlocal EnableDelayedExpansion
REM File: Scripts\Invoke-ModelPartition.cmd
REM Version: v2026.12.31.4
REM Purpose: Runs model-specific partition.cmd ONLY if Disk 0 has no existing partitions,
REM          locates the exact Windows installation media volume via build_media.id,
REM          and launches X:\sources\setup.exe with /installfrom and /unattend.

set "EXPECTED_MEDIA_ID=__BUILD_MEDIA_ID__"
set "PART_SCRIPT=%SystemRoot%\Setup\Scripts\partition.cmd"

if not exist "%PART_SCRIPT%" (
    echo [Info] No model-specific partition.cmd found. Skipping auto-partition...
    goto :FIND_INSTALL_MEDIA
)

echo [Info] Model-specific partition.cmd detected. Checking Disk 0 partitions via DiskPart...
set "CHECK_DP=%TEMP%\dp_check_disk0.txt"
(
    echo select disk 0
    echo detail disk
    echo exit
) > "%CHECK_DP%"

diskpart /s "%CHECK_DP%" | findstr /R /C:"^  *Partition [1-9]" >nul 2>&1
set "HAS_PARTS=%ERRORLEVEL%"
del /f /q "%CHECK_DP%" >nul 2>&1

if "%HAS_PARTS%"=="0" (
    echo [Info] Existing partitions detected on Disk 0. Skipping auto-partition so you can use Setup wizard.
) else (
    echo [Info] Disk 0 is unpartitioned. Running default model partition layout...
    call "%PART_SCRIPT%"
)

:FIND_INSTALL_MEDIA
set "MEDIA_ROOT="
set "INSTALL_FROM="

REM Pass 1: Match exact build_media.id stamp injected into the ISO by build.yml
for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if not defined MEDIA_ROOT (
        if exist "%%D:\sources\build_media.id" (
            set /p FOUND_ID=<"%%D:\sources\build_media.id"
            if "!FOUND_ID!"=="!EXPECTED_MEDIA_ID!" (
                set "MEDIA_ROOT=%%D:"
            )
        )
    )
)

REM Pass 2: Fallback if booted from an ISO/USB created without build_media.id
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

if defined INSTALL_FROM (
    echo [Info] Launching Windows Setup from !MEDIA_ROOT! (!INSTALL_FROM!) ...
    X:\sources\setup.exe /installfrom:"!INSTALL_FROM!" !UNATTEND_ARG!
) else (
    echo [Warning] Could not locate Windows installation media volume. Launching default X:\sources\setup.exe ...
    X:\sources\setup.exe
)

if errorlevel 1 (
    echo.
    echo [Error] setup.exe exited with code %ERRORLEVEL%. Press any key to reboot...
    pause >nul
)
endlocal
