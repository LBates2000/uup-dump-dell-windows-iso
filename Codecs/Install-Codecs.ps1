<#
.SYNOPSIS
    Installs any remaining runtime codec Appx/MSIX bundles, ordered OEM EXE keys (such as Dolby Atmos OEM Access Key),
    and optional Microsoft Store / winget fallback codec packages during SetupComplete.
.NOTES
    File: Codecs\Install-Codecs.ps1
    Version: 2026.12.24.6
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$CodecsDir = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"
$ScriptVersion = "2026.12.24.6"

$LogFile = Join-Path $env:WINDIR "Temp\Install-Codecs.log"
Start-Transcript -Path $LogFile -Append | Out-Null

try {
    Write-Host "[Install-Codecs v$ScriptVersion] Starting..." -ForegroundColor Cyan
    $manifestPath = Join-Path $CodecsDir "codecs.json"
    $packagesDir  = Join-Path $CodecsDir "Packages"

    if (Test-Path -LiteralPath $packagesDir) {
        $bundles = Get-ChildItem -LiteralPath $packagesDir -Include "*.appx","*.appxbundle","*.msix","*.msixbundle" -File -Recurse
        foreach ($b in $bundles) {
            Write-Host "[Install-Codecs] Provisioning local bundle: $($b.Name) ..." -ForegroundColor Cyan
            $lic = Get-ChildItem -LiteralPath $b.DirectoryName -Filter "*License*.xml" -File | Select-Object -First 1
            if ($lic) {
                Add-AppxProvisionedPackage -Online -PackagePath $b.FullName -LicensePath $lic.FullName -ErrorAction SilentlyContinue | Out-Null
            }
            else {
                Add-AppxProvisionedPackage -Online -PackagePath $b.FullName -SkipLicense -ErrorAction SilentlyContinue | Out-Null
            }
        }
    }

    if (Test-Path -LiteralPath $manifestPath) {
        $config = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

        if ($config.orderedExeInstallers -and (Test-Path -LiteralPath $packagesDir)) {
            foreach ($exe in $config.orderedExeInstallers) {
                if (-not [bool]$exe.enabled) { continue }
                $exePath = Join-Path $packagesDir $exe.fileName
                if (Test-Path -LiteralPath $exePath) {
                    Write-Host "[Install-Codecs] Running OEM installer: $($exe.fileName) ..." -ForegroundColor Cyan
                    $args = if ($exe.silentArgs) { $exe.silentArgs } else { "/s" }
                    Start-Process -FilePath $exePath -ArgumentList $args -Wait -NoNewWindow
                }
                else {
                    Write-Warning "[Install-Codecs] Enabled OEM installer not found: $exePath"
                }
            }
        }

        if ([bool]$config.enableOnlineStoreFallback -and $config.offlineAppxPackages) {
            $wingetCmd = Get-Command winget.exe -ErrorAction SilentlyContinue
            if ($wingetCmd) {
                foreach ($pkg in $config.offlineAppxPackages) {
                    if ($pkg.wingetId) {
                        Write-Host "[Install-Codecs] Installing via winget msstore: $($pkg.name) [$($pkg.wingetId)] ..." -ForegroundColor Cyan
                        & $wingetCmd.Source install --id $pkg.wingetId --source msstore --exact --silent --accept-package-agreements --accept-source-agreements
                    }
                }
            }
        }
    }
}
finally {
    Stop-Transcript | Out-Null
}
