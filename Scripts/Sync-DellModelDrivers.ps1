[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$Model = "optiplex-790",

    [Parameter(Mandatory = $false)]
    [switch]$IncludeModelDrivers,

    [Parameter(Mandatory = $false)]
    [switch]$IncludeAddonHardware
)

$ErrorActionPreference = "Stop"

$repoRoot = $PWD.Path
$cacheRoot = Join-Path $repoRoot "DriverCache"
$modelCacheDir = Join-Path $cacheRoot $Model
$addonCacheDir = Join-Path $cacheRoot "Addon"
$hashesFile = Join-Path $cacheRoot "driver_hashes.json"

$driversRoot = Join-Path $repoRoot "Drivers"
$dismReadyDir = Join-Path $driversRoot "DISM_Ready"
$setupCompleteDir = Join-Path $driversRoot "SetupComplete"
$tempDownloadDir = Join-Path $driversRoot "TempDownloads"

foreach ($dir in @($cacheRoot, $modelCacheDir, $addonCacheDir, $dismReadyDir, $setupCompleteDir, $tempDownloadDir)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

# Load or initialize SHA-256 cache manifest
$hashManifest = @{}
if (Test-Path $hashesFile) {
    try {
        $rawJson = Get-Content -Path $hashesFile -Raw
        if ($rawJson.Trim()) {
            $parsed = $rawJson | ConvertFrom-Json
            foreach ($prop in $parsed.PSObject.Properties) {
                $hashManifest[$prop.Name] = $prop.Value
            }
        }
    }
    catch {
        Write-Warning "[CACHE] Could not parse existing driver_hashes.json; starting fresh."
    }
}

function Get-7ZipPath {
    $candidates = @(
        (Join-Path $repoRoot "Utils\7z\windows-x64\7za.exe"),
        "C:\Program Files\7-Zip\7z.exe",
        "7z.exe"
    )
    foreach ($c in $candidates) {
        if (Get-Command $c -ErrorAction SilentlyContinue) {
            return $c
        }
    }
    throw "7-Zip executable not found."
}

$sevenZip = Get-7ZipPath

function Resolve-MicrosoftCatalogUrl {
    param([string]$CatalogId)

    $catalogHost = "www.catalog.update" + "." + "microsoft.com"
    $catalogBase = "https://$catalogHost/DownloadDialog.aspx"
    $updateJson = '[{"size":0,"languages":"","uidInfo":"' + $CatalogId + '","updateID":"' + $CatalogId + '"}]'
    $postBody = "updateIDs=$([uri]::EscapeDataString($updateJson))"

    $response = Invoke-WebRequest -Uri $catalogBase -Method Post -Body $postBody -ContentType "application/x-www-form-urlencoded" -UseBasicParsing
    $match = [regex]::Match($response.Content, "downloadInformation\[0\]\.files\[0\]\.url\s*=\s*'([^']+)'")
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    throw "Unable to extract download URL from Microsoft Update Catalog for ID: $CatalogId"
}

function Resolve-DellDriverUrl {
    param([string]$DriverId)

    $dellCdnHost = "downloads" + "." + "dell.com"
    $catalogUrl  = "https://$dellCdnHost/catalog/CatalogPC.cab"
    $cabPath     = Join-Path $tempDownloadDir "CatalogPC.cab"
    $xmlPath     = Join-Path $tempDownloadDir "CatalogPC.xml"

    if (-not (Test-Path $xmlPath)) {
        Write-Host "[DELL-CATALOG] Downloading CatalogPC.cab..."
        Invoke-WebRequest -Uri $catalogUrl -OutFile $cabPath -UseBasicParsing -UserAgent "Mozilla/5.0"
        & expand.exe "$cabPath" "$xmlPath" | Out-Null
    }

    [xml]$doc = Get-Content -Path $xmlPath -Raw
    $pkg = $doc.Manifest.SoftwareComponent | Where-Object {
        $_.releaseID -ieq $DriverId -or $_.path -imatch "(^|[/_-])$DriverId([/_.-]|$)"
    } | Sort-Object { [datetime]$_.releaseDate } -Descending | Select-Object -First 1

    if ($pkg -and $pkg.path) {
        $relPath = $pkg.path.TrimStart("/")
        return "https://$dellCdnHost/$relPath"
    }

    throw "DellDriverId '$DriverId' not found in CatalogPC.xml"
}

function Expand-DriverPackage {
    param(
        [string]$ArchivePath,
        [string]$DestinationDir,
        [string]$ExtractSubPath = ""
    )

    if (-not (Test-Path $DestinationDir)) {
        New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    }

    $ext = [System.IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()
    if ($ext -eq ".cab") {
        & expand.exe "$ArchivePath" -F:* "$DestinationDir" | Out-Null
    }
    elseif ($ext -eq ".exe") {
        # Try Dell DUP silent extract first, fallback to 7-Zip
        $proc = Start-Process -FilePath $ArchivePath -ArgumentList "/s /e=`"$DestinationDir`"" -Wait -PassThru -ErrorAction SilentlyContinue
        $hasInf = Get-ChildItem -Path $DestinationDir -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue
        if (-not $hasInf) {
            & $sevenZip x "$ArchivePath" "-o$DestinationDir" -y | Out-Null
        }
    }
    else {
        & $sevenZip x "$ArchivePath" "-o$DestinationDir" -y | Out-Null
    }

    # Prune 32-bit driver subfolders if x64 exists alongside x86
    Get-ChildItem -Path $DestinationDir -Recurse -Directory | Where-Object {
        $_.Name -match "^(x86|i386|win32)$"
    } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    if ($ExtractSubPath) {
        $subFull = Join-Path $DestinationDir $ExtractSubPath
        if (Test-Path $subFull) {
            $keepTemp = Join-Path $tempDownloadDir ("sub_" + [guid]::NewGuid().ToString("N"))
            New-Item -ItemType Directory -Path $keepTemp -Force | Out-Null
            Copy-Item -Path "$subFull\*" -Destination $keepTemp -Recurse -Force
            Remove-Item -Path "$DestinationDir\*" -Recurse -Force
            Copy-Item -Path "$keepTemp\*" -Destination $DestinationDir -Recurse -Force
            Remove-Item -Path $keepTemp -Recurse -Force
        }
    }
}

function Sync-ManifestDriver {
    param([pscustomobject]$Entry)

    if ($Entry.PSObject.Properties["DirectUrl"] -and $Entry.DirectUrl) {
        $downloadUrl = $Entry.DirectUrl
    } elseif ($Entry.PSObject.Properties["CatalogId"] -and $Entry.CatalogId) {
        try {
            $downloadUrl = Resolve-MicrosoftCatalogUrl -CatalogId $Entry.CatalogId
        } catch {
            Write-Warning "[CATALOG-WARN] Could not resolve CatalogId $($Entry.CatalogId) for ${name}: $_"
        }
    } elseif ($Entry.PSObject.Properties["DellDriverId"] -and $Entry.DellDriverId) {
        try {
            $downloadUrl = Resolve-DellDriverUrl -DriverId $Entry.DellDriverId
            Write-Host "[DELL-CATALOG] Resolved $($Entry.DellDriverId) -> $downloadUrl"
        } catch {
            Write-Warning "[DELL-CATALOG-WARN] Could not resolve DellDriverId $($Entry.DellDriverId) for ${name}: $_"
        }
    }

    $name = $Entry.Name
    $fileName = $Entry.FileName
    $cachedPath = Join-Path $modelCacheDir $fileName
    $tempFile = Join-Path $tempDownloadDir $fileName
    $cacheKey = "$Model/$fileName"

    $downloadUrl = $null
    if ($Entry.PSObject.Properties["DirectUrl"] -and $Entry.DirectUrl) {
        $downloadUrl = $Entry.DirectUrl
    }
    elseif ($Entry.PSObject.Properties["CatalogId"] -and $Entry.CatalogId) {
        try {
            $downloadUrl = Resolve-MicrosoftCatalogUrl -CatalogId $Entry.CatalogId
        }
        catch {
            Write-Warning "[CATALOG-WARN] Could not resolve CatalogId $($Entry.CatalogId) for ${name}: $_"
        }
    }

    $downloadedOk = $false
    if ($downloadUrl) {
        try {
            Write-Host "[FETCH] Checking online source for $name..."
            Invoke-WebRequest -Uri $downloadUrl -OutFile $tempFile -UseBasicParsing -UserAgent "Mozilla/5.0"
            if ((Test-Path $tempFile) -and ((Get-Item $tempFile).Length -gt 0)) {
                $downloadedOk = $true
            }
        }
        catch {
            Write-Warning "[FETCH-WARN] Online download unavailable for ${name}: $_"
        }
    }
    $localExists = Test-Path $cachedPath
    $localHash = if ($localExists) { (Get-FileHash -Path $cachedPath -Algorithm SHA256).Hash } else { $null }
    if ($downloadedOk) {
        $onlineHash = (Get-FileHash -Path $tempFile -Algorithm SHA256).Hash
        if ($localExists -and ($localHash -eq $onlineHash)) {
            Write-Host "[NO-OP] $name matches cached SHA-256 ($onlineHash)."
            Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
        }
        else {
            Write-Host "[UPDATE-CACHE] Updating cached $fileName (SHA-256: $onlineHash)."
            Copy-Item -Path $tempFile -Destination $cachedPath -Force
            Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
            $hashManifest[$cacheKey] = $onlineHash
        }
    }
    elseif ($localExists) {
        Write-Host "[RETAIN-LOCAL] Using cached $fileName (SHA-256: $localHash)."
        if (-not $hashManifest.ContainsKey($cacheKey)) {
            $hashManifest[$cacheKey] = $localHash
        }
    }
    else {
        Write-Host "::warning title=Missing Driver Package::Both online source and local cache are missing for '$name' ($fileName). Continuing build without this package."
        return
    }
    # Stage into DISM_Ready and/or SetupComplete
    $stageMode = if ($Entry.PSObject.Properties["StageMode"] -and $Entry.StageMode) { $Entry.StageMode } else { "DISM" }
    $subPath = if ($Entry.PSObject.Properties["ExtractSubPath"]) { $Entry.ExtractSubPath } else { "" }
    if ($stageMode -in @("DISM", "Both")) {
        $targetDir = Join-Path $dismReadyDir $name
        Write-Host "[STAGE-DISM] Extracting $fileName -> Drivers\DISM_Ready$name"
        Expand-DriverPackage -ArchivePath $cachedPath -DestinationDir $targetDir -ExtractSubPath $subPath
    }
    if ($stageMode -in @("SetupComplete", "Both")) {
        $scSubDir = Join-Path $setupCompleteDir $name
        New-Item -ItemType Directory -Path $scSubDir -Force | Out-Null
        Copy-Item -Path $cachedPath -Destination (Join-Path $scSubDir $fileName) -Force
    }
}

# 1. Process Base Model Drivers

if ($IncludeModelDrivers -and ($Model -ne "none-generic")) {
    $manifestPath = Join-Path $repoRoot "Models$Model\drivers.json"
    if (Test-Path $manifestPath) {
        Write-Host "=== Syncing Base Drivers for Model: $Model ==="
        $manifest = Get-Content -Path $manifestPath -Raw | ConvertFrom-Json
        $driverList = if ($manifest -is [System.Array]) { $manifest } elseif ($manifest.PSObject.Properties["Drivers"]) { $manifest.Drivers } else { @($manifest) }
        foreach ($driver in $driverList) {
            if ($null -ne $driver) {
                Sync-ManifestDriver -Entry $driver
            }
        }
    }
    else {
        Write-Host "::warning title=Missing Model Manifest::No drivers.json found at Models$Model\drivers.json. Skipping model drivers."
    }
}
else {
    Write-Host "=== Skipping Base Model Drivers (Model=$Model, IncludeModelDrivers=$IncludeModelDrivers) ==="
}

# 2. Process Repo-Cached Add-on Hardware Drivers (DriverCache\Addon)

if ($IncludeAddonHardware) {
    Write-Host "=== Staging Add-on Hardware Drivers from DriverCache\Addon ==="
    $addonFiles = Get-ChildItem -Path $addonCacheDir -File -ErrorAction SilentlyContinue | Where-Object {
        # For split 7z volumes (.7z.001, .7z.002), only trigger extraction on .001
        if ($.Name -match ".7z.(\d+)$") {
            return ($Matches[1] -eq "001")
        }
        return ($.Extension -in @(".zip", ".7z", ".cab", ".exe"))
    }
    if (-not $addonFiles) {
        Write-Host "::warning title=No Add-on Drivers Found::IncludeAddonHardware was enabled, but DriverCache\Addon\ contains no driver archives."
    }
    else {
        foreach ($addon in $addonFiles) {
            $baseLabel = $addon.Name -replace ".(zip|7z.001|7z|cab|exe)$", ""
            $targetDir = Join-Path $dismReadyDir ("Addon_" + $baseLabel)
            Write-Host "[STAGE-ADDON] Extracting $($addon.Name) -> Drivers\DISM_Ready\Addon_$baseLabel"
            Expand-DriverPackage -ArchivePath $addon.FullName -DestinationDir $targetDir
        }
    }
}
else {
    Write-Host "=== Skipping Add-on Hardware Drivers (IncludeAddonHardware=false) ==="
}

# 3. Persist updated SHA-256 manifest

$hashManifest | ConvertTo-Json -Depth 4 | Set-Content -Path $hashesFile -Encoding UTF8
Write-Host "=== Driver Sync Complete ==="
