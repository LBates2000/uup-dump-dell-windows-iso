<#
.SYNOPSIS
    Installs enabled offline installers and winget packages defined in Apps\apps.json
    during Windows SetupComplete post-install provisioning.
.NOTES
    File: Apps\Install-Apps.ps1
    Version: 2026.12.24.6
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$AppsDir = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"
$ScriptVersion = "2026.12.24.6"

$LogFile = Join-Path $env:WINDIR "Temp\Install-Apps.log"
Start-Transcript -Path $LogFile -Append | Out-Null

try {
    Write-Host "[Install-Apps v$ScriptVersion] Starting..." -ForegroundColor Cyan
    $manifestPath = Join-Path $AppsDir "apps.json"
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        Write-Warning "[Install-Apps] Manifest not found at $manifestPath"
        return
    }

    $config = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

    $offlineDir = Join-Path $AppsDir "OfflineInstallers"
    if ($config.offlineInstallers -and (Test-Path -LiteralPath $offlineDir)) {
        foreach ($item in $config.offlineInstallers) {
            if (-not [bool]$item.enabled) { continue }
            $installerPath = Join-Path $offlineDir $item.fileName
            if (-not (Test-Path -LiteralPath $installerPath)) {
                Write-Warning "[Install-Apps] Missing offline installer: $installerPath"
                continue
            }

            Write-Host "[Install-Apps] Installing offline package: $($item.fileName) ..." -ForegroundColor Cyan
            $ext = [System.IO.Path]::GetExtension($installerPath).ToLowerInvariant()
            if ($ext -eq ".msi") {
                $args = @("/i", "`"$installerPath`"", "/qn", "/norestart")
                if ($item.silentArgs) { $args += $item.silentArgs }
                Start-Process -FilePath "msiexec.exe" -ArgumentList $args -Wait -NoNewWindow
            }
            else {
                $argList = if ($item.silentArgs) { $item.silentArgs } else { "/S" }
                Start-Process -FilePath $installerPath -ArgumentList $argList -Wait -NoNewWindow
            }
        }
    }

    $enabledWinget = @($config.wingetApps | Where-Object { [bool]$_.enabled })
    if ($enabledWinget.Count -gt 0) {
        $wingetCmd = Get-Command winget.exe -ErrorAction SilentlyContinue
        if (-not $wingetCmd) {
            $desktopAppInstaller = Get-ChildItem "C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($desktopAppInstaller) {
                $wingetCmd = $desktopAppInstaller.FullName
            }
        }

        if ($wingetCmd) {
            $exePath = if ($wingetCmd -is [System.Management.Automation.CommandInfo]) { $wingetCmd.Source } else { $wingetCmd }
            foreach ($app in $enabledWinget) {
                Write-Host "[Install-Apps] Installing via winget: $($app.name) [$($app.id)] ..." -ForegroundColor Cyan
                & $exePath install --id $app.id --exact --silent --accept-package-agreements --accept-source-agreements --scope machine
            }
        }
        else {
            Write-Warning "[Install-Apps] winget.exe not yet registered in SYSTEM context; skipping online winget packages."
        }
    }
}
finally {
    Stop-Transcript | Out-Null
}
