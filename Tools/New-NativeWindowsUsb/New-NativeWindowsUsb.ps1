#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Creates a 100% native UEFI/GPT Windows bootable USB drive in either Two-Partition
    FAT32/NTFS (FAT32 Boot + NTFS Data) or Single-Partition FAT32 (+ .swm split) mode.
.DESCRIPTION
    Supports interactive GUI/menu selection (when launched via New-NativeWindowsUsb.cmd or with no parameters)
    as well as automated CLI execution via -IsoPath, -DiskNumber, -Layout, -SplitSizeMB, -Force, and -Eject.
    - TwoPartition (Default): Creates a 1024 MB FAT32 boot partition (\efi, \boot, \sources\boot.wim, bootmgr*)
      and an NTFS data partition holding the full unsplit install.wim / install.esd across the remaining drive space.
    - SingleFat32: Creates a single FAT32 partition (capped at 32 GB) and automatically splits install.wim >= 4 GB
      into .swm chunks (default 2048 MB) via native DISM.
.NOTES
    Version: v2026.12.29.6
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$IsoPath,

    [Parameter(Mandatory = $false)]
    [int]$DiskNumber = -1,

    [Parameter(Mandatory = $false)]
    [ValidateSet('TwoPartition', 'SingleFat32')]
    [string]$Layout,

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

