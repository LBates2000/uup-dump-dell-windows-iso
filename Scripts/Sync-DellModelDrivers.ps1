<#
.SYNOPSIS
    Downloads, verifies, extracts, deduplicates, and stages x64 drivers for a target Dell model
    using Dell's static CatalogPC.cab catalog and local DriverCache add-on directories.

.NOTES
    File: Scripts\Sync-DellModelDrivers.ps1
    Version: 2026.12.24.8
    Updated: 2026-12-24
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("optiplex-790", "precision-3630", "precision-3620", "xps-8900", "xps-15-9575", "latitude-e7440", "latitude-e6530")]
    [string]$DellModel,

    [Parameter(Mandatory = $false)]
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,

    [Parameter(Mandatory = $false)]
    [switch]$DownloadOnly,

    [Parameter(Mandatory = $false)]
    [switch]$ForceRefresh
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScriptVersion = "2026.12.24.8"
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host " Script File Version : Scripts\Sync-DellModelDrivers.ps1 v$ScriptVersion" -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan

$ModelsDir        = Join-Path $RepoRoot "Models"
$DriverCacheRoot  = Join-Path $RepoRoot "DriverCache"
$CatalogCacheDir  = Join-Path $DriverCacheRoot "_Catalog"
$SharedAddonsDir  = Join-Path $DriverCacheRoot "_SharedAddons"
$ModelConfigPath  = Join-Path (Join-Path $ModelsDir $DellModel) "drivers.json"

if (-not (Test-Path -LiteralPath $ModelConfigPath)) {
    throw "Model configuration not found: $ModelConfigPath"
}

$ModelConfig = Get-Content -LiteralPath $ModelConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

$ModelCacheDir      = Join-Path $DriverCacheRoot $DellModel
$DownloadsDir       = Join-Path $ModelCacheDir "Downloads"
$ExtractedDir       = Join-Path $ModelCacheDir "Extracted"
$DismReadyDir       = Join-Path $ModelCacheDir "DISM_Ready"
$SupersededDir      = Join-Path $ModelCacheDir "Superseded_Old"
$AddonStagingDir    = Join-Path $ModelCacheDir "Addon"
$InventoryCsvPath   = Join-Path $ModelCacheDir "driver_inventory.csv"

