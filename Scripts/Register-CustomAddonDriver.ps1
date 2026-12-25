<#
.SYNOPSIS
    Universal framework script to package, register, and stage any custom or third-party
    add-on hardware driver (GPU, NIC, Thunderbolt AIC, USB-C card, Wi-Fi/BT, SATA HBA)
    into the repository's Addon framework.

.PARAMETER AddonName
    Clean folder slug for the add-on hardware (e.g., 'Nvidia-RTX-3080Ti', 'Intel-X540-10GbE', 'Intel-AlpineRidge-TB3').

.PARAMETER SourcePath
    Path to a folder containing extracted driver files, or a .zip / .cab / .exe package.

.PARAMETER DellModel
    Target Dell model slug (e.g., 'precision-3630', 'xps-8900'). Mutually exclusive with -SharedFleet.

.PARAMETER SharedFleet
    Stages the add-on into DriverCache\_SharedAddons\<AddonName>\ so any model with
    includeSharedAddons enabled automatically picks it up during Sync-DellModelDrivers.ps1.

.PARAMETER PinHardwareIds
    Optional list of PnP Hardware IDs (e.g., 'PCI\VEN_10DE&DEV_2208') to explicitly record in addon.json
    for autounattend.xml / legacy driver lock enforcement.

.PARAMETER Force
    Overwrites an existing add-on folder with the same name.
#>

[CmdletBinding(DefaultParameterSetName = "ModelScoped")]
param(
    [Parameter(Mandatory = $true)]
    [string]$AddonName,

    [Parameter(Mandatory = $true)]
    [string]$SourcePath,

    [Parameter(Mandatory = $true, ParameterSetName = "ModelScoped")]
    [string]$DellModel,

    [Parameter(Mandatory = $true, ParameterSetName = "FleetShared")]
    [switch]$SharedFleet,

    [Parameter(Mandatory = $false)]
    [string[]]$PinHardwareIds = @(),

    [Parameter(Mandatory = $false)]
    [string]$Notes = "",

    [Parameter(Mandatory = $false)]
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path,

    [Parameter(Mandatory = $false)]
    [string]$CacheRoot,

    [Parameter(Mandatory = $false)]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $CacheRoot) {
    $CacheRoot = Join-Path $RepoRoot "DriverCache"
}

if (-not (Test-Path -LiteralPath $SourcePath)) {
    throw "SourcePath not found: $SourcePath"
}

$SafeAddonSlug = ($AddonName -replace '[^A-Za-z0-9._-]', '_').Trim('_')
if ([string]::IsNullOrWhiteSpace($SafeAddonSlug)) {
    throw "AddonName produced an empty slug."
}

if ($SharedFleet) {
    $TargetBaseDir = Join-Path $CacheRoot "_SharedAddons"
    $ScopeLabel    = "Fleet-Wide (_SharedAddons)"
}
else {
    $TargetBaseDir = Join-Path (Join-Path $CacheRoot $DellModel) "Addon"
    $ScopeLabel    = "Model-Scoped ($DellModel)"
}

$DestDir = Join-Path $TargetBaseDir $SafeAddonSlug

if (Test-Path -LiteralPath $DestDir) {
    if (-not $Force) {
        throw "Add-on destination already exists: $DestDir. Re-run with -Force to overwrite."
    }
    Remove-Item -LiteralPath $DestDir -Recurse -Force
}

New-Item -ItemType Directory -Path $DestDir -Force | Out-Null

$ResolvedSource = (Resolve-Path -LiteralPath $SourcePath).Path
$SourceItem = Get-Item -LiteralPath $ResolvedSource

