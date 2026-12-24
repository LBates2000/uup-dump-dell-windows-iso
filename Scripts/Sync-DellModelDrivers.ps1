[CmdletBinding()]
param(
    [string]$ModelId = 'optiplex-790',
    [string]$RepoDriverCacheDir = 'DriverCache',
    [string]$OutputDir = 'Drivers',
    [switch]$IncludeModelDrivers,
    [switch]$IncludeAddonHardware
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Path $RepoDriverCacheDir -Force | Out-Null
$dismReadyDir = Join-Path $OutputDir 'DISM_Ready'
$setupCompleteDir = Join-Path $OutputDir 'SetupComplete'
$tempDownloadDir = Join-Path $OutputDir 'TempDownloads'
New-Item -ItemType Directory -Path $dismReadyDir -Force | Out-Null
New-Item -ItemType Directory -Path $setupCompleteDir -Force | Out-Null
New-Item -ItemType Directory -Path $tempDownloadDir -Force | Out-Null

function Get-7ZipPath {
    $cmd = Get-Command 7z.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = "C:\Program Files\7-Zip\7z.exe"
    if (Test-Path $fallback) { return $fallback }
    return $null
}

function Get-MicrosoftUpdateCatalogUrl {
    param([string]$UpdateId)
    try {
        $postBody = "updateIDs=$([uri]::EscapeDataString("[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$UpdateId`",`"updateID`":`"$UpdateId`"}]"))"
        $resp = Invoke-RestMethod -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' `
            -Method Post `
            -Body $postBody `
            -ContentType 'application/x-www-form-urlencoded' `
            -TimeoutSec 30
        if ($resp -match "downloadInformation\[0\]\.files\[0\]\.url\s*=\s*'([^']+)'") {
            return $Matches[1]
        }
    } catch {
        Write-Warning "Failed to resolve Microsoft Update Catalog URL for $UpdateId : $($_.Exception.Message)"
    }
    return $null
}

$defaultModelManifests = @{
    'optiplex-790' = @(
        @{
            Name      = 'Intel_HD_Graphics_2000_3000_9.17.10.4459'
            FileName  = 'intel_hd_9.17.10.4459_x64.cab'
            CatalogId = '35da9f56-3f31-4b6e-9cd7-7b89c3cfacdc'
            DirectUrl = ''
            Notes     = 'Microsoft Update Catalog WDDM 1.2 x64 driver for Sandy Bridge PCI\VEN_8086&DEV_0102/0112/0122'
        },
        @{
            Name      = 'Dell_OptiPlex_790_Win7_x64_Enterprise_CAB'
            FileName  = '790-win7-A06-H11C5.CAB'
            CatalogId = ''
            DirectUrl = 'https://downloads.dell.com/FOLDER01528379M/1/790-win7-A06-H11C5.CAB'
            Notes     = 'Dell Enterprise CAB containing legacy Intel MEI (heci.inf), Q65 Chipset, Intel 82579LM, and Realtek ALC269'
        },
        @{
            Name      = 'Intel_MEI_Legacy_Dell_DUP'
            FileName  = 'Chipset_Driver_7733V_WN32_9.5.24.1790_A01.EXE'
            CatalogId = ''
            DirectUrl = 'https://downloads.dell.com/FOLDER01937658M/1/Chipset_Driver_7733V_WN32_9.5.24.1790_A01.EXE'
            Notes     = 'Legacy Intel Management Engine Interface driver for PCI\VEN_8086&DEV_1C3A'
        },
        @{
            Name      = 'Intel_82579LM_Gigabit_12.13.17.4'
            FileName  = 'Network_Driver_F91P0_WN32_12.13.17.4_A00.EXE'
            CatalogId = ''
            DirectUrl = 'https://downloads.dell.com/FOLDER03266779M/1/Network_Driver_F91P0_WN32_12.13.17.4_A00.EXE'
            Notes     = 'Dell Intel 82579LM Gigabit Ethernet driver (PCI\VEN_8086&DEV_1502)'
        }
    )
}

$externalModelJson = Join-Path "Models" (Join-Path $ModelId "drivers.json")
$activeModelDrivers = @()
if (Test-Path $externalModelJson) {
    Write-Host "[MODEL-CONFIG] Loading driver manifest from $externalModelJson..."
    $activeModelDrivers = @(Get-Content -Path $externalModelJson -Raw | ConvertFrom-Json)
} elseif ($defaultModelManifests.ContainsKey($ModelId)) {
    $activeModelDrivers = $defaultModelManifests[$ModelId]
}

$manifestHashFile = Join-Path $RepoDriverCacheDir 'driver_hashes.json'
$storedHashes = @{}
if (Test-Path $manifestHashFile) {
    $parsed = Get-Content -Path $manifestHashFile -Raw | ConvertFrom-Json
    foreach ($prop in $parsed.PSObject.Properties) {
        $storedHashes[$prop.Name] = $prop.Value
    }
}

$7zExe = Get-7ZipPath

function Expand-DriverPackage {
    param([string]$ArchivePath, [string]$DestinationDir)
    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    $ext = [System.IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()
    Write-Host "[EXTRACT] Extracting $(Split-Path -Leaf $ArchivePath) into $DestinationDir..."
    if ($ext -eq '.cab') {
        cmd /c "expand `"$ArchivePath`" -F:* `"$DestinationDir`"" | Out-Null
    } elseif ($ext -eq '.zip') {
        Expand-Archive -Path $ArchivePath -DestinationPath $DestinationDir -Force
    } elseif ($ext -eq '.001' -or $ext -eq '.7z') {
        if (-not $7zExe) { throw "7z.exe is required to extract $ArchivePath." }
        & $7zExe x $ArchivePath "-o$DestinationDir" -y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7z extraction failed for $ArchivePath (exit code $LASTEXITCODE)." }
    } elseif ($ext -eq '.exe') {
        if ($7zExe) {
            & $7zExe x $ArchivePath "-o$DestinationDir" -y | Out-Null
        } else {
            cmd /c "`"$ArchivePath`" /s /e=`"$DestinationDir`"" | Out-Null
        }
    }
}