foreach ($dir in @($CatalogCacheDir, $SharedAddonsDir, $DownloadsDir, $ExtractedDir, $DismReadyDir, $SupersededDir, $AddonStagingDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

$displayName = if ($null -ne $ModelConfig.PSObject.Properties["displayName"] -and -not [string]::IsNullOrWhiteSpace($ModelConfig.displayName)) {
    $ModelConfig.displayName
}
elseif ($null -ne $ModelConfig.PSObject.Properties["modelName"] -and -not [string]::IsNullOrWhiteSpace($ModelConfig.modelName)) {
    $ModelConfig.modelName
}
else {
    $DellModel
}

$officialWin11 = $false
if ($null -ne $ModelConfig.PSObject.Properties["officialWin11Support"]) {
    $officialWin11 = [bool]$ModelConfig.officialWin11Support
}
elseif ($null -ne $ModelConfig.PSObject.Properties["windows11Supported"]) {
    $officialWin11 = [bool]$ModelConfig.windows11Supported
}
else {
    $officialWin11 = ($DellModel -eq "precision-3630")
}

Write-Host "=== Sync-DellModelDrivers: $displayName [$DellModel] ===" -ForegroundColor Cyan
if (-not $officialWin11) {
    Write-Warning "Dell does not officially support Windows 11 on $DellModel; staging legacy/Win10 x64 drivers for bypass slipstreaming."
}

function Get-CatalogXmlDocument {
    param(
        [string]$CacheDir,
        [switch]$Refresh
    )

    $cabUrl  = "https://downloads.dell.com/catalog/CatalogPC.cab"
    $cabPath = Join-Path $CacheDir "CatalogPC.cab"
    $xmlPath = Join-Path $CacheDir "CatalogPC.xml"

    $needDownload = $Refresh -or (-not (Test-Path -LiteralPath $cabPath)) -or (((Get-Date) - (Get-Item -LiteralPath $cabPath).LastWriteTime).TotalHours -gt 24)
    if ($needDownload) {
        Write-Host "[Catalog] Downloading CatalogPC.cab from $cabUrl ..." -ForegroundColor Yellow
        Invoke-WebRequest -Uri $cabUrl -OutFile $cabPath -UseBasicParsing
        if (Test-Path -LiteralPath $xmlPath) {
            Remove-Item -LiteralPath $xmlPath -Force
        }
    }

    if (-not (Test-Path -LiteralPath $xmlPath)) {
        Write-Host "[Catalog] Expanding CatalogPC.cab -> CatalogPC.xml ..." -ForegroundColor Yellow
        $proc = Start-Process -FilePath "expand.exe" -ArgumentList @("`"$cabPath`"", "`"$xmlPath`"") -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -ne 0 -or (-not (Test-Path -LiteralPath $xmlPath))) {
            throw "Failed to expand CatalogPC.cab -> $xmlPath (ExitCode: $($proc.ExitCode))"
        }
    }

    Write-Host "[Catalog] Loading CatalogPC.xml ..." -ForegroundColor DarkGray
    [xml]$xmlDoc = Get-Content -LiteralPath $xmlPath -Raw -Encoding UTF8
    return $xmlDoc
}

function Resolve-DellDriverUrl {
    param(
        [Parameter(Mandatory = $true)]
        [xml]$CatalogXml,

        [Parameter(Mandatory = $true)]
        [string]$DellDriverId,

        [Parameter(Mandatory = $false)]
        [string]$FallbackRelativePath = ""
    )

    $baseHost = "https://downloads.dell.com"
    if ($CatalogXml.Manifest -and $CatalogXml.Manifest.baseLocation) {
        $loc = $CatalogXml.Manifest.baseLocation.TrimEnd("/")
        if ($loc -match "^https?://") {
            $baseHost = $loc
        }
        else {
            $baseHost = "https://$loc"
        }
    }

    $targetIdUpper = $DellDriverId.Trim().ToUpperInvariant()
    $matchedComponent = $null

    foreach ($comp in $CatalogXml.Manifest.SoftwareComponent) {
        $compReleaseId = if ($comp.releaseID) { $comp.releaseID.Trim().ToUpperInvariant() } else { "" }
        $compPath      = if ($comp.path) { $comp.path.Trim() } else { "" }

        if ($compReleaseId -eq $targetIdUpper -or ($compPath -match "(?i)/$targetIdUpper/")) {
            $matchedComponent = $comp
            break
        }
    }

    if ($null -ne $matchedComponent) {
        $relPath = $matchedComponent.path.TrimStart("/")
        $fullUrl = "$baseHost/$relPath"
        $hashVal = ""
        $hashAlg = ""
        if ($matchedComponent.hashMD5) {
            $hashVal = $matchedComponent.hashMD5.Trim()
            $hashAlg = "MD5"
        }
        return [PSCustomObject]@{
            DellDriverId   = $DellDriverId
            Url            = $fullUrl
            FileName       = [System.IO.Path]::GetFileName($relPath)
            VendorVersion  = $matchedComponent.vendorVersion
            DellVersion    = $matchedComponent.dellVersion
            ReleaseDate    = $matchedComponent.dateTime
            ExpectedHash   = $hashVal
            HashAlgorithm  = $hashAlg
            Source         = "CatalogPC.xml"
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($FallbackRelativePath)) {
        $cleanRel = $FallbackRelativePath.TrimStart("/")
        return [PSCustomObject]@{
            DellDriverId   = $DellDriverId
            Url            = "$baseHost/$cleanRel"
            FileName       = [System.IO.Path]::GetFileName($cleanRel)
            VendorVersion  = ""
            DellVersion    = ""
            ReleaseDate    = ""
            ExpectedHash   = ""
            HashAlgorithm  = ""
            Source         = "FallbackPath"
        }
    }

    throw "Unable to resolve DellDriverId '$DellDriverId' in CatalogPC.xml and no fallbackRelativePath was provided."
}

function Invoke-VerifiedDownload {
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$PackageMeta,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDir,

        [switch]$Refresh
    )

    $outFile = Join-Path $DestinationDir $PackageMeta.FileName
    if ($Refresh -or (-not (Test-Path -LiteralPath $outFile))) {
        Write-Host "[Download] $($PackageMeta.DellDriverId) -> $($PackageMeta.Url)" -ForegroundColor Green
        Invoke-WebRequest -Uri $PackageMeta.Url -OutFile $outFile -UseBasicParsing
    }
    else {
        Write-Host "[Cache Hit] $($PackageMeta.DellDriverId) -> $outFile" -ForegroundColor DarkGreen
    }

    if (-not [string]::IsNullOrWhiteSpace($PackageMeta.ExpectedHash) -and -not [string]::IsNullOrWhiteSpace($PackageMeta.HashAlgorithm)) {
        $actualHash = (Get-FileHash -LiteralPath $outFile -Algorithm $PackageMeta.HashAlgorithm).Hash
        if ($actualHash -ne $PackageMeta.ExpectedHash.ToUpperInvariant()) {
            Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
            throw "Hash mismatch for $($PackageMeta.FileName)! Expected ($($PackageMeta.HashAlgorithm)): $($PackageMeta.ExpectedHash), Actual: $actualHash"
        }
        Write-Host "[Verified] $($PackageMeta.FileName) ($($PackageMeta.HashAlgorithm): $actualHash)" -ForegroundColor DarkGray
    }

    return $outFile
}

function Expand-DellDriverPayload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$ExtractTargetDir
    )

    if (Test-Path -LiteralPath $ExtractTargetDir) {
        Remove-Item -LiteralPath $ExtractTargetDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $ExtractTargetDir -Force | Out-Null

    $ext = [System.IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()
    Write-Host "[Extract] $([System.IO.Path]::GetFileName($ArchivePath)) -> $ExtractTargetDir" -ForegroundColor Cyan

    switch ($ext) {
        ".cab" {
            $proc = Start-Process -FilePath "expand.exe" -ArgumentList @("-F:*", "`"$ArchivePath`"", "`"$ExtractTargetDir`"") -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -ne 0) {
                throw "expand.exe failed on $ArchivePath with exit code $($proc.ExitCode)"
            }
        }
        ".exe" {
            $proc = Start-Process -FilePath $ArchivePath -ArgumentList @("/s", "/e=`"$ExtractTargetDir`"") -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -ne 0) {
                $sevenZip = Get-Command 7z.exe -ErrorAction SilentlyContinue
                if ($null -ne $sevenZip) {
                    & $sevenZip.Source x "`"$ArchivePath`"" "-o`"$ExtractTargetDir`"" -y | Out-Null
                }
                else {
                    throw "DUP extraction failed on $ArchivePath (ExitCode: $($proc.ExitCode)) and 7z.exe is unavailable."
                }
            }
        }
        ".zip" {
            Expand-Archive -LiteralPath $ArchivePath -DestinationPath $ExtractTargetDir -Force
        }
        default {
            throw "Unsupported driver archive extension: $ext"
        }
    }
}

function Remove-NonX64AndJunkFiles {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootPath
    )

    Get-ChildItem -LiteralPath $RootPath -Directory -Recurse | Where-Object {
        $_.Name -match '^(x86|win32|i386|ia64|arm|arm64)$'
    } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    Get-ChildItem -LiteralPath $RootPath -File -Recurse | Where-Object {
        $_.Extension -in @(".exe", ".msi", ".msp", ".chm", ".hlp", ".pdf", ".rtf", ".html", ".htm")
    } | Remove-Item -Force -ErrorAction SilentlyContinue
}