$ScriptVersion = 'v2026.12.29.6'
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
    Write-Host "Found asset  : autounattend.xml (will stage onto USB)" -ForegroundColor DarkCyan
}
if ($HasOemFolder) {
    Write-Host "Found asset  : `$OEM`$ folder (will stage to \sources\`$OEM`$)" -ForegroundColor DarkCyan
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

# 3. Resolve Partition Layout (TwoPartition FAT32/NTFS vs SingleFat32)
if ([string]::IsNullOrWhiteSpace($Layout)) {
    Write-Host "`nSelect Partition Layout:" -ForegroundColor Cyan
    Write-Host "  [1] Two-Partition FAT32/NTFS (UEFI/GPT: 1 GB FAT32 Boot + Full NTFS Data - no WIM splitting needed) [Default]"
    Write-Host "  [2] Single-Partition FAT32 (UEFI/GPT: 100% FAT32 - splits install.wim >= 4 GB into $SplitSizeMB MB .swm chunks)"
    $layoutChoice = Read-Host "Enter choice [1/2] (Press Enter for 1)"
    if ([string]::IsNullOrWhiteSpace($layoutChoice) -or $layoutChoice.Trim() -eq '1') {
        $Layout = 'TwoPartition'
    } elseif ($layoutChoice.Trim() -eq '2') {
        $Layout = 'SingleFat32'
    } else {
        throw "Invalid layout selection '$layoutChoice'. Aborting."
    }
}
$layoutLabel = if ($Layout -eq 'TwoPartition') { 'TwoPartition (FAT32/NTFS)' } else { 'SingleFat32 (100% FAT32)' }
Write-Host "Layout Mode  : $layoutLabel" -ForegroundColor Cyan

$sizeGB = [math]::Round($targetDisk.Size / 1GB, 2)
if (-not $Force) {
    $confirm = Read-Host "`nWARNING: ALL DATA on Disk $($targetDisk.Number) ($($targetDisk.FriendlyName), $sizeGB GB) will be permanently erased! Type YES to continue"
    if ($confirm -cne 'YES') {
        Write-Host "Operation cancelled." -ForegroundColor Yellow
        exit 0
    }
} else {
    Write-Host "Target Disk  : Disk $($targetDisk.Number) ($($targetDisk.FriendlyName), $sizeGB GB) [-Force specified]" -ForegroundColor Yellow
}

# 4. Wipe USB drive and ensure GPT partition table
Write-Host "`nWiping Disk $($targetDisk.Number) and configuring GPT ($layoutLabel)..." -ForegroundColor Cyan
Clear-Disk -Number $targetDisk.Number -RemoveData -RemoveOEM -Confirm:$false -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500

$refreshedDisk = Get-Disk -Number $targetDisk.Number
if ($refreshedDisk.PartitionStyle -eq 'RAW') {
    Initialize-Disk -Number $targetDisk.Number -PartitionStyle GPT
} elseif ($refreshedDisk.PartitionStyle -ne 'GPT') {
    Set-Disk -Number $targetDisk.Number -PartitionStyle GPT
}

$cleanLabel = if ($VolumeLabel.Length -gt 11) { $VolumeLabel.Substring(0, 11) } else { $VolumeLabel }
$bootDriveLetter = $null
$dataDriveLetter = $null

if ($Layout -eq 'TwoPartition') {
    # Partition 1: 1024 MB FAT32 Boot Partition (holds \efi, \boot, \sources\boot.wim, bootmgr*)
    $bootPart = New-Partition -DiskNumber $targetDisk.Number -Size 1024MB -AssignDriveLetter
    Format-Volume -Partition $bootPart -FileSystem FAT32 -NewFileSystemLabel "BOOT-UEFI" -Confirm:$false | Out-Null
    $bootDriveLetter = $bootPart.DriveLetter

    # Partition 2: Remaining space formatted as NTFS (holds full ISO contents including >4 GB install.wim/esd)
    $dataPart = New-Partition -DiskNumber $targetDisk.Number -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $dataPart -FileSystem NTFS -NewFileSystemLabel $cleanLabel -Confirm:$false | Out-Null
    $dataDriveLetter = $dataPart.DriveLetter

    Write-Host "Created Boot Partition : ${bootDriveLetter}: (1024 MB FAT32)" -ForegroundColor DarkGray
    Write-Host "Created Data Partition : ${dataDriveLetter}: (NTFS, full remaining capacity)" -ForegroundColor DarkGray
} else {
    # Single-Partition FAT32 (capped at 32 GB for Windows native FAT32 support)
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

    $partition = New-Partition @partParams
    Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel $cleanLabel -Confirm:$false | Out-Null
    $dataDriveLetter = $partition.DriveLetter
    $bootDriveLetter = $dataDriveLetter
}

$bootDst = "${bootDriveLetter}:"
$dataDst = "${dataDriveLetter}:"

# 5. Mount ISO, copy files according to layout, stage assets, and verify SHA-256 hashes
$iso = Mount-DiskImage -ImagePath $IsoPath -PassThru
try {
    $src     = "$((Get-Volume -DiskImage $iso).DriveLetter):"
    $wimPath = Join-Path $src "sources\install.wim"
    $esdPath = Join-Path $src "sources\install.esd"
    $isSplit = $false

    if ($Layout -eq 'TwoPartition') {
        # Populate FAT32 boot partition with UEFI/BIOS boot files + sources\boot.wim
        Write-Host "Copying UEFI boot files and sources\boot.wim to $bootDst (FAT32)..." -ForegroundColor Cyan
        foreach ($bootFolder in @('boot', 'efi')) {
            $srcFolder = Join-Path $src $bootFolder
            if (Test-Path -LiteralPath $srcFolder -PathType Container) {
                robocopy "$srcFolder" "$bootDst\$bootFolder" /E | Out-Null
                if ($LASTEXITCODE -ge 8) { throw "Robocopy failed copying $bootFolder to $bootDst (exit code $LASTEXITCODE)." }
            }
        }
        foreach ($bootFile in @('bootmgr', 'bootmgr.efi')) {
            $srcFile = Join-Path $src $bootFile
            if (Test-Path -LiteralPath $srcFile -PathType Leaf) {
                Copy-Item -LiteralPath $srcFile -Destination "$bootDst\$bootFile" -Force
            }
        }
        $srcBootWim = Join-Path $src "sources\boot.wim"
        if (-not (Test-Path -LiteralPath $srcBootWim -PathType Leaf)) {
            throw "Could not find sources\boot.wim inside the selected ISO."
        }
        New-Item -ItemType Directory -Path "$bootDst\sources" -Force | Out-Null
        Copy-Item -LiteralPath $srcBootWim -Destination "$bootDst\sources\boot.wim" -Force

        # Copy complete ISO contents (including unsplit >4 GB install.wim / install.esd) to NTFS partition
        Write-Host "Copying full Windows setup files to $dataDst (NTFS)..." -ForegroundColor Cyan
        robocopy "$src\" "$dataDst\" /E | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Robocopy failed copying setup files to $dataDst (exit code $LASTEXITCODE)." }
    } else {
        # SingleFat32 layout: split install.wim >= 4 GB into .swm chunks
        if (Test-Path -LiteralPath $wimPath) {
            $wimSize = (Get-Item -LiteralPath $wimPath).Length
            if ($wimSize -ge 4GB) {
                $isSplit = $true
                Write-Host "Copying setup files (excluding install.wim) to $dataDst..." -ForegroundColor Cyan
                robocopy "$src\" "$dataDst\" /E /XF install.wim | Out-Null
                if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }

                Write-Host "Splitting $([math]::Round($wimSize / 1GB, 2)) GB install.wim into $SplitSizeMB MB .swm chunks on $dataDst..." -ForegroundColor Cyan
                dism /Split-Image /ImageFile:"$wimPath" /SWMFile:"$dataDst\sources\install.swm" /FileSize:$SplitSizeMB
                if ($LASTEXITCODE -ne 0) { throw "DISM /Split-Image failed with exit code $LASTEXITCODE." }
            } else {
                Write-Host "Copying all setup files to $dataDst..." -ForegroundColor Cyan
                robocopy "$src\" "$dataDst\" /E | Out-Null
                if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }
            }
        } elseif (Test-Path -LiteralPath $esdPath) {
            $esdSize = (Get-Item -LiteralPath $esdPath).Length
            if ($esdSize -ge 4GB) {
                throw "sources\install.esd is $([math]::Round($esdSize / 1GB, 2)) GB (>= 4 GB FAT32 limit). Re-run using -Layout TwoPartition instead."
            }
            Write-Host "Copying all setup files (install.esd) to $dataDst..." -ForegroundColor Cyan
            robocopy "$src\" "$dataDst\" /E | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE." }
        } else {
            throw "Could not find sources\install.wim or sources\install.esd inside the selected ISO."
        }
    }

    # 6. Optional post-copy staging (autounattend.xml and $OEM$)
    if ($HasAutoUnattend) {
        # In TwoPartition mode, stage autounattend.xml on both Boot (WinPE phase) and Data partitions so Setup finds it regardless
        $unattendTargets = if ($Layout -eq 'TwoPartition') { @($bootDst, $dataDst) } else { @($dataDst) }
        foreach ($tRoot in $unattendTargets) {
            Write-Host "Staging autounattend.xml to $tRoot\autounattend.xml..." -ForegroundColor Cyan
            Copy-Item -LiteralPath $LocalAutoUnattend -Destination "$tRoot\autounattend.xml" -Force
        }
    }
    if ($HasOemFolder) {
        $dstOem = "$dataDst\sources\`$OEM`$"
        Write-Host "Staging `$OEM`$ folder to $dstOem..." -ForegroundColor Cyan
        robocopy "$LocalOemFolder" "$dstOem" /E | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Robocopy failed while copying `$OEM`$ folder (exit code $LASTEXITCODE)." }
    }

    # Flush file system write caches before verification so hashes read directly from USB media
    Write-Host "`nFlushing write cache..." -ForegroundColor DarkGray
    Write-VolumeCache -DriveLetter $bootDriveLetter
    if ($dataDriveLetter -ne $bootDriveLetter) {
        Write-VolumeCache -DriveLetter $dataDriveLetter
    }

    # 7. Post-copy SHA-256 verification pass
    if (-not $SkipVerify) {
        Write-Host "Running post-copy SHA-256 verification pass..." -ForegroundColor Cyan

        # Verify boot.wim on boot partition (and data partition if TwoPartition)
        $srcBootWim = Join-Path $src "sources\boot.wim"
        if (Test-Path -LiteralPath $srcBootWim) {
            $hSrcBoot = (Get-FileHash -LiteralPath $srcBootWim -Algorithm SHA256).Hash
            $bootWimTargets = if ($Layout -eq 'TwoPartition') { @("$bootDst\sources\boot.wim", "$dataDst\sources\boot.wim") } else { @("$dataDst\sources\boot.wim") }
            foreach ($bwTarget in $bootWimTargets) {
                $hDstBoot = (Get-FileHash -LiteralPath $bwTarget -Algorithm SHA256).Hash
                if ($hSrcBoot -ne $hDstBoot) {
                    throw "SHA-256 mismatch on $bwTarget! Expected $hSrcBoot, got $hDstBoot"
                }
                Write-Host ("  [OK] {0,-26} -> {1}" -f $bwTarget, $hDstBoot) -ForegroundColor Green
            }
        }

        if ($isSplit) {
            # Verify generated .swm chunks are readable, non-empty, and report their SHA-256 hashes + total size
            $swmFiles = @(Get-ChildItem -LiteralPath "$dataDst\sources" -Filter "install*.swm" | Sort-Object Name)
            if ($swmFiles.Count -lt 2) {
                throw "Expected multiple split .swm files on $dataDst\sources, found $($swmFiles.Count)."
            }
            $totalSwmBytes = 0L
            foreach ($swm in $swmFiles) {
                if ($swm.Length -le 0 -or $swm.Length -ge 4GB) {
                    throw "Invalid .swm file size for $($swm.Name): $($swm.Length) bytes."
                }
                $totalSwmBytes += $swm.Length
                $hSwm = (Get-FileHash -LiteralPath $swm.FullName -Algorithm SHA256).Hash
                $swmMB = [math]::Round($swm.Length / 1MB, 1)
                Write-Host ("  [OK] {0}\sources\{1,-13} ({2,6} MB) -> {3}" -f $dataDst, $swm.Name, $swmMB, $hSwm) -ForegroundColor Green
            }
            Write-Host ("       Split set verified: {0} chunks totaling {1} GB (source install.wim: {2} GB)" -f `
                $swmFiles.Count, [math]::Round($totalSwmBytes / 1GB, 2), [math]::Round($wimSize / 1GB, 2)) -ForegroundColor DarkGray
        } elseif (Test-Path -LiteralPath $wimPath) {
            $hSrc = (Get-FileHash -LiteralPath $wimPath -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath "$dataDst\sources\install.wim" -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on $dataDst\sources\install.wim!" }
            Write-Host ("  [OK] {0}\sources\install.wim   -> {1}" -f $dataDst, $hDst) -ForegroundColor Green
        } elseif (Test-Path -LiteralPath $esdPath) {
            $hSrc = (Get-FileHash -LiteralPath $esdPath -Algorithm SHA256).Hash
            $hDst = (Get-FileHash -LiteralPath "$dataDst\sources\install.esd" -Algorithm SHA256).Hash
            if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on $dataDst\sources\install.esd!" }
            Write-Host ("  [OK] {0}\sources\install.esd   -> {1}" -f $dataDst, $hDst) -ForegroundColor Green
        }

        if ($HasAutoUnattend) {
            $hSrc = (Get-FileHash -LiteralPath $LocalAutoUnattend -Algorithm SHA256).Hash
            $unattendTargets = if ($Layout -eq 'TwoPartition') { @("$bootDst\autounattend.xml", "$dataDst\autounattend.xml") } else { @("$dataDst\autounattend.xml") }
            foreach ($uTarget in $unattendTargets) {
                $hDst = (Get-FileHash -LiteralPath $uTarget -Algorithm SHA256).Hash
                if ($hSrc -ne $hDst) { throw "SHA-256 mismatch on $uTarget!" }
                Write-Host ("  [OK] {0,-26} -> {1}" -f $uTarget, $hDst) -ForegroundColor Green
            }
        }

        if ($HasOemFolder) {
            $oemSrcFiles = @(Get-ChildItem -LiteralPath $LocalOemFolder -Recurse -File)
            foreach ($f in $oemSrcFiles) {
                $rel = $f.FullName.Substring($LocalOemFolder.Length)
                $dstFile = Join-Path "$dataDst\sources\`$OEM`$" $rel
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

if ($Layout -eq 'TwoPartition') {
    Write-Host "`nSuccess! Native Two-Partition FAT32/NTFS UEFI/GPT Windows USB ($ScriptVersion) is ready ($bootDst FAT32 Boot + $dataDst NTFS Data)" -ForegroundColor Green
} else {
    Write-Host "`nSuccess! Native Single-Partition FAT32 UEFI/GPT Windows USB ($ScriptVersion) is ready at $dataDst" -ForegroundColor Green
}

# 8. Safe eject (automatic if -Eject specified, otherwise interactive prompt)
$doEject = $false
if ($Eject) {
    $doEject = $true
} elseif (-not $Force) {
    $ejectChoice = Read-Host "`nSafely eject Disk $($targetDisk.Number) ($($targetDisk.FriendlyName)) now? [Y/n]"
    if ([string]::IsNullOrWhiteSpace($ejectChoice) -or $ejectChoice -match '^(y|yes)$') {
        $doEject = $true
    }
}

if ($doEject) {
    try {
        $shellApp  = New-Object -ComObject Shell.Application
        $driveItem = $shellApp.Namespace(17).ParseName($bootDst)
        if ($null -ne $driveItem) {
            $driveItem.InvokeVerb("Eject")
            Start-Sleep -Seconds 2
            Write-Host "Eject command sent to Disk $($targetDisk.Number). It is safe to unplug the USB drive." -ForegroundColor Green
        } else {
            Write-Warning "Could not locate $bootDst in Shell namespace; please eject manually via the system tray."
        }
    }
    catch {
        Write-Warning "Safe eject encountered an issue ($($_.Exception.Message)). Please eject via the system tray."
    }
}
