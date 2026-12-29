@echo off
REM File: Scripts\Invoke-ModelPartition.cmd
REM Version: v2026.12.28.1

set "PART_SCRIPT=%SystemRoot%\Setup\Scripts\partition.cmd"

if not exist "%PART_SCRIPT%" (
    echo [Info] No model-specific partition.cmd found. Launching standard Windows Setup...
    goto :LAUNCH_SETUP
)

echo [Info] Model-specific partition.cmd detected. Checking Disk 0 partition count...
powershell -NoProfile -Command "$parts = Get-Partition -DiskNumber 0 -ErrorAction SilentlyContinue; if ($parts) { exit 1 } else { exit 0 }"

if %ERRORLEVEL% EQU 0 (
    echo [Info] Disk 0 is unpartitioned. Running default model partition layout...
    call "%PART_SCRIPT%"
) else (
    echo [Info] Existing partitions detected on Disk 0. Skipping auto-partition so you can use Setup wizard.
)

:LAUNCH_SETUP
X:\setup.exe
