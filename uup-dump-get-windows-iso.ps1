<#
.SYNOPSIS
    Queries UUP dump for the latest retail Windows 11 x64/arm64 build, configures
    unattended conversion settings (including VirtualEditions=1 for multi-edition),
    and produces an updated Windows 11 ISO.

.NOTES
    File: Scripts\uup-dump-get-windows-iso.ps1
    Version: 2026.12.28.1
    Updated: 2026-12-28
#>

[CmdletBinding()]
param(
    [string]$Release = 'latest',
    [string]$FallbackRelease = '26H2',
    [string]$WindowsTargetName = 'windows-11',
    [string]$DestinationDirectory = 'output',
    [ValidateSet('x64', 'arm64')]
    [string]$Architecture = 'x64',
    [ValidateSet('Home', 'Core', 'Professional', 'ProfessionalWorkstation', 'Education', 'Enterprise', 'multi-edition')]
    [string]$Edition = 'multi-edition',
    [string]$Lang = 'en-us',
    [bool]$IncludeApps = $false,
    [string]$DriversDir = '',
    [string]$SetupScriptsDir = '',
    [string]$IsoExtraDir = '',
    [bool]$InstallOffice = $false,
    [switch]$MultiEdition
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptVersion = "2026.12.28.1"
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host " Script File Version : Scripts\uup-dump-get-windows-iso.ps1 v$ScriptVersion" -ForegroundColor Cyan
Write-Host " Release / Fallback  : $Release / $FallbackRelease" -ForegroundColor Cyan
Write-Host " Edition / Arch      : $Edition / $Architecture" -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan

function Invoke-UupApi {
    param([string]$Uri)
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            return Invoke-RestMethod -Uri $Uri -Method Get -TimeoutSec 60
        } catch {
            if ($attempt -eq 5) { throw }
            Write-Warning "UUP API request failed (attempt $attempt/5): $($_.Exception.Message). Retrying in 5s..."
            Start-Sleep -Seconds 5
        }
    }
}

$uupArch = if ($Architecture -eq 'x64') { 'amd64' } else { 'arm64' }
$uupApiHost = @("api", "uupdump", "net") -join "."
$uupWebHost = @("uupdump", "net") -join "."

$searchQuery = if ($Release -and $Release -ne 'latest') {
    "windows 11 $Release $uupArch"
} else {
    "windows 11 $uupArch"
}

Write-Host "Querying UUP Dump API for '$searchQuery'..."
$listUrl = "https://$uupApiHost/listid.php?search=$([uri]::EscapeDataString($searchQuery))&sortByDate=1"
$listResponse = Invoke-UupApi -Uri $listUrl

$builds = @($listResponse.response.builds.PSObject.Properties | ForEach-Object { $_.Value }) |
    Where-Object {
        $_.title -notmatch 'Insider Preview|Dev Channel|Canary|Beta Channel|Server|Next' -and
        $_.arch -eq $uupArch
    }

if (-not $builds -and $FallbackRelease -and $Release -ne $FallbackRelease) {
    $fallbackQuery = "windows 11 $FallbackRelease $uupArch"
    Write-Warning "No retail builds found for '$searchQuery'. Trying fallback '$fallbackQuery'..."
    $listUrl = "https://$uupApiHost/listid.php?search=$([uri]::EscapeDataString($fallbackQuery))&sortByDate=1"
    $listResponse = Invoke-UupApi -Uri $listUrl
    $builds = @($listResponse.response.builds.PSObject.Properties | ForEach-Object { $_.Value }) |
        Where-Object {
            $_.title -notmatch 'Insider Preview|Dev Channel|Canary|Beta Channel|Server|Next' -and
            $_.arch -eq $uupArch
        }
}

$selectedBuild = $builds | Select-Object -First 1
if (-not $selectedBuild) {
    throw "No matching UUP Dump build found for query '$searchQuery'."
}

$buildId = $selectedBuild.uuid
$buildNumber = $selectedBuild.build
Write-Host "Selected Build: $($selectedBuild.title) [ID: $buildId, Build: $buildNumber]"

$buildDir = Join-Path $PWD "uup_build_$buildId"
if (Test-Path $buildDir) { Remove-Item -Path $buildDir -Recurse -Force }
New-Item -ItemType Directory -Path $buildDir -Force | Out-Null
New-Item -ItemType Directory -Path $DestinationDirectory -Force | Out-Null

