@echo off
REM File: Scripts\Invoke-ModelPartition.cmd
REM Version: v2026.12.31.1
REM Purpose: Runs model-specific partition.cmd ONLY if Disk 0 has no existing partitions, then launches setup.exe.

set "PART_SCRIPT=%SystemRoot%\Setup\Scripts\partition.cmd"

if not exist "%PART_SCRIPT%" (
    echo [Info] No model-specific partition.cmd found. Launching standard Windows Setup...
    goto :LAUNCH_SETUP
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

:LAUNCH_SETUP
X:\setup.exe
