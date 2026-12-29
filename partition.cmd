@echo off
setlocal EnableDelayedExpansion

set "TARGET_DISK="
set "TARGET_MB=0"

echo list disk > X:\list_disks.txt
for /f "tokens=2,4,5" %%a in ('diskpart /s X:\list_disks.txt ^| findstr /R /C:"Disk [0-9]"') do (
    if not defined TARGET_DISK (
        set "DNUM=%%a"
        set "DSIZE=%%b"
        set "DUNIT=%%c"
        (
            echo select disk !DNUM!
            echo detail disk
        ) > X:\detail_!DNUM!.txt
        diskpart /s X:\detail_!DNUM!.txt | findstr /I /C:"Type   : USB" >nul
        if errorlevel 1 (
            set "TARGET_DISK=!DNUM!"
            if /i "!DUNIT!"=="GB" set /a TARGET_MB=!DSIZE!*1024
            if /i "!DUNIT!"=="TB" set /a TARGET_MB=!DSIZE!*1048576
        )
    )
)

if not defined TARGET_DISK (
    echo No non-USB target disk found. Skipping automatic partitioning.
    exit /b 0
)

if !TARGET_MB! LSS 20480 (
    echo Target disk !TARGET_DISK! is smaller than 20GB. Skipping automatic partitioning.
    exit /b 0
)

set /a OS_MB=(!TARGET_MB!-1072)/3

(
    echo select disk !TARGET_DISK!
    echo clean
    echo convert gpt
    echo create partition efi size=1024
    echo format quick fs=fat32 label="SYSTEM"
    echo assign letter=S
    echo create partition msr size=16
    echo create partition primary size=!OS_MB!
    echo format quick fs=ntfs label="Windows"
    echo assign letter=C
    echo create partition primary size=!OS_MB!
    echo create partition primary
    echo format quick fs=exfat label="macOS_Target"
) > X:\auto_part.txt

diskpart /s X:\auto_part.txt
exit /b 0
