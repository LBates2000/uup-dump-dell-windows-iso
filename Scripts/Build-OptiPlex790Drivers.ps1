<#
.SYNOPSIS
    Downloads, verifies, extracts, deduplicates, and formats 64-bit Dell OptiPlex 790 (04AD)
    motherboard drivers directly into ./Drivers for UUP/DISM slipstreaming.
.DESCRIPTION
    Queries Dell's static XML catalogs (DriverPackCatalog.cab and CatalogPC.cab) on downloads.dell.com
    to retrieve the Windows 7 Enterprise Driver CAB and newer Windows 8/8.1 x64 Dell Update Packages
    (DUPs) for System ID 04AD. Verifies file hashes, extracts packages headlessly (preferring 7-Zip
    for GitHub Actions runners), prunes 32-bit folders, deduplicates by PnP Hardware ID and DriverVer,
    and stages the resulting 64-bit drivers into Drivers/ and Drivers/MEI/.
#>
[CmdletBinding()]
param(
    [string]$SystemId = "04AD",
    [string]$OutputDriversDir = "$PSScriptRoot\..\Drivers",
    [string]$TempWorkDir = "$env:TEMP\OptiPlex790_DriverBuild"
)

$ErrorActionPreference = "Stop"
$BaseUrl = "https://downloads.dell.com"

# Target PnP Hardware IDs for OptiPlex 790 Motherboard (Q65 / Sandy Bridge)
$TargetHardwareIds = @(
    "PCI\VEN_8086&DEV_1C3A", # Intel Management Engine Interface (MEI - heci.inf)
    "PCI\VEN_8086&DEV_1C4C", # Intel Q65 Express Chipset LPC Controller
    "PCI\VEN_8086&DEV_1C22", # Intel 6 Series SMBus Controller
    "PCI\VEN_8086&DEV_1C24", # Intel 6 Series Thermal Subsystem
    "PCI\VEN_8086&DEV_1C02", # Intel 6 Series SATA AHCI Controller (RST)
    "PCI\VEN_8086&DEV_1C03", # Intel Mobile/Desktop SATA AHCI/RAID (RST)
    "PCI\VEN_8086&DEV_1502"  # Intel 82579LM Gigabit Network Connection
)

function Test-FileHashMatch {
    param([string]$FilePath, [string]$ExpectedHash)
    if ([string]::IsNullOrWhiteSpace($ExpectedHash)) { return $true }
    $algo = if ($ExpectedHash.Length -eq 64) { "SHA256" } elseif ($ExpectedHash.Length -eq 32) { "MD5" } else { return $true }
    $actual = (Get-FileHash -Path $FilePath -Algorithm $algo).Hash
    return ($actual -ieq $ExpectedHash)
}

