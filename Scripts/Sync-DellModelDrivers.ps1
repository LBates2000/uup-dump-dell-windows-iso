<#
.SYNOPSIS
    Downloads, verifies, extracts, deduplicates, and stages Dell model drivers (CAB + DUPs)
    alongside model-scoped and fleet-shared Addon drivers for offline Windows 11 DISM slipstreaming.

.DESCRIPTION
    Reads Models\<DellModel>\drivers.json, resolves direct download URLs from Dell's official
    CatalogPC.cab, verifies SHA-256/MD5 hashes, extracts CAB and Dell Update Packages (.exe),
    prunes 32-bit payloads, deduplicates x64 INFs by PnP Hardware ID and DriverVer into
    DISM_Ready, archives older versions into Superseded_Old, and integrates both:
      1. Fleet-wide add-ons from DriverCache\_SharedAddons\<AddonName>\ (when enabled)
      2. Model-scoped add-ons from DriverCache\<DellModel>\Addon\<AddonName>\

    Respects per-addon "enabled": true/false inside optional addon.json manifests.

.PARAMETER DellModel
    Model slug matching the directory name under Models\ (e.g., 'optiplex-790', 'precision-3630', 'xps-8900').

.PARAMETER RepoRoot
    Root path of the repository. Defaults to the parent of the Scripts\ directory.

.PARAMETER CacheRoot
    Root path for DriverCache. Defaults to '<RepoRoot>\DriverCache'.

.PARAMETER DownloadOnly
    Downloads and extracts packages into DriverCache without building the final DISM_Ready staging tree.

.PARAMETER ForceRefresh
    Forces re-download of CatalogPC.cab and driver packages even if already cached.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$DellModel,

    [Parameter(Mandatory = $false)]
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,

    [Parameter(Mandatory = $false)]
    [string]$CacheRoot,

    [Parameter(Mandatory = $false)]
    [switch]$DownloadOnly,

    [Parameter(Mandatory = $false)]
    [switch]$ForceRefresh
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $CacheRoot) {
    $CacheRoot = Join-Path $RepoRoot "DriverCache"
}

$DellDownloadBase = "https://downloads.dell.com"
$CatalogCabUrl    = "$DellDownloadBase/catalog/CatalogPC.cab"

$ModelConfigPath  = Join-Path (Join-Path (Join-Path $RepoRoot "Models") $DellModel) "drivers.json"
$ModelCacheDir    = Join-Path $CacheRoot $DellModel
$DownloadsDir     = Join-Path $ModelCacheDir "Downloads"
$ExtractedDir     = Join-Path $ModelCacheDir "Extracted"
$DismReadyDir     = Join-Path $ModelCacheDir "DISM_Ready"
$SupersededDir    = Join-Path $ModelCacheDir "Superseded_Old"
$AddonDir         = Join-Path $ModelCacheDir "Addon"
$SharedAddonsDir  = Join-Path $CacheRoot "_SharedAddons"
$SharedCatalogDir = Join-Path $CacheRoot "_Catalog"

