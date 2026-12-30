#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Creates a 100% native, single-partition FAT32 UEFI/GPT Windows bootable USB drive.
.DESCRIPTION
    Supports interactive GUI/menu selection (when launched via New-NativeWindowsUsb.cmd or with no parameters)
    as well as automated CLI execution via -IsoPath, -DiskNumber, -SplitSizeMB, -Force, and -Eject.
    Automatically splits install.wim >= 4 GB into .swm chunks (default 2048 MB), stages local autounattend.xml
    and $OEM$ assets, runs a post-copy SHA-256 verification pass, flushes write caches, and safely ejects the USB drive.
.NOTES
    Version: v2026.12.29.4
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$IsoPath,

    [Parameter(Mandatory = $false)]
    [int]$DiskNumber = -1,

    [Parameter(Mandatory = $false)]
    [string]$VolumeLabel = 'ESD-USB',

    [Parameter(Mandatory = $false)]
    [ValidateRange(64, 4090)]
    [int]$SplitSizeMB = 2048,

    [Parameter(Mandatory = $false)]
    [switch]$Force,

    [Parameter(Mandatory = $false)]
    [switch]$Eject,

    [Parameter(Mandatory = $false)]
    [switch]$SkipVerify
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptVersion = 'v2026.12.29.4'
$ScriptDir     = $PSScriptRoot

Write-Host "=== Native UEFI/GPT Windows USB Creator ($ScriptVersion) ===`n" -ForegroundColor Cyan

# 1. Resolve ISO Path (CLI parameter or native Windows File Explorer dialog)
if ([string]::IsNullOrWhiteSpace($IsoPath)) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title  = "Select Windows ISO File ($ScriptVersion)"
    $dialog.Filter = "ISO Disk Images (*.iso)|*.iso|All Files (*.*)|*.*"

    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        Write-Host "No ISO selected. Exiting." -ForegroundColor Yellow
        exit 0
    }
    $IsoPath = $dialog.FileName
}

if (-not (Test-Path -LiteralPath $IsoPath -PathType Leaf)) {
    throw "ISO file not found: $IsoPath"
}
$IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path
Write-Host "Selected ISO : $IsoPath" -ForegroundColor Cyan

# Check for optional post-copy assets alongside the script
$LocalAutoUnattend = Join-Path $ScriptDir 'autounattend.xml'
$LocalOemFolder    = Join-Path $ScriptDir '$OEM$'
$HasAutoUnattend   = Test-Path -LiteralPath $LocalAutoUnattend -PathType Leaf
$HasOemFolder      = Test-Path -LiteralPath $LocalOemFolder -PathType Container

if ($HasAutoUnattend) {
    Write-Host "Found asset  : autounattend.xml (will copy to USB root)" -ForegroundColor DarkCyan
}
if ($HasOemFolder) {
    Write-Host "Found asset  : `$OEM`$ folder (will copy to USB \sources\`$OEM`$)" -ForegroundColor DarkCyan
}
Write-Host ""

# 2. Detect connected USB drives and resolve target disk
$usbDisks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.Size -gt 0 })
if ($usbDisks.Count -eq 0) {
    throw "No USB storage devices detected. Plug in a USB drive and try again."
}

$targetDisk = $null
if ($DiskNumber -ge 0) {
    $targetDisk = $usbDisks | Where-Object { $_.Number -eq $DiskNumber } | Select-Object -First 1
    if ($null -eq $targetDisk) {
        $allMatch = Get-Disk -Number $DiskNumber -ErrorAction SilentlyContinue
        if ($null -ne $allMatch) {
            throw "Disk $DiskNumber ($($allMatch.FriendlyName)) has BusType '$($allMatch.BusType)', not 'USB'. Aborting for safety."
        }
        throw "USB Disk $DiskNumber was not found."
    }
} else {
    Write-Host "Detected USB Drives:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $usbDisks.Count; $i++) {
        $d = $usbDisks[$i]
        $sizeGB = [math]::Round($d.Size / 1GB, 2)
        Write-Host ("  [{0}] Disk {1} - {2} ({3} GB)" -f ($i + 1), $d.Number, $d.FriendlyName, $sizeGB)
    }

    $selection = Read-Host "`nEnter the number of the USB drive to ERASE and format (1-$($usbDisks.Count))"
    if ($selection -notmatch '^\d+$' -or [int]$selection -lt 1 -or [int]$selection -gt $usbDisks.Count) {
        throw "Invalid selection. Aborting."
    }
    $targetDisk = $usbDisks[[int]$selection - 1]
}

$sizeGB = [math]::Round($targetDisk.Size / 1GB, 2)
if (-not $Force) {
    $confirm = Read-Host "WARNING: ALL DATA on Disk $($targetDisk.Number) ($($targetDisk.FriendlyName), $sizeGB GB) will be permanently erased! Type YES to continue"
    if ($confirm -cne 'YES') {
        Write-Host "Operation cancelled." -ForegroundColor Yellow
        exit 0
    }
} else {
    Write-Host "Target Disk  : Disk $($targetDisk.Number) ($($targetDisk.FriendlyName), $sizeGB GB) [-Force specified]" -ForegroundColor Yellow
}