function Get-InfMetadata {
    param(
        [Parameter(Mandatory = $true)]
        [string]$InfPath
    )

    $lines = Get-Content -LiteralPath $InfPath -ErrorAction SilentlyContinue
    if (-not $lines) { return $null }

    $driverVerRaw = ""
    $driverDate   = [datetime]::MinValue
    $driverVer    = [version]"0.0.0.0"
    $provider     = ""
    $class        = ""
    $hwIds        = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($line in $lines) {
        $trimmed = ($line -replace ';.*$', '').Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }

        if ($trimmed -match '^(?i)DriverVer\s*=\s*(.+)$') {
            $driverVerRaw = $Matches[1].Trim()
            $parts = $driverVerRaw -split ','
            if ($parts.Count -ge 1) {
                [datetime]::TryParse($parts[0].Trim(), [ref]$driverDate) | Out-Null
            }
            if ($parts.Count -ge 2) {
                $verClean = ($parts[1].Trim() -replace '[^0-9\.]', '')
                [version]::TryParse($verClean, [ref]$driverVer) | Out-Null
            }
        }
        elseif ($trimmed -match '^(?i)Class\s*=\s*(.+)$') {
            $class = $Matches[1].Trim()
        }
        elseif ($trimmed -match '^(?i)Provider\s*=\s*(.+)$') {
            $provider = $Matches[1].Trim().Trim('"')
        }

        $idMatches = [regex]::Matches($trimmed, '(?i)\b(PCI|USB|HDAUDIO|ACPI|HID|BTHENUM|SWD|SCSI|IDE)\\[A-Z0-9_&]+')
        foreach ($m in $idMatches) {
            [void]$hwIds.Add($m.Value.ToUpperInvariant())
        }
    }

    return [PSCustomObject]@{
        InfPath      = $InfPath
        InfName      = [System.IO.Path]::GetFileName($InfPath)
        InfDir       = [System.IO.Path]::GetDirectoryName($InfPath)
        Class        = $class
        Provider     = $provider
        DriverVerRaw = $driverVerRaw
        DriverDate   = $driverDate
        DriverVer    = $driverVer
        HardwareIds  = @($hwIds)
    }
}