foreach ($dir in @($CacheRoot, $ModelCacheDir, $DownloadsDir, $ExtractedDir, $DismReadyDir, $SupersededDir, $AddonDir, $SharedAddonsDir, $SharedCatalogDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

if (-not (Test-Path -LiteralPath $ModelConfigPath)) {
    throw "Model configuration not found at: $ModelConfigPath"
}

$ModelConfig = Get-Content -LiteralPath $ModelConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
Write-Host "=== Sync-DellModelDrivers: $($ModelConfig.displayName) [$DellModel] ===" -ForegroundColor Cyan

if ($null -ne $ModelConfig.PSObject.Properties["dellWindows11Support"] -and (-not [bool]$ModelConfig.dellWindows11Support)) {
    Write-Host "[Notice] Dell does not officially support Windows 11 on $DellModel; staging legacy/Win10 x64 drivers for bypass slipstreaming." -ForegroundColor Yellow
}

function Get-DellCatalogXml {
    [CmdletBinding()]
    param(
        [string]$CatalogDir,
        [string]$CabUrl,
        [switch]$Refresh
    )

    $cabPath = Join-Path $CatalogDir "CatalogPC.cab"
    $xmlPath = Join-Path $CatalogDir "CatalogPC.xml"

    $needsDownload = $Refresh -or (-not (Test-Path -LiteralPath $cabPath)) -or ((Get-Item -LiteralPath $cabPath).LastWriteTime -lt (Get-Date).AddDays(-7))

    if ($needsDownload) {
        Write-Host "[Catalog] Downloading CatalogPC.cab from $CabUrl ..." -ForegroundColor Yellow
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $CabUrl -OutFile $cabPath -UseBasicParsing
        if (Test-Path -LiteralPath $xmlPath) {
            Remove-Item -LiteralPath $xmlPath -Force
        }
    }

    if (-not (Test-Path -LiteralPath $xmlPath)) {
        Write-Host "[Catalog] Expanding CatalogPC.cab -> CatalogPC.xml ..." -ForegroundColor Yellow
        $expandArgs = @("`"$cabPath`"", "-F:CatalogPC.xml", "`"$CatalogDir`"")
        $proc = Start-Process -FilePath "expand.exe" -ArgumentList $expandArgs -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $xmlPath)) {
            throw "Failed to expand CatalogPC.cab (ExitCode: $($proc.ExitCode))"
        }
    }

    return $xmlPath
}

function Build-CatalogIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$XmlPath,

        [Parameter(Mandatory = $true)]
        [string[]]$TargetReleaseIds
    )

    $lookup = @{}
    $wanted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $TargetReleaseIds) {
        if (-not [string]::IsNullOrWhiteSpace($id)) {
            [void]$wanted.Add($id.Trim())
        }
    }

    if ($wanted.Count -eq 0) {
        return $lookup
    }

    Write-Host "[Catalog] Indexing CatalogPC.xml for ReleaseIDs: $($wanted -join ', ') ..." -ForegroundColor Cyan

    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.IgnoreWhitespace = $true
    $settings.IgnoreComments = $true

    $reader = [System.Xml.XmlReader]::Create($XmlPath, $settings)
    try {
        while ($reader.Read()) {
            if ($reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and $reader.Name -eq "SoftwareComponent") {
                $relId      = $reader.GetAttribute("releaseID")
                $relPath    = $reader.GetAttribute("path")
                $hashMD5    = $reader.GetAttribute("hashMD5")
                $hashSHA256 = $reader.GetAttribute("hashSHA256")
                $vendorVer  = $reader.GetAttribute("vendorVersion")
                $dellVer   = $reader.GetAttribute("dellVersion")

                if ($relId -and $wanted.Contains($relId) -and $relPath) {
                    $normalizedRelPath = $relPath.TrimStart('/')
                    $fullUrl = "$DellDownloadBase/$normalizedRelPath"
                    $fileName = [System.IO.Path]::GetFileName($normalizedRelPath)

                    if (-not $lookup.ContainsKey($relId)) {
                        $lookup[$relId] = [PSCustomObject]@{
                            ReleaseID     = $relId
                            RelativePath  = $normalizedRelPath
                            Url           = $fullUrl
                            FileName      = $fileName
                            HashMD5       = $hashMD5
                            HashSHA256    = $hashSHA256
                            VendorVersion = $vendorVer
                            DellVersion   = $dellVer
                        }
                    }
                }
            }
        }
    }
    finally {
        $reader.Dispose()
    }

    return $lookup
}

function Resolve-DellDriverUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DellDriverId,

        [Parameter(Mandatory = $true)]
        [hashtable]$CatalogIndex,

        [Parameter(Mandatory = $false)]
        [string]$FallbackUrl
    )

    if ($CatalogIndex.ContainsKey($DellDriverId)) {
        return $CatalogIndex[$DellDriverId]
    }

    if (-not [string]::IsNullOrWhiteSpace($FallbackUrl)) {
        Write-Warning "[Resolve] ReleaseID '$DellDriverId' not found in CatalogPC.xml; using explicit fallback URL."
        return [PSCustomObject]@{
            ReleaseID     = $DellDriverId
            RelativePath  = $null
            Url           = $FallbackUrl
            FileName      = [System.IO.Path]::GetFileName(([Uri]$FallbackUrl).AbsolutePath)
            HashMD5       = $null
            HashSHA256    = $null
            VendorVersion = $null
            DellVersion   = $null
        }
    }

    throw "Unable to resolve DellDriverId '$DellDriverId' in CatalogPC.cab and no fallback URL was provided."
}

