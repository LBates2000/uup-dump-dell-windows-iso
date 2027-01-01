@echo off
setlocal EnableDelayedExpansion
REM File: Models\optiplex-790\partition.cmd
REM Version: v2027.01.01.1
REM Target: Dell OptiPlex 790 (UEFI / GPT Triple-Boot: Windows, Linux, macOS) ? Pure WinPE Batch/DiskPart

set "LIST_DP=%TEMP%\dp_list_disk0.txt"
set "DP_SCRIPT=%TEMP%\diskpart_optiplex790.txt"

(
    echo list disk
    echo exit
) > "%LIST_DP%"

set "RAW_NUM="
set "RAW_UNIT="
for /f "tokens=1,2,3,4,5" %%A in ('diskpart /s "%LIST_DP%"') do (
    if /I "%%A"=="Disk" (
        if "%%B"=="0" (
            set "RAW_NUM=%%D"
            set "RAW_UNIT=%%E"
        )
    )
)
del /f /q "%LIST_DP%" >nul 2>&1

if not defined RAW_NUM (
    echo [Error] Could not detect Disk 0 size from DiskPart. Skipping auto-partition.
    exit /b 1
)

if /i "%RAW_UNIT%"=="GB" (
    set /a "DISK_SIZE_MB=%RAW_NUM% * 1024"
) else if /i "%RAW_UNIT%"=="TB" (
    set /a "DISK_SIZE_MB=%RAW_NUM% * 1048576"
) else if /i "%RAW_UNIT%"=="MB" (
    set /a "DISK_SIZE_MB=%RAW_NUM%"
) else (
    echo [Error] Unrecognized Disk 0 size unit: %RAW_NUM% %RAW_UNIT%
    exit /b 1
)

REM Reserve 1024 MB (EFI) + 16 MB (MSR) + 1024 MB (Recovery) + 128 MB alignment buffer = 2192 MB
set /a "OS_SIZE_MB=(%DISK_SIZE_MB% - 2192) / 3"

if %OS_SIZE_MB% LEQ 1024 (
    echo [Error] Calculated OS partition size (%OS_SIZE_MB% MB) is too small. Aborting.
    exit /b 1
)

echo [Info] Disk 0 total: ~%DISK_SIZE_MB% MB. Creating 3 equal OS partitions of %OS_SIZE_MB% MB each...

(
    echo select disk 0
    echo clean
    echo convert gpt

    echo REM 1. Shared EFI System Partition (1024 MB for Windows, Linux, and OpenCore)
    echo create partition efi size=1024
    echo format quick fs=fat32 label="EFI"
    echo assign letter="S"

    echo REM 2. Microsoft Reserved Partition (16 MB)
    echo create partition msr size=16

    echo REM 3. Windows Operating System Partition (immediately after 16 MB MSR)
    echo create partition primary size=%OS_SIZE_MB%
    echo format quick fs=ntfs label="Windows"
    echo assign letter="W"

    echo REM 4. Windows Recovery Environment Partition (1024 MB)
    echo create partition primary size=1024
    echo format quick fs=ntfs label="Recovery"
    echo assign letter="R"
    echo set id="de94bba4-06d1-4d40-a16a-bfd50179d6ac"
    echo gpt attributes=0x8000000000000001

    echo REM 5. Linux Partition (Unformatted raw primary partition ready for Linux installer)
    echo create partition primary size=%OS_SIZE_MB%

    echo REM 6. macOS Partition (Formatted exFAT placeholder so Disk Utility sees and erases cleanly to APFS)
    echo create partition primary
    echo format quick fs=exfat label="macOS"

    echo list partition
    echo list volume
    echo exit
) > "%DP_SCRIPT%"

echo [DiskPart] Applying OptiPlex 790 Triple-Boot GPT partition layout...
diskpart /s "%DP_SCRIPT%"
del /f /q "%DP_SCRIPT%" >nul 2>&1
endlocal