# 1. Load CatalogPC.xml and resolve all configured driver packages
$CatalogXml = Get-CatalogXmlDocument -CacheDir $CatalogCacheDir -Refresh:$ForceRefresh
$ResolvedPackages = @()

if ($null -ne $ModelConfig.PSObject.Properties["baselineCab"] -and $null -ne $ModelConfig.baselineCab) {
    $cab = $ModelConfig.baselineCab
    $cabId = if ($null -ne $cab.PSObject.Properties["dellDriverId"]) { $cab.dellDriverId } else { $cab.id }
    $cabFallback = if ($null -ne $cab.PSObject.Properties["fallbackRelativePath"]) { $cab.fallbackRelativePath } else { "" }
    $cabTargetOs = if ($null -ne $cab.PSObject.Properties["targetOs"]) { $cab.targetOs } else { "Windows10" }

    $meta = Resolve-DellDriverUrl -CatalogXml $CatalogXml -DellDriverId $cabId -FallbackRelativePath $cabFallback
    $meta | Add-Member -NotePropertyName "Role" -NotePropertyValue "BaselineCAB"
    $meta | Add-Member -NotePropertyName "TargetOs" -NotePropertyValue $cabTargetOs
    $meta | Add-Member -NotePropertyName "PinHardwareIds" -NotePropertyValue @()
    $ResolvedPackages += $meta
}

if ($null -ne $ModelConfig.PSObject.Properties["dupPackages"] -and $null -ne $ModelConfig.dupPackages) {
    foreach ($dup in $ModelConfig.dupPackages) {
        $dupId    = if ($null -ne $dup.PSObject.Properties["dellDriverId"]) { $dup.dellDriverId } else { $dup.id }
        $fallback = if ($null -ne $dup.PSObject.Properties["fallbackRelativePath"]) { $dup.fallbackRelativePath } else { "" }
        $pins     = if ($null -ne $dup.PSObject.Properties["pinHardwareIds"]) { @($dup.pinHardwareIds) } else { @() }
        $targetOs = if ($null -ne $dup.PSObject.Properties["targetOs"]) { $dup.targetOs } else { "Windows10" }

        $meta = Resolve-DellDriverUrl -CatalogXml $CatalogXml -DellDriverId $dupId -FallbackRelativePath $fallback
        $meta | Add-Member -NotePropertyName "Role" -NotePropertyValue "DUP"
        $meta | Add-Member -NotePropertyName "TargetOs" -NotePropertyValue $targetOs
        $meta | Add-Member -NotePropertyName "PinHardwareIds" -NotePropertyValue $pins
        $ResolvedPackages += $meta
    }
}