# 3. Wipe USB drive, ensure GPT partition style, and format as single FAT32 partition (capped at 32 GB for native FAT32 support)
Write-Host "`nWiping and formatting Disk $($targetDisk.Number) as GPT + FAT32..." -ForegroundColor Cyan
Clear-Disk -Number $targetDisk.Number -RemoveData -RemoveOEM -Confirm:$false -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500

$refreshedDisk = Get-Disk -Number $targetDisk.Number
if ($refreshedDisk.PartitionStyle -eq 'RAW') {
    Initialize-Disk -Number $targetDisk.Number -PartitionStyle GPT
} elseif ($refreshedDisk.PartitionStyle -ne 'GPT') {
    Set-Disk -Number $targetDisk.Number -PartitionStyle GPT
}

$partParams = @{
    DiskNumber        = $targetDisk.Number
    AssignDriveLetter = $true
}
if ($targetDisk.Size -gt 32GB) {
    $partParams['Size'] = 32GB
    Write-Host "Drive is larger than 32 GB; sizing FAT32 partition to 32 GB (Windows native FAT32 limit)." -ForegroundColor DarkGray
} else {
    $partParams['UseMaximumSize'] = $true
}

$cleanLabel = if ($VolumeLabel.Length -gt 11) { $VolumeLabel.Substring(0, 11) } else { $VolumeLabel }
$partition = New-Partition @partParams
Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel $cleanLabel -Confirm:$false | Out-Null
$dstDriveLetter = $partition.DriveLetter
$dst = "${dstDriveLetter}:"

