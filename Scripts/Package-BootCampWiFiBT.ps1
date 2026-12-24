[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BootCampSourceDir,

    [string]$OutputZip = "$PWD\DriverCache\Addon\Apple_BCM94360CD_BootCamp_x64.zip"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $BootCampSourceDir)) {
    throw "BootCampSourceDir not found: $BootCampSourceDir"
}

$7zCmd = Get-Command 7z.exe -ErrorAction SilentlyContinue
if (-not $7zCmd) {
    $fallback7z = "C:\Program Files\7-Zip\7z.exe"
    if (Test-Path $fallback7z) {
        $7zPath = $fallback7z
    } else {
        throw "7z.exe is required to unpack Broadcom/Apple driver installers."
    }
} else {
    $7zPath = $7zCmd.Source
}

$stagingRoot = Join-Path $env:TEMP ("BC_WiFi_BT_" + [guid]::NewGuid().ToString("N"))
$wifiStage = Join-Path $stagingRoot "Broadcom_WiFi_BCM94360CD"
$btStage = Join-Path $stagingRoot "Apple_Bluetooth_USB"
New-Item -ItemType Directory -Path $wifiStage -Force | Out-Null
New-Item -ItemType Directory -Path $btStage -Force | Out-Null

try {
    # 1. Stage Broadcom Wi-Fi (check $WinPEDriver$ first, then BroadcomWirelessWin8x64.exe)
    $winpeWifi = Get-ChildItem -Path $BootCampSourceDir -Recurse -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\$WinPEDriver\$' -and $_.Name -match 'BroadcomWireless|BroadcomNetwork' } |
        Select-Object -First 1

    if ($winpeWifi) {
        Write-Host "[WIFI] Copying pre-extracted `$WinPEDriver`$ directory from $($winpeWifi.FullName)..."
        Copy-Item -Path "$($winpeWifi.FullName)\*" -Destination $wifiStage -Recurse -Force
    } else {
        $wifiExe = Get-ChildItem -Path $BootCampSourceDir -Recurse -Filter "BroadcomWirelessWin8x64.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $wifiExe) {
            $wifiExe = Get-ChildItem -Path $BootCampSourceDir -Recurse -Filter "BroadcomWireless*x64*.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if (-not $wifiExe) {
            throw "Could not find Broadcom Wi-Fi driver package under $BootCampSourceDir"
        }
        Write-Host "[WIFI] Extracting $($wifiExe.FullName)..."
        & $7zPath x $wifiExe.FullName "-o$wifiStage" -y | Out-Null
    }

    $wifiInfs = Get-ChildItem -Path $wifiStage -Recurse -Filter "*.inf"
    if (-not $wifiInfs) {
        throw "No .inf files found after extracting Broadcom Wi-Fi package."
    }
    Write-Host "[WIFI] Verified INF(s): $(($wifiInfs | Select-Object -ExpandProperty Name) -join ', ')"

    # 2. Stage Apple/Broadcom Bluetooth (check $WinPEDriver$ first, then BroadcomBluetooth64.exe / AppleBluetoothInstaller64.exe)
    $winpeBt = Get-ChildItem -Path $BootCampSourceDir -Recurse -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\$WinPEDriver\$' -and $_.Name -match 'AppleBluetooth|BroadcomBluetooth' } |
        Select-Object -First 1

    if ($winpeBt) {
        Write-Host "[BLUETOOTH] Copying pre-extracted `$WinPEDriver`$ directory from $($winpeBt.FullName)..."
        Copy-Item -Path "$($winpeBt.FullName)\*" -Destination $btStage -Recurse -Force
    } else {
        $btExe = Get-ChildItem -Path $BootCampSourceDir -Recurse -Include "BroadcomBluetooth64.exe","AppleBluetoothInstaller64.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $btExe) {
            throw "Could not find Apple/Broadcom Bluetooth driver package under $BootCampSourceDir"
        }
        Write-Host "[BLUETOOTH] Extracting $($btExe.FullName)..."
        & $7zPath x $btExe.FullName "-o$btStage" -y | Out-Null
    }

    $btInfs = Get-ChildItem -Path $btStage -Recurse -Filter "*.inf"
    if (-not $btInfs) {
        throw "No .inf files found after extracting Bluetooth package."
    }
    Write-Host "[BLUETOOTH] Verified INF(s): $(($btInfs | Select-Object -ExpandProperty Name) -join ', ')"

    $outDir = Split-Path -Parent $OutputZip
    if (-not [string]::IsNullOrWhiteSpace($outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    if (Test-Path $OutputZip) {
        Remove-Item -Path $OutputZip -Force
    }

    Compress-Archive -Path "$stagingRoot\*" -DestinationPath $OutputZip -CompressionLevel Optimal
    $hash = (Get-FileHash -Path $OutputZip -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Host "`n[SUCCESS] Packaged Boot Camp Wi-Fi + Bluetooth drivers to:" -ForegroundColor Green
    Write-Host "  Path   : $OutputZip"
    Write-Host "  SHA256 : $hash"
}
finally {
    if (Test-Path $stagingRoot) {
        Remove-Item -Path $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