# Support alternate unified "packages" or "drivers" array schema if present in drivers.json
foreach ($altProp in @("packages", "drivers")) {
    if ($null -ne $ModelConfig.PSObject.Properties[$altProp] -and $null -ne $ModelConfig.$altProp) {
        foreach ($pkgItem in $ModelConfig.$altProp) {
            $pkgId = if ($null -ne $pkgItem.PSObject.Properties["dellDriverId"]) { $pkgItem.dellDriverId } elseif ($null -ne $pkgItem.PSObject.Properties["id"]) { $pkgItem.id } else { "" }
            if ([string]::IsNullOrWhiteSpace($pkgId)) { continue }
            if ($ResolvedPackages | Where-Object { $_.DellDriverId -eq $pkgId }) { continue }

            $fallback = if ($null -ne $pkgItem.PSObject.Properties["fallbackRelativePath"]) { $pkgItem.fallbackRelativePath } else { "" }
            $pins     = if ($null -ne $pkgItem.PSObject.Properties["pinHardwareIds"]) { @($pkgItem.pinHardwareIds) } else { @() }
            $targetOs = if ($null -ne $pkgItem.PSObject.Properties["targetOs"]) { $pkgItem.targetOs } else { "Windows10" }
            $role     = if ($null -ne $pkgItem.PSObject.Properties["role"]) { $pkgItem.role } else { "Package" }

            $meta = Resolve-DellDriverUrl -CatalogXml $CatalogXml -DellDriverId $pkgId -FallbackRelativePath $fallback
            $meta | Add-Member -NotePropertyName "Role" -NotePropertyValue $role
            $meta | Add-Member -NotePropertyName "TargetOs" -NotePropertyValue $targetOs
            $meta | Add-Member -NotePropertyName "PinHardwareIds" -NotePropertyValue $pins
            $ResolvedPackages += $meta
        }
    }
}

# 2. Download & verify all packages
$DownloadedItems = @()
foreach ($pkg in $ResolvedPackages) {
    $localFile = Invoke-VerifiedDownload -PackageMeta $pkg -DestinationDir $DownloadsDir -Refresh:$ForceRefresh
    $pkg | Add-Member -NotePropertyName "LocalPath" -NotePropertyValue $localFile
    $DownloadedItems += $pkg
}

if ($DownloadOnly) {
    Write-Host "=== -DownloadOnly completed for $DellModel ($($DownloadedItems.Count) package(s)) ===" -ForegroundColor Yellow
    exit 0
}

# 3. Extract packages and prune 32-bit / non-driver files
$ExtractedPackageDirs = @()
foreach ($item in $DownloadedItems) {
    $subDir = Join-Path $ExtractedDir "$($item.DellDriverId)_$($item.Role)"
    Expand-DellDriverPayload -ArchivePath $item.LocalPath -ExtractTargetDir $subDir
    Remove-NonX64AndJunkFiles -RootPath $subDir
    $ExtractedPackageDirs += [PSCustomObject]@{
        Package = $item
        RootDir = $subDir
    }
}

# 4. Scan all extracted INFs and deduplicate by PnP Hardware ID (newest DriverVer wins)
$AllInfRecords = @()
foreach ($entry in $ExtractedPackageDirs) {
    $infFiles = Get-ChildItem -LiteralPath $entry.RootDir -Filter "*.inf" -File -Recurse
    foreach ($inf in $infFiles) {
        $parsed = Get-InfMetadata -InfPath $inf.FullName
        if ($null -ne $parsed) {
            $parsed | Add-Member -NotePropertyName "SourcePackageId" -NotePropertyValue $entry.Package.DellDriverId
            $parsed | Add-Member -NotePropertyName "SourceRole" -NotePropertyValue $entry.Package.Role
            $AllInfRecords += $parsed
        }
    }
}

$BestByHwId = @{}
foreach ($rec in $AllInfRecords) {
    foreach ($hid in $rec.HardwareIds) {
        if (-not $BestByHwId.ContainsKey($hid)) {
            $BestByHwId[$hid] = $rec
        }
        else {
            $existing = $BestByHwId[$hid]
            $isNewer = ($rec.DriverVer -gt $existing.DriverVer) -or (($rec.DriverVer -eq $existing.DriverVer) -and ($rec.DriverDate -gt $existing.DriverDate))
            if ($isNewer) {
                $BestByHwId[$hid] = $rec
            }
        }
    }
}

$WinningInfDirs = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($winner in $BestByHwId.Values) {
    [void]$WinningInfDirs.Add($winner.InfDir)
}

# 5. Rebuild DISM_Ready and Superseded_Old cleanly
foreach ($cleanDir in @($DismReadyDir, $SupersededDir)) {
    Get-ChildItem -LiteralPath $cleanDir -Force | Remove-Item -Recurse -Force
}

