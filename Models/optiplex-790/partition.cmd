@echo off
REM File: Models\optiplex-790\partition.cmd
REM Version: v2026.12.28.2
REM Target: Dell OptiPlex 790 (UEFI / GPT Triple-Boot: Windows, Linux, macOS)

set "DP_SCRIPT=%TEMP%\diskpart_optiplex790.txt"

echo [Info] Calculating 3 equal OS partition sizes on Disk 0...
for /f %%i in ('powershell -NoProfile -Command "$disk = Get-Disk -Number 0; $totalMB = [math]::Floor($disk.Size / 1MB); $reservedMB = 1024 + 16 + 1024 + 128; $osMB = [math]::Floor(($totalMB - $reservedMB) / 3); Write-Output $osMB"') do set "OS_SIZE_MB=%%i"

if not defined OS_SIZE_MB (
    echo [Error] Failed to calculate Disk 0 size. Aborting auto-partition.
    exit /b 1
)

echo [Info] Each OS partition will be %OS_SIZE_MB% MB.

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