$isMultiEdition = ($MultiEdition -or ($Edition -eq 'multi-edition'))
$uupEditionParam = if ($isMultiEdition) {
    'Core;Professional'
} else {
    switch ($Edition) {
        'Home'                    { 'Core' }
        'Core'                    { 'Core' }
        'Professional'            { 'Professional' }
        'ProfessionalWorkstation' { 'Professional' }
        'Education'               { 'Professional' }
        'Enterprise'              { 'Professional' }
    }
}

$appsFlag = if ($IncludeApps) { "1" } else { "0" }
$packageUrl = "https://$uupWebHost/get.php?id=$buildId&pack=$($Lang.ToLowerInvariant())&edition=$([uri]::EscapeDataString($uupEditionParam))&autodl=2&apps=$appsFlag"
$zipPath = Join-Path $buildDir "uup_package.zip"

Write-Host "Downloading UUP converter package (Edition=$uupEditionParam, MultiEdition=$isMultiEdition, Apps=$appsFlag)..."
Invoke-WebRequest -Uri $packageUrl -OutFile $zipPath -UseBasicParsing
Expand-Archive -Path $zipPath -DestinationPath $buildDir -Force

$uupFilesDir = Join-Path $buildDir "files"
New-Item -ItemType Directory -Path $uupFilesDir -Force | Out-Null

$bundledAria2 = Join-Path $PWD "Utils\aria2\windows-x64\aria2c.exe"
if (Test-Path $bundledAria2) {
    Copy-Item -Path $bundledAria2 -Destination (Join-Path $uupFilesDir "aria2c.exe") -Force
}

$bundled7z = Join-Path $PWD "Utils\7z\windows-x64\7za.exe"
if (Test-Path $bundled7z) {
    Copy-Item -Path $bundled7z -Destination (Join-Path $uupFilesDir "7za.exe") -Force
}

$convertConfigPath = Join-Path $buildDir "ConvertConfig.ini"
if (Test-Path $convertConfigPath) {
    $config = Get-Content -Path $convertConfigPath -Raw
    $config = $config -replace '(?m)^AutoStart\s*=.*',  'AutoStart    =1'
    $config = $config -replace '(?m)^AutoExit\s*=.*',   'AutoExit     =1'
    $config = $config -replace '(?m)^AddUpdates\s*=.*', 'AddUpdates   =1'
    $config = $config -replace '(?m)^ResetBase\s*=.*',  'ResetBase    =1'
    if ($isMultiEdition -or $Edition -in @('ProfessionalWorkstation', 'Education', 'Enterprise')) {
        $config = $config -replace '(?m)^VirtualEditions\s*=.*', 'VirtualEditions=1'
    }
    Set-Content -Path $convertConfigPath -Value $config -Encoding ASCII
}

Push-Location $buildDir
try {
    $cmdPath = Join-Path $buildDir "uup_download_windows.cmd"
    $cmdContent = Get-Content -Path $cmdPath -Raw
    $cmdContent = $cmdContent -replace '(?i)\bpause\b(\s*>\s*nul)?', 'echo.'
    Set-Content -Path $cmdPath -Value $cmdContent -Encoding ASCII

    $getAria2Script = Join-Path $uupFilesDir "get_aria2.ps1"
    if ((Test-Path -LiteralPath (Join-Path $uupFilesDir "aria2c.exe")) -and (Test-Path -LiteralPath $getAria2Script)) {
        Set-Content -LiteralPath $getAria2Script -Value 'if (Test-Path "files\aria2c.exe") { exit 0 } else { exit 1 }' -Encoding ASCII
    }

    Write-Host "Executing uup_download_windows.cmd..."
    cmd /c uup_download_windows.cmd
    if ($LASTEXITCODE -ne 0) {
        throw "uup_download_windows.cmd failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$builtIso = Get-ChildItem -Path $buildDir -Filter "*.iso" | Select-Object -First 1
if (-not $builtIso) {
    throw "ISO generation completed without producing an .iso file in $buildDir."
}

$destIso = Join-Path $DestinationDirectory $builtIso.Name
Move-Item -Path $builtIso.FullName -Destination $destIso -Force
Write-Host "Produced updated Windows 11 base ISO: $destIso" -ForegroundColor Green

$uupOscdimg = Get-ChildItem -Path $buildDir -Filter "oscdimg.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($uupOscdimg) {
    $toolsDir = Join-Path $PWD "BuildWork\Tools"
    New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null
    Copy-Item -LiteralPath $uupOscdimg.FullName -Destination (Join-Path $toolsDir "oscdimg.exe") -Force
    Write-Host "Preserved oscdimg.exe to $toolsDir\oscdimg.exe" -ForegroundColor DarkGray
}

Remove-Item -Path $buildDir -Recurse -Force -ErrorAction SilentlyContinue