function Expand-DellPackage {
    param(
        [string]$ArchivePath,
        [string]$DestinationDir
    )
    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null

    # Prefer 7-Zip for headless CI compatibility without GUI prompts
    $sevenZip = Get-Command "7z.exe" -ErrorAction SilentlyContinue
    if (-not $sevenZip -and (Test-Path "C:\Program Files\7-Zip\7z.exe")) {
        $sevenZip = Get-Item "C:\Program Files\7-Zip\7z.exe"
    }

    if ($ArchivePath -match "\.cab$" -and -not $sevenZip) {
        & expand.exe $ArchivePath -F:* $DestinationDir | Out-Null
        return
    }

    if ($sevenZip) {
        $7zPath = if ($sevenZip.Source) { $sevenZip.Source } else { $sevenZip.FullName }
        & $7zPath x $ArchivePath "-o$DestinationDir" -y | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
    }

    if ($ArchivePath -match "\.exe$") {
        $proc = Start-Process -FilePath $ArchivePath -ArgumentList "/s /e=`"$DestinationDir`"" -Wait -PassThru
        if ($proc.ExitCode -ne 0) {
            throw "Failed to extract DUP package: $ArchivePath (ExitCode: $($proc.ExitCode))"
        }
    } else {
        & expand.exe $ArchivePath -F:* $DestinationDir | Out-Null
    }
}

Write-Host "[1/6] Preparing directories..." -ForegroundColor Cyan
New-Item -ItemType Directory -Path $TempWorkDir, "$TempWorkDir\downloads", "$TempWorkDir\extracted" -Force | Out-Null
if (Test-Path $OutputDriversDir) { Remove-Item -Path $OutputDriversDir -Recurse -Force }
New-Item -ItemType Directory -Path $OutputDriversDir, "$OutputDriversDir\MEI" -Force | Out-Null

# ---------------------------------------------------------------------------
# 1. Fetch Dell DriverPackCatalog.cab (Enterprise Win7 x64 CAB for 04AD)
# ---------------------------------------------------------------------------
Write-Host "[2/6] Querying Dell DriverPackCatalog.cab for System ID $SystemId..." -ForegroundColor Cyan
$dpCab = Join-Path $TempWorkDir "DriverPackCatalog.cab"
$dpXml = Join-Path $TempWorkDir "DriverPackCatalog.xml"
Invoke-WebRequest -Uri "$BaseUrl/catalog/DriverPackCatalog.cab" -OutFile $dpCab -UseBasicParsing
& expand.exe $dpCab $dpXml | Out-Null

[xml]$dpDoc = Get-Content -Path $dpXml -Raw
$cabPackages = $dpDoc.DriverPackManifest.DriverPackage | Where-Object {
    ($_.SupportedSystems.Brand.Model.systemID -contains $SystemId) -and
    ($_.type -eq "Win")
}

foreach ($pkg in $cabPackages) {
    $relPath = $pkg.path.TrimStart("/")
    $url = "$BaseUrl/$relPath"
    $dest = Join-Path "$TempWorkDir\downloads" (Split-Path $relPath -Leaf)
    Write-Host "  Downloading Enterprise CAB: $(Split-Path $relPath -Leaf)..."
    Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing
    if (-not (Test-FileHashMatch -FilePath $dest -ExpectedHash $pkg.hashMD5)) {
        throw "Hash mismatch on $dest"
    }
    $extTarget = Join-Path "$TempWorkDir\extracted" ([IO.Path]::GetFileNameWithoutExtension($dest))
    Expand-DellPackage -ArchivePath $dest -DestinationDir $extTarget
}

# ---------------------------------------------------------------------------
# 2. Fetch Dell CatalogPC.cab (Win8 / Win8.1 x64 DUPs for 04AD)
# ---------------------------------------------------------------------------
Write-Host "[3/6] Querying Dell CatalogPC.cab for newer Win8/8.1 x64 DUPs ($SystemId)..." -ForegroundColor Cyan
$pcCab = Join-Path $TempWorkDir "CatalogPC.cab"
$pcXml = Join-Path $TempWorkDir "CatalogPC.xml"
Invoke-WebRequest -Uri "$BaseUrl/catalog/CatalogPC.cab" -OutFile $pcCab -UseBasicParsing
& expand.exe $pcCab $pcXml | Out-Null

[xml]$pcDoc = Get-Content -Path $pcXml -Raw
$dupPackages = $pcDoc.Manifest.SoftwareComponent | Where-Object {
    ($_.SupportedSystems.Brand.Model.systemID -contains $SystemId) -and
    ($_.ComponentType.value -eq "DRVR") -and
    ($_.path -match "\.exe$") -and
    ($_.SupportedOperatingSystems.OperatingSystem.osCode -match "WIN8|W81|W7P64|W864|W8164")
}

foreach ($dup in $dupPackages) {
    $relPath = $dup.path.TrimStart("/")
    $url = "$BaseUrl/$relPath"
    $dest = Join-Path "$TempWorkDir\downloads" (Split-Path $relPath -Leaf)
    Write-Host "  Downloading DUP: $(Split-Path $relPath -Leaf)..."
    Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing
    $expected = if ($dup.hashSHA256) { $dup.hashSHA256 } else { $dup.hashMD5 }
    if (-not (Test-FileHashMatch -FilePath $dest -ExpectedHash $expected)) {
        throw "Hash mismatch on $dest"
    }
    $extTarget = Join-Path "$TempWorkDir\extracted" ([IO.Path]::GetFileNameWithoutExtension($dest))
    Expand-DellPackage -ArchivePath $dest -DestinationDir $extTarget
}

# ---------------------------------------------------------------------------
# 3. Prune 32-bit (x86) Folders & Parse INF Metadata
# ---------------------------------------------------------------------------
Write-Host "[4/6] Pruning x86 directories and indexing x64 INFs..." -ForegroundColor Cyan
Get-ChildItem -Path "$TempWorkDir\extracted" -Directory -Recurse | Where-Object {
    $_.Name -match "^(x86|i386|win32|32bit)$"
} | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

$infRecords = @()
$allInfs = Get-ChildItem -Path "$TempWorkDir\extracted" -Filter "*.inf" -Recurse

foreach ($inf in $allInfs) {
    $content = Get-Content -Path $inf.FullName -Raw -ErrorAction SilentlyContinue
    if (-not $content) { continue }

    # Ensure 64-bit architecture decoration exists in INF
    if ($content -notmatch "(?i)ntamd64") { continue }

    # Parse DriverVer = MM/DD/YYYY,X.X.X.X
    $verString = "0.0.0.0"
    if ($content -match "(?im)^\s*DriverVer\s*=\s*\d{1,2}/\d{1,2}/\d{4}\s*,\s*([0-9\.]+)") {
        $verString = $matches[1]
    }
    try { $parsedVer = [version]$verString } catch { $parsedVer = [version]"0.0.0.0" }

    foreach ($hwid in $TargetHardwareIds) {
        if ($content -match [regex]::Escape($hwid)) {
            $infRecords += [PSCustomObject]@{
                HardwareId = $hwid
                InfName    = $inf.Name.ToLower()
                InfPath    = $inf.FullName
                SourceDir  = $inf.DirectoryName
                Version    = $parsedVer
                VerRaw     = $verString
            }
        }
    }
}

# ---------------------------------------------------------------------------
# 4. Deduplicate (Keep Highest Valid x64 DriverVer per Hardware ID)
# ---------------------------------------------------------------------------
Write-Host "[5/6] Deduplicating drivers by PnP Hardware ID..." -ForegroundColor Cyan
$selectedPackages = $infRecords |
    Group-Object HardwareId |
    ForEach-Object {
        $_.Group | Sort-Object Version -Descending | Select-Object -First 1
    }

$copiedDirs = @{}
$manifest = @()

foreach ($item in $selectedPackages) {
    $folderTag = ($item.InfName -replace "\.inf$", "") + "_" + $item.VerRaw
    $destFolder = if ($item.InfName -eq "heci.inf") {
        "$OutputDriversDir\MEI"
    } else {
        Join-Path $OutputDriversDir $folderTag
    }

    if (-not $copiedDirs.ContainsKey($item.SourceDir)) {
        New-Item -ItemType Directory -Path $destFolder -Force | Out-Null
        Copy-Item -Path "$($item.SourceDir)\*" -Destination $destFolder -Recurse -Force
        $copiedDirs[$item.SourceDir] = $destFolder
    }

    $manifest += [PSCustomObject]@{
        HardwareId     = $item.HardwareId
        InfFile        = $item.InfName
        DriverVersion  = $item.VerRaw
        StagedLocation = $copiedDirs[$item.SourceDir]
    }
}

# ---------------------------------------------------------------------------
# 5. Verify Required Drivers & Export Manifest
# ---------------------------------------------------------------------------
Write-Host "[6/6] Verifying extracted driver payload..." -ForegroundColor Cyan
$manifest | Format-Table -AutoSize
$manifest | Export-Csv -Path (Join-Path $OutputDriversDir "driver_manifest.csv") -NoTypeInformation

$meiInf = Join-Path "$OutputDriversDir\MEI" "heci.inf"
if (-not (Test-Path $meiInf)) {
    throw "CRITICAL: heci.inf (Intel MEI) was not found in Drivers\MEI! Aborting build."
} else {
    Write-Host "SUCCESS: Verified heci.inf in $OutputDriversDir\MEI and staged all motherboard drivers." -ForegroundColor Green
}
