[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$windowsTargetName = 'windows-11',

    [Parameter(Position = 1)]
    [string]$destinationDirectory = 'output',

    [ValidateSet('x64', 'arm64')]
    [string]$architecture = 'x64',

    [ValidateSet('home', 'pro', 'multi', 'core', 'professional')]
    [string]$edition = 'pro',

    [string]$lang = 'en-us',

    [string]$revision = '',

    [switch]$esd,

    [switch]$drivers,

    [string]$driversPath = 'Drivers\DISM_Ready',

    [string]$autounattendPath = 'autounattend.xml',

    [switch]$netfx3
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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

$archMap = @{ 'x64' = 'amd64'; 'arm64' = 'arm64' }
$uupArch = $archMap[$architecture]

$editionMap = @{
    'home'         = 'Core'
    'core'         = 'Core'
    'pro'          = 'Professional'
    'professional' = 'Professional'
    'multi'        = 'Core;Professional'
}
$uupEdition = $editionMap[$edition.ToLowerInvariant()]

$searchQuery = switch -Wildcard ($windowsTargetName.ToLowerInvariant()) {
    'windows-1126h2' { "windows 11 26300 $uupArch" }
    'windows-11new'  { "windows 11 26200 $uupArch" }
    'windows-11'     { "windows 11 $uupArch" }
    default          { "$windowsTargetName $uupArch" }
}

if (-not [string]::IsNullOrWhiteSpace($revision)) {
    $searchQuery = "$searchQuery .$revision"
}

Write-Host "Querying UUP Dump API for '$searchQuery'..."
$listUrl = "https://api.uupdump.net/listid.php?search=$([uri]::EscapeDataString($searchQuery))&sortByDate=1"
$listResponse = Invoke-UupApi -Uri $listUrl

$builds = @($listResponse.response.builds.PSObject.Properties | ForEach-Object { $_.Value }) |
    Where-Object {
        $_.title -notmatch 'Insider Preview|Server|Enterprise' -and
        $_.arch -eq $uupArch
    }

if (-not [string]::IsNullOrWhiteSpace($revision)) {
    $builds = $builds | Where-Object { $_.build -like "*.$revision" }
}

$selectedBuild = $builds | Select-Object -First 1
if (-not $selectedBuild) {
    throw "No matching UUP Dump build found for query '$searchQuery'."
}

$buildId = $selectedBuild.uuid
Write-Host "Selected Build: $($selectedBuild.title) [ID: $buildId, Build: $($selectedBuild.build)]"

$buildDir = Join-Path $PWD "uup_build_$buildId"
if (Test-Path $buildDir) { Remove-Item -Path $buildDir -Recurse -Force }
New-Item -ItemType Directory -Path $buildDir -Force | Out-Null
New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null

$packageUrl = "https://uupdump.net/get.php?id=$buildId&pack=$($lang.ToLowerInvariant())&edition=$([uri]::EscapeDataString($uupEdition))&autodl=2"
$zipPath = Join-Path $buildDir "uup_package.zip"

Write-Host "Downloading UUP converter package from $packageUrl..."
Invoke-WebRequest -Uri $packageUrl -OutFile $zipPath -UseBasicParsing
Expand-Archive -Path $zipPath -DestinationPath $buildDir -Force

# Patch ConvertConfig.ini for unattended build, drivers, .NET 3.5, and compression
$convertConfigPath = Join-Path $buildDir "ConvertConfig.ini"
if (Test-Path $convertConfigPath) {
    $config = Get-Content -Path $convertConfigPath -Raw
    $config = $config -replace '(?m)^AutoStart\s*=.*', 'AutoStart    =1'
    $config = $config -replace '(?m)^ResetBase\s*=.*', 'ResetBase    =1'
    $config = $config -replace '(?m)^Cleanup\s*=.*', 'Cleanup      =1'
    if ($esd) {
        $config = $config -replace '(?m)^wim2esd\s*=.*', 'wim2esd      =1'
    }
    if ($netfx3) {
        $config = $config -replace '(?m)^NetFx3\s*=.*', 'NetFx3       =1'
    }
    if ($drivers) {
        $config = $config -replace '(?m)^AddDrivers\s*=.*', 'AddDrivers   =1'
    }
    Set-Content -Path $convertConfigPath -Value $config -Encoding ASCII
}

# Stage slipstreamed drivers into UUP converter's Drivers folder
if ($drivers) {
    $resolvedDrivers = Resolve-Path $driversPath -ErrorAction SilentlyContinue
    if ($resolvedDrivers -and (Test-Path $resolvedDrivers)) {
        $uupDriversDir = Join-Path $buildDir "Drivers"
        New-Item -ItemType Directory -Path $uupDriversDir -Force | Out-Null
        Write-Host "Copying slipstream drivers from $resolvedDrivers to $uupDriversDir..."
        Copy-Item -Path "$resolvedDrivers\*" -Destination $uupDriversDir -Recurse -Force
    } else {
        Write-Warning "Drivers path '$driversPath' not found; continuing without driver injection."
    }
}

# Stage autounattend.xml and SetupComplete.cmd into UUP converter's $OEM$ overlay if supported, or post-ISO injection
$oemSetupScripts = Join-Path $buildDir "sources\`$OEM`$\`$`$\Setup\Scripts"
if (Test-Path "Drivers\SetupComplete\SetupComplete.cmd") {
    New-Item -ItemType Directory -Path $oemSetupScripts -Force | Out-Null
    Copy-Item -Path "Drivers\SetupComplete\*" -Destination $oemSetupScripts -Recurse -Force
    Write-Host "Staged SetupComplete.cmd into `$OEM`$\`$`$\Setup\Scripts."
}

Push-Location $buildDir
try {
    # Ensure uup_download_windows.cmd does not pause at the end
    $cmdPath = Join-Path $buildDir "uup_download_windows.cmd"
    $cmdContent = Get-Content -Path $cmdPath -Raw
    $cmdContent = $cmdContent -replace '(?i)pause', 'rem pause'
    Set-Content -Path $cmdPath -Value $cmdContent -Encoding ASCII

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

# Inject autounattend.xml into ISO root using oscdimg if provided
$resolvedUnattend = Resolve-Path $autounattendPath -ErrorAction SilentlyContinue
if ($resolvedUnattend -and (Test-Path $resolvedUnattend)) {
    $oscdimg = Get-ChildItem -Path "${env:ProgramFiles(x86)}\Windows Kits" -Filter "oscdimg.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($oscdimg) {
        Write-Host "Rebuilding ISO with autounattend.xml at root using $($oscdimg.FullName)..."
        $isoExtract = Join-Path $buildDir "iso_root"
        New-Item -ItemType Directory -Path $isoExtract -Force | Out-Null
        $mount = Mount-DiskImage -ImagePath $builtIso.FullName -PassThru
        $driveLetter = ($mount | Get-Volume).DriveLetter
        try {
            Copy-Item -Path "${driveLetter}:\*" -Destination $isoExtract -Recurse -Force
        } finally {
            Dismount-DiskImage -ImagePath $builtIso.FullName | Out-Null
        }
        Copy-Item -Path $resolvedUnattend -Destination (Join-Path $isoExtract "autounattend.xml") -Force
        if (Test-Path "Drivers\SetupComplete\SetupComplete.cmd") {
            $isoOem = Join-Path $isoExtract "sources\`$OEM`$\`$`$\Setup\Scripts"
            New-Item -ItemType Directory -Path $isoOem -Force | Out-Null
            Copy-Item -Path "Drivers\SetupComplete\*" -Destination $isoOem -Recurse -Force
        }
        $patchedIsoPath = Join-Path $buildDir "Patched_$($builtIso.Name)"
        $bootData = "2#p0,e,b`"$isoExtract\boot\etfsboot.com`"#pEF,e,b`"$isoExtract\efi\microsoft\boot\efisys_noprompt.bin`""
        & $oscdimg.FullName -m -o -u2 -udfver102 -bootdata:$bootData $isoExtract $patchedIsoPath
        if ($LASTEXITCODE -eq 0 -and (Test-Path $patchedIsoPath)) {
            Move-Item -Path $patchedIsoPath -Destination $builtIso.FullName -Force
        }
    } else {
        Write-Warning "oscdimg.exe not found; copy autounattend.xml to the root of your USB drive after flashing with Rufus."
    }
}

$destIsoPath = Join-Path $destinationDirectory $builtIso.Name
Move-Item -Path $builtIso.FullName -Destination $destIsoPath -Force

$hash = (Get-FileHash -Path $destIsoPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -Path "$destIsoPath.sha256.txt" -Value "$hash  $($builtIso.Name)" -Encoding ASCII

$metadata = [PSCustomObject]@{
    name     = $windowsTargetName
    title    = $selectedBuild.title
    build    = $selectedBuild.build
    checksum = $hash
    uupDump  = @{
        id         = $buildId
        packageUrl = $packageUrl
    }
}
$metadata | ConvertTo-Json -Depth 10 | Set-Content -Path "$destIsoPath.json" -Encoding UTF8

Write-Host "Build complete: $destIsoPath (SHA256: $hash)"