function Test-PackageIntegrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $false)]
        [string]$ExpectedSha256,

        [Parameter(Mandatory = $false)]
        [string]$ExpectedMd5
    )

    if (-not (Test-Path -LiteralPath $FilePath)) {
        return $false
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        $actual = (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash
        if ($actual -ne $ExpectedSha256.Trim()) {
            Write-Warning "SHA256 mismatch for $FilePath (Expected: $ExpectedSha256, Actual: $actual)"
            return $false
        }
        return $true
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedMd5)) {
        $actual = (Get-FileHash -LiteralPath $FilePath -Algorithm MD5).Hash
        if ($actual -ne $ExpectedMd5.Trim()) {
            Write-Warning "MD5 mismatch for $FilePath (Expected: $ExpectedMd5, Actual: $actual)"
            return $false
        }
        return $true
    }

    return ((Get-Item -LiteralPath $FilePath).Length -gt 0)
}

function Invoke-PackageDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$ResolvedEntry,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDir,

        [switch]$Refresh
    )

    $destFile = Join-Path $DestinationDir $ResolvedEntry.FileName
    $valid = $false

    if ((Test-Path -LiteralPath $destFile) -and (-not $Refresh)) {
        $valid = Test-PackageIntegrity -FilePath $destFile -ExpectedSha256 $ResolvedEntry.HashSHA256 -ExpectedMd5 $ResolvedEntry.HashMD5
        if ($valid) {
            Write-Host "[Cache Hit] $($ResolvedEntry.ReleaseID) -> $($ResolvedEntry.FileName)" -ForegroundColor Green
            return $destFile
        }
        Write-Warning "[Cache Invalid] Re-downloading $($ResolvedEntry.FileName)..."
        Remove-Item -LiteralPath $destFile -Force
    }

    Write-Host "[Download] $($ResolvedEntry.ReleaseID): $($ResolvedEntry.Url)" -ForegroundColor Yellow
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $ResolvedEntry.Url -OutFile $destFile -UseBasicParsing

    if (-not (Test-PackageIntegrity -FilePath $destFile -ExpectedSha256 $ResolvedEntry.HashSHA256 -ExpectedMd5 $ResolvedEntry.HashMD5)) {
        throw "Integrity verification failed after downloading $($ResolvedEntry.Url)"
    }

    return $destFile
}