# 1. Sync & Extract Base Model Drivers strictly under DriverCache\<ModelId>if ($IncludeModelDrivers) {
    $modelCacheDir = Join-Path $RepoDriverCacheDir $ModelId
    New-Item -ItemType Directory -Path $modelCacheDir -Force | Out-Null

    if ($activeModelDrivers.Count -eq 0 -and $ModelId -ne 'none-generic') {
        Write-Warning "[MODEL-SKELETON] No driver entries configured yet for '$ModelId'. Populate Models\$ModelId\drivers.json."
    }

    foreach ($entry in $activeModelDrivers) {
        $cachedFilePath = Join-Path $modelCacheDir $entry.FileName
        $localExists = Test-Path $cachedFilePath
        $localHash = if ($localExists) { (Get-FileHash -Path $cachedFilePath -Algorithm SHA256).Hash.ToLowerInvariant() } else { $null }

        $resolvedUrl = $entry.DirectUrl
        if ([string]::IsNullOrWhiteSpace($resolvedUrl) -and -not [string]::IsNullOrWhiteSpace($entry.CatalogId)) {
            $resolvedUrl = Get-MicrosoftUpdateCatalogUrl -UpdateId $entry.CatalogId
        }

        $onlineSuccess = $false
        $tempFile = Join-Path $tempDownloadDir $entry.FileName

        if (-not [string]::IsNullOrWhiteSpace($resolvedUrl)) {
            try {
                Write-Host "[CHECK-ONLINE] Downloading $($entry.Name) from $resolvedUrl to verify hash..."
                Invoke-WebRequest -Uri $resolvedUrl -OutFile $tempFile -UseBasicParsing -TimeoutSec 120
                if ((Test-Path $tempFile) -and ((Get-Item $tempFile).Length -gt 0)) {
                    $onlineSuccess = $true
                }
            } catch {
                Write-Warning "[SOURCE-UNAVAILABLE] Online download failed for $($entry.Name): $($_.Exception.Message)"
            }
        }

        if ($onlineSuccess) {
            $onlineHash = (Get-FileHash -Path $tempFile -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($localExists -and ($localHash -eq $onlineHash)) {
                Write-Host "[NO-OP] $($entry.Name): Local hash matches online source ($localHash)."
                Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
            } else {
                Write-Host "[UPDATED-CACHE] $($entry.Name): Saving verified download ($onlineHash) to $cachedFilePath..."
                Move-Item -Path $tempFile -Destination $cachedFilePath -Force
                $storedHashes["$ModelId/$($entry.FileName)"] = $onlineHash
                $localExists = $true
            }
        } elseif ($localExists) {
            Write-Warning "[RETAIN-LOCAL] $($entry.Name): Download source unavailable; retaining cached local file ($localHash)."
            $storedHashes["$ModelId/$($entry.FileName)"] = $localHash
        } else {
            $errMsg = "[MISSING-DRIVER-WARNING] Both local cached file ('$cachedFilePath') and online source for '$($entry.Name)' ($($entry.Notes)) are missing! Build will continue without this driver."
            Write-Warning $errMsg
            if ($env:GITHUB_ACTIONS -eq 'true') {
                Write-Output "::warning title=Missing Driver ($($entry.Name))::$errMsg"
            }
            continue
        }

        if ($localExists) {
            Expand-DriverPackage -ArchivePath $cachedFilePath -DestinationDir (Join-Path $dismReadyDir $entry.Name)
        }
    }
}

# 2. Extract Repo-Maintained Add-on Hardware Drivers strictly from DriverCache\Addonif ($IncludeAddonHardware) {
    $addonDir = Join-Path $RepoDriverCacheDir 'Addon'
    New-Item -ItemType Directory -Path $addonDir -Force | Out-Null

    $addonArchives = @(Get-ChildItem -Path $addonDir -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -in @('.zip', '.cab', '.7z', '.exe') -or $_.Name -match '\.7z\.001$'
    })

    if ($addonArchives.Count -eq 0) {
        $warnAddon = "[ADDON-EMPTY-WARNING] IncludeAddonHardware was enabled, but no driver archives were found in DriverCache\Addon\."
        Write-Warning $warnAddon
        if ($env:GITHUB_ACTIONS -eq 'true') {
            Write-Output "::warning title=No Add-on Drivers Found::$warnAddon"
        }
    } else {
        foreach ($arch in $addonArchives) {
            $cleanName = $arch.BaseName -replace '\.7z$', ''
            Expand-DriverPackage -ArchivePath $arch.FullName -DestinationDir (Join-Path $dismReadyDir "Addon_$cleanName")
        }
    }
}

$storedHashes | ConvertTo-Json -Depth 5 | Set-Content -Path $manifestHashFile -Encoding UTF8

# Generate SetupComplete.cmd (pins heci.inf on OptiPlex 790 if present)
$setupCompleteContent = @"
@echo off
for /r "C:\Windows\System32\DriverStore\FileRepository" %%F in (heci.inf) do (
    pnputil /add-driver "%%F" /install
)
exit /b 0
"@
Set-Content -Path (Join-Path $setupCompleteDir 'SetupComplete.cmd') -Value $setupCompleteContent -Encoding ASCII
Write-Host "Driver sync and staging complete for model '$ModelId'."