# 4. Mount ISO, copy files, split install.wim if >= 4 GB, and verify SHA-256 hashes
$iso = Mount-DiskImage -ImagePath $IsoPath -PassThru
try {
    $src     = "$((Get-Volume -DiskImage $iso).DriveLetter):"
    $wimPath = Join-Path $src "sources\install.wim"
    $esdPath = Join-Path $src "sources\install.esd"
    $isSplit = $false

    if (Test-Path -LiteralPath $wimPath) {
        $wimSize = (Get-Item -LiteralPath $wimPath).Length
        if ($wimSize -ge 4GB) {
            $isSplit = $true
            Write-Host "Copying setup files (excluding install.wim) to $dst..." -ForegroundColor Cyan
            robocopy "$src\" "$dst\" /E /XF install.wim | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }

            Write-Host "Splitting $([math]::Round($wimSize / 1GB, 2)) GB install.wim into $SplitSizeMB MB .swm chunks on $dst..." -ForegroundColor Cyan
            dism /Split-Image /ImageFile:"$wimPath" /SWMFile:"$dst\sources\install.swm" /FileSize:$SplitSizeMB
            if ($LASTEXITCODE -ne 0) { throw "DISM /Split-Image failed with exit code $LASTEXITCODE." }
        } else {
            Write-Host "Copying all setup files to $dst..." -ForegroundColor Cyan
            robocopy "$src\" "$dst\" /E | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }
        }
    } elseif (Test-Path -LiteralPath $esdPath) {
        $esdSize = (Get-Item -LiteralPath $esdPath).Length
        if ($esdSize -ge 4GB) {
            throw "sources\install.esd is $([math]::Round($esdSize / 1GB, 2)) GB (>= 4 GB FAT32 limit) and cannot be split directly without converting to WIM first."
        }
        Write-Host "Copying all setup files (install.esd) to $dst..." -ForegroundColor Cyan
        robocopy "$src\" "$dst\" /E | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }
    } else {
        throw "Could not find sources\install.wim or sources\install.esd inside the selected ISO."
    }

    # 5. Optional post-copy staging (autounattend.xml and $OEM$)
    if ($HasAutoUnattend) {
        Write-Host "Staging autounattend.xml to $dst\autounattend.xml..." -ForegroundColor Cyan
        Copy-Item -LiteralPath $LocalAutoUnattend -Destination "$dst\autounattend.xml" -Force
    }
    if ($HasOemFolder) {
        $dstOem = "$dst\sources\`$OEM`$"
        Write-Host "Staging `$OEM`$ folder to $dstOem..." -ForegroundColor Cyan
        robocopy "$LocalOemFolder" "$dstOem" /E | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Robocopy failed while copying `$OEM`$ folder (exit code $LASTEXITCODE)." }
    }

    # Flush file system write cache before verification so hashes read directly from USB media
    Write-Host "`nFlushing write cache to $dst..." -ForegroundColor DarkGray
    Write-VolumeCache -DriveLetter $dstDriveLetter

    # 6. Post-copy SHA-256 verification pass
    if (-not $SkipVerify) {
        Write-Host "Running post-copy SHA-256 verification pass..." -ForegroundColor Cyan

        # Verify boot.wim source vs destination
        $srcBootWim = Join-Path $src "sources\boot.wim"
        $dstBootWim = Join-Path $dst "sources\boot.wim"
        if ((Test-Path -LiteralPath $srcBootWim) -and (Test-Path -LiteralPath $dstBootWim)) {
            $hSrc = (Get-FileHash -LiteralPath $srcBootWim -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath $dstBootWim -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) {
                throw "SHA-256 mismatch on sources\boot.wim! Expected $hSrc, got $hDst"
            }
            Write-Host "  [OK] sources\boot.wim      -> $hDst" -ForegroundColor Green
        }

        if ($isSplit) {
            # Verify generated .swm chunks are readable, non-empty, and report their SHA-256 hashes + total size
            $swmFiles = @(Get-ChildItem -LiteralPath "$dst\sources" -Filter "install*.swm" | Sort-Object Name)
            if ($swmFiles.Count -lt 2) {
                throw "Expected multiple split .swm files on $dst\sources, found $($swmFiles.Count)."
            }
            $totalSwmBytes = 0L
            foreach ($swm in $swmFiles) {
                if ($swm.Length -le 0 -or $swm.Length -ge 4GB) {
                    throw "Invalid .swm file size for $($swm.Name): $($swm.Length) bytes."
                }
                $totalSwmBytes += $swm.Length
                $hSwm = (Get-FileHash -LiteralPath $swm.FullName -Algorithm SHA256).Hash
                $swmMB = [math]::Round($swm.Length / 1MB, 1)
                Write-Host ("  [OK] sources\{0,-13} ({1,6} MB) -> {2}" -f $swm.Name, $swmMB, $hSwm) -ForegroundColor Green
            }
            Write-Host ("       Split set verified: {0} chunks totaling {1} GB (source install.wim: {2} GB)" -f `
                $swmFiles.Count, [math]::Round($totalSwmBytes / 1GB, 2), [math]::Round($wimSize / 1GB, 2)) -ForegroundColor DarkGray
        } elseif (Test-Path -LiteralPath $wimPath) {
            $hSrc = (Get-FileHash -LiteralPath $wimPath -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath "$dst\sources\install.wim" -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on sources\install.wim!" }
            Write-Host "  [OK] sources\install.wim   -> $hDst" -ForegroundColor Green
        } elseif (Test-Path -LiteralPath $esdPath) {
            $hSrc = (Get-FileHash -LiteralPath $esdPath -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath "$dst\sources\install.esd" -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on sources\install.esd!" }
            Write-Host "  [OK] sources\install.esd   -> $hDst" -ForegroundColor Green
        }

        if ($HasAutoUnattend) {
            $hSrc = (Get-FileHash -LiteralPath $LocalAutoUnattend -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath "$dst\autounattend.xml" -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on autounattend.xml!" }
            Write-Host "  [OK] autounattend.xml      -> $hDst" -ForegroundColor Green
        }

        if ($HasOemFolder) {
            $oemSrcFiles = @(Get-ChildItem -LiteralPath $LocalOemFolder -Recurse -File)
            foreach ($f in $oemSrcFiles) {
                $rel = $f.FullName.Substring($LocalOemFolder.Length)
                $dstFile = Join-Path "$dst\sources\`$OEM`$" $rel
                if (-not (Test-Path -LiteralPath $dstFile -PathType Leaf)) {
                    throw "Missing staged `$OEM`$ file on USB: $dstFile"
                }
                $hSrc = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
                $hDst = (Get-FileHash -LiteralPath $dstFile -Algorithm SHA256).Hash
                if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on `$OEM`$ file: $rel" }
            }
            Write-Host "  [OK] `$OEM`$ staged files    -> Verified $($oemSrcFiles.Count) file(s)" -ForegroundColor Green
        }
    }
}
finally {
    Dismount-DiskImage -ImagePath $iso.ImagePath | Out-Null
}

Write-Host "`nSuccess! Native single-partition FAT32 Windows USB ($ScriptVersion) is ready at $dst" -ForegroundColor Green

# 7. Safe eject (automatic if -Eject specified, otherwise interactive prompt)
$doEject = $false
if ($Eject) {
    $doEject = $true
} elseif (-not $Force) {
    $ejectChoice = Read-Host "`nSafely eject $dst ($($targetDisk.FriendlyName)) now? [Y/n]"
    if ([string]::IsNullOrWhiteSpace($ejectChoice) -or $ejectChoice -match '^(y|yes)$') {
        $doEject = $true
    }
}

if ($doEject) {
    try {
        $shellApp  = New-Object -ComObject Shell.Application
        $driveItem = $shellApp.Namespace(17).ParseName($dst)
        if ($null -ne $driveItem) {
            $driveItem.InvokeVerb("Eject")
            Start-Sleep -Seconds 2
            Write-Host "Eject command sent to $dst. It is safe to unplug the USB drive." -ForegroundColor Green
        } else {
            Write-Warning "Could not locate $dst in Shell namespace; please eject manually via the system tray."
        }
    }
    catch {
        Write-Warning "Safe eject encountered an issue ($($_.Exception.Message)). Please eject $dst via the system tray."
    }
}