function Expand-DellDriverPackage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PackagePath,

        [Parameter(Mandatory = $true)]
        [string]$TargetDir
    )

    if (Test-Path -LiteralPath $TargetDir) {
        Remove-Item -LiteralPath $TargetDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null

    $ext = [System.IO.Path]::GetExtension($PackagePath).ToLowerInvariant()
    if ($ext -eq ".cab") {
        Write-Host "[Extract CAB] $([System.IO.Path]::GetFileName($PackagePath)) -> $TargetDir" -ForegroundColor Cyan
        $proc = Start-Process -FilePath "expand.exe" -ArgumentList @("`"$PackagePath`"", "-F:*", "`"$TargetDir`"") -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -ne 0) {
            throw "expand.exe failed on $PackagePath with exit code $($proc.ExitCode)"
        }
    }
    elseif ($ext -eq ".exe") {
        Write-Host "[Extract DUP] $([System.IO.Path]::GetFileName($PackagePath)) -> $TargetDir" -ForegroundColor Cyan
        $proc = Start-Process -FilePath $PackagePath -ArgumentList @("/s", "/e=`"$TargetDir`"") -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -notin @(0, 2)) {
            Write-Warning "DUP extractor returned exit code $($proc.ExitCode) for $PackagePath; checking extracted INFs..."
        }
    }
    else {
        throw "Unsupported package extension '$ext' for $PackagePath"
    }

    Get-ChildItem -LiteralPath $TargetDir -Directory -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(x86|win32|i386|32bit)$' } |
        ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
}

function Get-InfMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$InfPath
    )

    $content = Get-Content -LiteralPath $InfPath -ErrorAction SilentlyContinue
    if (-not $content) {
        return $null
    }

    $driverVerRaw = $null
    $driverDate   = [datetime]::MinValue
    $driverVerObj = [version]"0.0.0.0"
    $is64Bit      = $false
    $hwIds        = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($line in $content) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith(";") -or [string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }

        if (-not $driverVerRaw -and $trimmed -match '^\s*DriverVer\s*=\s*(.+)$') {
            $driverVerRaw = $Matches[1].Trim()
            $parts = $driverVerRaw -split ','
            if ($parts.Count -ge 1) {
                [datetime]::TryParse($parts[0].Trim(), [ref]$driverDate) | Out-Null
            }
            if ($parts.Count -ge 2) {
                $verStr = ($parts[1].Trim() -split '\s+')[0]
                [version]::TryParse($verStr, [ref]$driverVerObj) | Out-Null
            }
        }

        if ($trimmed -match '\.(NTamd64|NTx86\.6\.|NT\.6\.)' -or $trimmed -match '\.NTamd64') {
            $is64Bit = $true
        }

        if ($trimmed -match '((?:PCI|USB|ACPI|HDAUDIO|HID|SWC|ROOT|BTHENUM)\\[A-Z0-9_&]+)') {
            [void]$hwIds.Add($Matches[1].ToUpperInvariant())
        }
    }

    $hasExplicit32Only = ($content -join "`n") -match '\.NTx86' -and -not $is64Bit
    if ($hasExplicit32Only) {
        return $null
    }

    return [PSCustomObject]@{
        InfPath       = $InfPath
        InfDirectory  = [System.IO.Path]::GetDirectoryName($InfPath)
        InfName       = [System.IO.Path]::GetFileName($InfPath)
        DriverVerRaw  = $driverVerRaw
        DriverDate    = $driverDate
        DriverVersion = $driverVerObj
        HardwareIds   = @($hwIds)
    }
}

function Copy-AddonPool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourcePoolDir,

        [Parameter(Mandatory = $true)]
        [string]$DestinationRoot,

        [Parameter(Mandatory = $true)]
        [string]$PoolLabel
    )

    if (-not (Test-Path -LiteralPath $SourcePoolDir)) {
        return 0
    }

    $stagedCount = 0
    $subDirs = Get-ChildItem -LiteralPath $SourcePoolDir -Directory -ErrorAction SilentlyContinue

    $rootInfs = Get-ChildItem -LiteralPath $SourcePoolDir -Filter "*.inf" -File -ErrorAction SilentlyContinue
    if ($rootInfs -and $rootInfs.Count -gt 0) {
        $looseDest = Join-Path $DestinationRoot "_RootLoose"
        New-Item -ItemType Directory -Path $looseDest -Force | Out-Null
        Get-ChildItem -LiteralPath $SourcePoolDir -File | Copy-Item -Destination $looseDest -Force
        $stagedCount += $rootInfs.Count
    }

    foreach ($sub in $subDirs) {
        $manifestFile = Join-Path $sub.FullName "addon.json"
        if (Test-Path -LiteralPath $manifestFile) {
            $manifest = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $manifest.PSObject.Properties["enabled"] -and (-not [bool]$manifest.enabled)) {
                Write-Host "[$PoolLabel] Skipping disabled add-on: $($sub.Name)" -ForegroundColor DarkGray
                continue
            }
        }

        $subInfs = Get-ChildItem -LiteralPath $sub.FullName -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue
        if ($subInfs -and $subInfs.Count -gt 0) {
            Write-Host "[$PoolLabel] Staging '$($sub.Name)' ($($subInfs.Count) INF(s)) ..." -ForegroundColor Cyan
            $targetSub = Join-Path $DestinationRoot $sub.Name
            Copy-Item -LiteralPath $sub.FullName -Destination $targetSub -Recurse -Force
            $stagedCount += $subInfs.Count
        }
    }

    return $stagedCount
}

