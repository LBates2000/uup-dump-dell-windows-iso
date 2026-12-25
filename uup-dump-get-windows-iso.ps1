[CmdletBinding()]
param(
    [string]$WindowsTargetName = 'windows-11',
    [string]$DestinationDirectory = 'output',
    [ValidateSet('x64', 'arm64')]
    [string]$Architecture = 'x64',
    [ValidateSet('Professional', 'ProfessionalWorkstation', 'Core', 'Enterprise')]
    [string]$Edition = 'Professional',
    [string]$Lang = 'en-us',
    [bool]$IncludeApps = $true,
    [string]$DriversDir = 'Drivers\DISM_Ready',
    [string]$SetupScriptsDir = 'Drivers\SetupComplete',
    [string]$IsoExtraDir = 'ISO_Extra',
    [bool]$InstallOffice = $false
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

$uupArch = if ($Architecture -eq 'x64') { 'amd64' } else { 'arm64' }
$uupApiHost = "api.uupdump" + ".net"
$uupWebHost = "uupdump" + ".net"

$searchQuery = "windows 11 $uupArch"
Write-Host "Querying UUP Dump API for '$searchQuery'..."
$listUrl = "https://$uupApiHost/listid.php?search=$([uri]::EscapeDataString($searchQuery))&sortByDate=1"
$listResponse = Invoke-UupApi -Uri $listUrl

$builds = @($listResponse.response.builds.PSObject.Properties | ForEach-Object { $_.Value }) |
    Where-Object {
        $_.title -notmatch 'Insider Preview|Server' -and
        $_.arch -eq $uupArch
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
New-Item -ItemType Directory -Path $DestinationDirectory -Force | Out-Null

$appsFlag = if ($IncludeApps) { "1" } else { "0" }
$packageUrl = "https://$uupWebHost/get.php?id=$buildId&pack=$($Lang.ToLowerInvariant())&edition=$([uri]::EscapeDataString($Edition))&autodl=2&apps=$appsFlag"
$zipPath = Join-Path $buildDir "uup_package.zip"

Write-Host "Downloading UUP converter package (Edition=$Edition, Apps=$appsFlag)..."
Invoke-WebRequest -Uri $packageUrl -OutFile $zipPath -UseBasicParsing
Expand-Archive -Path $zipPath -DestinationPath $buildDir -Force

# Pre-stage bundled aria2c.exe and 7za.exe so uup_download_windows.cmd skips get_aria2.ps1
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

# Patch ConvertConfig.ini for unattended build, latest updates, and driver integration
$convertConfigPath = Join-Path $buildDir "ConvertConfig.ini"
if (Test-Path $convertConfigPath) {
    $config = Get-Content -Path $convertConfigPath -Raw
    $config = $config -replace '(?m)^AutoStart\s*=.*',  'AutoStart    =1'
    $config = $config -replace '(?m)^AutoExit\s*=.*',   'AutoExit     =1'
    $config = $config -replace '(?m)^AddUpdates\s*=.*', 'AddUpdates   =1'
    $config = $config -replace '(?m)^ResetBase\s*=.*',  'ResetBase    =1'
    $config = $config -replace '(?m)^Cleanup\s*=.*',    'Cleanup      =1'
    $config = $config -replace '(?m)^NetFx3\s*=.*',     'NetFx3       =1'
    $config = $config -replace '(?m)^AddDrivers\s*=.*', 'AddDrivers   =1'
    Set-Content -Path $convertConfigPath -Value $config -Encoding ASCII
}

# Stage slipstreamed drivers into UUP converter's Drivers folder
if ((Test-Path $DriversDir) -and (Get-ChildItem -Path $DriversDir -Recurse -File -ErrorAction SilentlyContinue)) {
    $uupDriversDir = Join-Path $buildDir "Drivers"
    New-Item -ItemType Directory -Path $uupDriversDir -Force | Out-Null
    Write-Host "Copying slipstream drivers from $DriversDir to $uupDriversDir..."
    Copy-Item -Path "$DriversDir\*" -Destination $uupDriversDir -Recurse -Force
} else {
    Write-Host "No slipstream drivers found in '$DriversDir'; continuing without DISM driver injection."
}

# Generate SetupComplete.cmd if Office staging or setup scripts exist
New-Item -ItemType Directory -Path $SetupScriptsDir -Force | Out-Null
$setupCmdPath = Join-Path $SetupScriptsDir "SetupComplete.cmd"
$cmdLines = @("@echo off")

if ($InstallOffice -and (Test-Path (Join-Path $SetupScriptsDir "Office\setup.exe"))) {
    $cmdLines += 'if exist "%WINDIR%\Setup\Scripts\Office\setup.exe" ('
    $cmdLines += '    "%WINDIR%\Setup\Scripts\Office\setup.exe" /configure "%WINDIR%\Setup\Scripts\Office\configuration.xml"'
    $cmdLines += ')'
}

if ($cmdLines.Count -gt 1) {
    Set-Content -Path $setupCmdPath -Value ($cmdLines -join "`r`n") -Encoding ASCII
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

# Inject ISO_Extra (autounattend.xml) and $OEM$ SetupComplete scripts into ISO root using oscdimg
$oscdimg = Get-ChildItem -Path "${env:ProgramFiles(x86)}\Windows Kits" -Filter "oscdimg.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($oscdimg) {
    Write-Host "Rebuilding ISO with autounattend.xml and `$OEM`$ overlay using $($oscdimg.FullName)..."
    $isoExtract = Join-Path $buildDir "iso_root"
    New-Item -ItemType Directory -Path $isoExtract -Force | Out-Null
    $mount = Mount-DiskImage -ImagePath $builtIso.FullName -PassThru
    $driveLetter = ($mount | Get-Volume).DriveLetter
    try {
        Copy-Item -Path "${driveLetter}:\*" -Destination $isoExtract -Recurse -Force
    } finally {
        Dismount-DiskImage -ImagePath $builtIso.FullName | Out-Null
    }

    if (Test-Path $IsoExtraDir) {
        Copy-Item -Path "$IsoExtraDir\*" -Destination $isoExtract -Recurse -Force
    }

    if ((Test-Path $SetupScriptsDir) -and (Get-ChildItem -Path $SetupScriptsDir -Recurse -File -ErrorAction SilentlyContinue)) {
        $isoOem = Join-Path $isoExtract "sources\`$OEM`$\`$`$\Setup\Scripts"
        New-Item -ItemType Directory -Path $isoOem -Force | Out-Null
        Copy-Item -Path "$SetupScriptsDir\*" -Destination $isoOem -Recurse -Force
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

$destIsoPath = Join-Path $DestinationDirectory $builtIso.Name
Move-Item -Path $builtIso.FullName -Destination $destIsoPath -Force

$hash = (Get-FileHash -Path $destIsoPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -Path "$destIsoPath.sha256.txt" -Value "$hash  $($builtIso.Name)" -Encoding ASCII

$metadata = [PSCustomObject]@{
    name     = $WindowsTargetName
    title    = $selectedBuild.title
    build    = $selectedBuild.build
    edition  = $Edition
    checksum = $hash
    uupDump  = @{
        id         = $buildId
        packageUrl = $packageUrl
    }
}
$metadata | ConvertTo-Json -Depth 10 | Set-Content -Path "$destIsoPath.json" -Encoding UTF8

Write-Host "Build complete: $destIsoPath (SHA256: $hash)"