$InventoryRows = @()
$idx = 0
foreach ($rec in $AllInfRecords) {
    $idx++
    $isWinner = $WinningInfDirs.Contains($rec.InfDir)
    $status = if ($isWinner) { "DISM_Ready" } else { "Superseded_Old" }
    $destBase = if ($isWinner) { $DismReadyDir } else { $SupersededDir }
    $folderLeaf = "{0:D3}_{1}_{2}" -f $idx, $rec.SourcePackageId, [System.IO.Path]::GetFileNameWithoutExtension($rec.InfName)
    $destDir = Join-Path $destBase $folderLeaf

    if (-not (Test-Path -LiteralPath $destDir)) {
        Copy-Item -LiteralPath $rec.InfDir -Destination $destDir -Recurse -Force
    }

    $InventoryRows += [PSCustomObject]@{
        DellModel       = $DellModel
        Status          = $status
        SourcePackageId = $rec.SourcePackageId
        SourceRole      = $rec.SourceRole
        Class           = $rec.Class
        Provider        = $rec.Provider
        InfName         = $rec.InfName
        DriverVer       = $rec.DriverVerRaw
        HardwareIds     = ($rec.HardwareIds -join ";")
        StagedPath      = $destDir
    }
}

# 6. Merge shared add-ons (_SharedAddons) and model-scoped add-ons (DriverCache\<DellModel>\Addon)
$includeShared = $true
if ($null -ne $ModelConfig.PSObject.Properties["includeSharedAddons"]) {
    $includeShared = [bool]$ModelConfig.includeSharedAddons
}

$AddonSources = @()
if ($includeShared -and (Test-Path -LiteralPath $SharedAddonsDir)) {
    $AddonSources += [PSCustomObject]@{ Scope = "SharedAddon"; Path = $SharedAddonsDir; Prefix = "990_SharedAddons" }
}
if (Test-Path -LiteralPath $AddonStagingDir) {
    $AddonSources += [PSCustomObject]@{ Scope = "ModelAddon"; Path = $AddonStagingDir; Prefix = "999_ModelAddon" }
}

foreach ($addonSrc in $AddonSources) {
    $addonInfs = Get-ChildItem -LiteralPath $addonSrc.Path -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue
    if ($addonInfs -and $addonInfs.Count -gt 0) {
        $addonDest = Join-Path $DismReadyDir $addonSrc.Prefix
        New-Item -ItemType Directory -Path $addonDest -Force | Out-Null

        foreach ($addonFolder in (Get-ChildItem -LiteralPath $addonSrc.Path -Directory)) {
            $manifestFile = Join-Path $addonFolder.FullName "addon.json"
            $enabled = $true
            if (Test-Path -LiteralPath $manifestFile) {
                $m = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json
                if ($null -ne $m.PSObject.Properties["enabled"]) {
                    $enabled = [bool]$m.enabled
                }
            }
            if ($enabled) {
                Copy-Item -LiteralPath $addonFolder.FullName -Destination (Join-Path $addonDest $addonFolder.Name) -Recurse -Force
            }
        }

        foreach ($ainf in (Get-ChildItem -LiteralPath $addonDest -Filter "*.inf" -File -Recurse)) {
            $ap = Get-InfMetadata -InfPath $ainf.FullName
            $InventoryRows += [PSCustomObject]@{
                DellModel       = $DellModel
                Status          = "DISM_Ready"
                SourcePackageId = $addonSrc.Scope
                SourceRole      = $addonSrc.Scope
                Class           = if ($ap) { $ap.Class } else { "" }
                Provider        = if ($ap) { $ap.Provider } else { "" }
                InfName         = $ainf.Name
                DriverVer       = if ($ap) { $ap.DriverVerRaw } else { "" }
                HardwareIds     = if ($ap) { ($ap.HardwareIds -join ";") } else { "" }
                StagedPath      = $ainf.DirectoryName
            }
        }
    }
}

$InventoryRows | Export-Csv -LiteralPath $InventoryCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "=== Completed Sync for $DellModel | DISM_Ready INFs: $(($InventoryRows | Where-Object { $_.Status -eq 'DISM_Ready' }).Count) | Manifest: $InventoryCsvPath ===" -ForegroundColor Green