$allDriverIds = @()
if ($ModelConfig.cabPacks) {
    $allDriverIds += @($ModelConfig.cabPacks | ForEach-Object { $_.dellDriverId })
}
if ($ModelConfig.dupPackages) {
    $allDriverIds += @($ModelConfig.dupPackages | ForEach-Object { $_.dellDriverId })
}

$catalogXmlPath = Get-DellCatalogXml -CatalogDir $SharedCatalogDir -CabUrl $CatalogCabUrl -Refresh:$ForceRefresh
$catalogIndex   = Build-CatalogIndex -XmlPath $catalogXmlPath -TargetReleaseIds $allDriverIds

$orderedPackages = @()
if ($ModelConfig.cabPacks) {
    foreach ($cab in $ModelConfig.cabPacks) {
        $fb = if ($null -ne $cab.PSObject.Properties["fallbackUrl"]) { $cab.fallbackUrl } else { $null }
        $orderedPackages += [PSCustomObject]@{
            Kind         = "CAB"
            DellDriverId = $cab.dellDriverId
            Description  = $cab.description
            FallbackUrl  = $fb
            Priority     = 10
        }
    }
}
if ($ModelConfig.dupPackages) {
    foreach ($dup in $ModelConfig.dupPackages) {
        $fb = if ($null -ne $dup.PSObject.Properties["fallbackUrl"]) { $dup.fallbackUrl } else { $null }
        $orderedPackages += [PSCustomObject]@{
            Kind         = "DUP"
            DellDriverId = $dup.dellDriverId
            Description  = $dup.description
            FallbackUrl  = $fb
            Priority     = 20
        }
    }
}

foreach ($pkg in $orderedPackages) {
    $resolved = Resolve-DellDriverUrl -DellDriverId $pkg.DellDriverId -CatalogIndex $catalogIndex -FallbackUrl $pkg.FallbackUrl
    $downloadedFile = Invoke-PackageDownload -ResolvedEntry $resolved -DestinationDir $DownloadsDir -Refresh:$ForceRefresh

    $pkgExtractDir = Join-Path $ExtractedDir "$($pkg.Kind)_$($pkg.DellDriverId)"
    $markerFile = Join-Path $pkgExtractDir ".extracted.ok"

    if ($ForceRefresh -or (-not (Test-Path -LiteralPath $markerFile))) {
        Expand-DellDriverPackage -PackagePath $downloadedFile -TargetDir $pkgExtractDir
        Set-Content -LiteralPath $markerFile -Value (Get-Date -Format "o") -Encoding UTF8
    }
    else {
        Write-Host "[Extract Cached] $($pkg.Kind)_$($pkg.DellDriverId)" -ForegroundColor Green
    }
}

if ($DownloadOnly) {
    Write-Host "=== -DownloadOnly specified; skipping DISM_Ready staging. ===" -ForegroundColor Yellow
    exit 0
}

Write-Host "[Stage] Deduplicating x64 INF packages into $DismReadyDir ..." -ForegroundColor Cyan

if (Test-Path -LiteralPath $DismReadyDir) {
    Remove-Item -LiteralPath $DismReadyDir -Recurse -Force
}
if (Test-Path -LiteralPath $SupersededDir) {
    Remove-Item -LiteralPath $SupersededDir -Recurse -Force
}
New-Item -ItemType Directory -Path $DismReadyDir -Force | Out-Null
New-Item -ItemType Directory -Path $SupersededDir -Force | Out-Null

$allInfs = Get-ChildItem -LiteralPath $ExtractedDir -Filter "*.inf" -File -Recurse
$parsedInfs = @()

foreach ($inf in $allInfs) {
    $meta = Get-InfMetadata -InfPath $inf.FullName
    if ($meta) {
        $sourceWeight = if ($inf.FullName -match '\\DUP_') { 2 } else { 1 }
        $meta | Add-Member -NotePropertyName "SourceWeight" -NotePropertyValue $sourceWeight
        $parsedInfs += $meta
    }
}

$winnersByHwId = @{}
$winningDirs   = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