if ($SourceItem.PSIsContainer) {
    Write-Host "[Register-Addon] Copying driver directory from $ResolvedSource ..." -ForegroundColor Cyan
    Copy-Item -Path (Join-Path $ResolvedSource "*") -Destination $DestDir -Recurse -Force
}
else {
    $ext = $SourceItem.Extension.ToLowerInvariant()
    switch ($ext) {
        ".zip" {
            Write-Host "[Register-Addon] Expanding ZIP archive -> $DestDir ..." -ForegroundColor Cyan
            Expand-Archive -LiteralPath $ResolvedSource -DestinationPath $DestDir -Force
        }
        ".cab" {
            Write-Host "[Register-Addon] Expanding CAB archive -> $DestDir ..." -ForegroundColor Cyan
            $proc = Start-Process -FilePath "expand.exe" -ArgumentList @("`"$ResolvedSource`"", "-F:*", "`"$DestDir`"") -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -ne 0) {
                throw "expand.exe failed on $ResolvedSource (ExitCode: $($proc.ExitCode))"
            }
        }
        ".exe" {
            Write-Host "[Register-Addon] Extracting EXE package -> $DestDir ..." -ForegroundColor Cyan
            $proc = Start-Process -FilePath $ResolvedSource -ArgumentList @("/s", "/e=`"$DestDir`"") -Wait -NoNewWindow -PassThru
            if ($proc.ExitCode -notin @(0, 2)) {
                Write-Warning "Extractor exited with code $($proc.ExitCode). Verifying whether .inf files were extracted..."
            }
        }
        default {
            throw "Unsupported SourcePath file type '$ext'. Provide an extracted directory, .zip, .cab, or .exe."
        }
    }
}

Get-ChildItem -LiteralPath $DestDir -Directory -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(x86|win32|i386|32bit)$' } |
    ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }

$infFiles = Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -File -Recurse
if (-not $infFiles -or $infFiles.Count -eq 0) {
    throw "No .inf driver files found inside $DestDir after staging. If using a proprietary installer (e.g., NVIDIA/AMD), extract it first with 7-Zip and pass the extracted folder to -SourcePath."
}

$discoveredHwIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$infSummaries = @()

foreach ($inf in $infFiles) {
    $lines = Get-Content -LiteralPath $inf.FullName -ErrorAction SilentlyContinue
    $driverVer = ""
    $localHwIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($line in $lines) {
        $t = $line.Trim()
        if ($t.StartsWith(";") -or [string]::IsNullOrWhiteSpace($t)) { continue }
        if (-not $driverVer -and $t -match '^\s*DriverVer\s*=\s*(.+)$') {
            $driverVer = $Matches[1].Trim()
        }
        if ($t -match '((?:PCI|USB|ACPI|HDAUDIO|HID|SWC|ROOT|BTHENUM)\\[A-Z0-9_&]+)') {
            $id = $Matches[1].ToUpperInvariant()
            [void]$localHwIds.Add($id)
            [void]$discoveredHwIds.Add($id)
        }
    }

    $infSummaries += [PSCustomObject]@{
        infName      = $inf.Name
        relativePath = $inf.FullName.Substring($DestDir.Length).TrimStart('\')
        driverVer    = $driverVer
        hardwareIds  = @($localHwIds | Sort-Object)
    }
}

foreach ($pin in $PinHardwareIds) {
    if (-not [string]::IsNullOrWhiteSpace($pin)) {
        [void]$discoveredHwIds.Add($pin.Trim().ToUpperInvariant())
    }
}

$manifest = [PSCustomObject]@{
    addonName           = $SafeAddonSlug
    scope               = $ScopeLabel
    enabled             = $true
    registeredAtUtc     = (Get-Date).ToUniversalTime().ToString("o")
    notes               = $Notes
    pinnedHardwareIds   = @($PinHardwareIds | ForEach-Object { $_.Trim().ToUpperInvariant() } | Where-Object { $_ })
    detectedHardwareIds = @($discoveredHwIds | Sort-Object)
    infFiles            = $infSummaries
}

$manifestPath = Join-Path $DestDir "addon.json"
$manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

Write-Host "=== Add-on Registered Successfully ===" -ForegroundColor Green
Write-Host "  Scope       : $ScopeLabel"
Write-Host "  Destination : $DestDir"
Write-Host "  INF Count   : $($infFiles.Count)"
Write-Host "  Hardware IDs: $($discoveredHwIds.Count) detected"
Write-Host "  Manifest    : $manifestPath"