foreach ($item in $parsedInfs) {
    if ($item.HardwareIds.Count -eq 0) {
        [void]$winningDirs.Add($item.InfDirectory)
        continue
    }

    foreach ($hwId in $item.HardwareIds) {
        if (-not $winnersByHwId.ContainsKey($hwId)) {
            $winnersByHwId[$hwId] = $item
        }
        else {
            $current = $winnersByHwId[$hwId]
            $isNewer = ($item.DriverVersion -gt $current.DriverVersion) -or
                       (($item.DriverVersion -eq $current.DriverVersion) -and ($item.DriverDate -gt $current.DriverDate)) -or
                       (($item.DriverVersion -eq $current.DriverVersion) -and ($item.DriverDate -eq $current.DriverDate) -and ($item.SourceWeight -gt $current.SourceWeight))

            if ($isNewer) {
                $winnersByHwId[$hwId] = $item
            }
        }
    }
}

foreach ($winner in $winnersByHwId.Values) {
    [void]$winningDirs.Add($winner.InfDirectory)
}

$allInfDirs = $parsedInfs | Select-Object -ExpandProperty InfDirectory -Unique
$indexCounter = 0

foreach ($dir in $allInfDirs) {
    $indexCounter++
    $leafName = "{0:D3}_{1}" -f $indexCounter, (Split-Path -Leaf $dir)
    if ($winningDirs.Contains($dir)) {
        $dest = Join-Path $DismReadyDir $leafName
        Copy-Item -LiteralPath $dir -Destination $dest -Recurse -Force
    }
    else {
        $dest = Join-Path $SupersededDir $leafName
        Copy-Item -LiteralPath $dir -Destination $dest -Recurse -Force
    }
}

$addonEnabled = $true
$includeShared = $true

if ($null -ne $ModelConfig.PSObject.Properties["addonSupport"] -and $null -ne $ModelConfig.addonSupport) {
    if ($null -ne $ModelConfig.addonSupport.PSObject.Properties["enabled"]) {
        $addonEnabled = [bool]$ModelConfig.addonSupport.enabled
    }
    if ($null -ne $ModelConfig.addonSupport.PSObject.Properties["includeSharedAddons"]) {
        $includeShared = [bool]$ModelConfig.addonSupport.includeSharedAddons
    }
}

if ($addonEnabled) {
    if ($includeShared) {
        $sharedDest = Join-Path $DismReadyDir "990_SharedAddons"
        New-Item -ItemType Directory -Path $sharedDest -Force | Out-Null
        $sharedStaged = Copy-AddonPool -SourcePoolDir $SharedAddonsDir -DestinationRoot $sharedDest -PoolLabel "SharedAddon"
        if ($sharedStaged -eq 0) {
            Remove-Item -LiteralPath $sharedDest -Force -ErrorAction SilentlyContinue
        }
    }

    $modelAddonDest = Join-Path $DismReadyDir "999_ModelAddon"
    New-Item -ItemType Directory -Path $modelAddonDest -Force | Out-Null
    $modelStaged = Copy-AddonPool -SourcePoolDir $AddonDir -DestinationRoot $modelAddonDest -PoolLabel "ModelAddon"
    if ($modelStaged -eq 0) {
        Remove-Item -LiteralPath $modelAddonDest -Force -ErrorAction SilentlyContinue
        Write-Host "[ModelAddon] No active add-ons in $AddonDir (directory ready)." -ForegroundColor DarkGray
    }
}

$manifestPath = Join-Path $ModelCacheDir "driver_inventory.csv"
$stagedInfs = Get-ChildItem -LiteralPath $DismReadyDir -Filter "*.inf" -File -Recurse
$inventoryRows = foreach ($sInf in $stagedInfs) {
    $m = Get-InfMetadata -InfPath $sInf.FullName
    if ($m) {
        [PSCustomObject]@{
            InfName      = $m.InfName
            DriverVer    = $m.DriverVerRaw
            RelativePath = $sInf.FullName.Substring($DismReadyDir.Length).TrimStart('\')
            HardwareIds  = ($m.HardwareIds -join ';')
        }
    }
}
$inventoryRows | Export-Csv -LiteralPath $manifestPath -NoTypeInformation -Encoding UTF8

Write-Host "=== Completed! Staged $($stagedInfs.Count) INF packages in $DismReadyDir ===" -ForegroundColor Green
