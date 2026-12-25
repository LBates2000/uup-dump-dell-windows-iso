<#
.SYNOPSIS
    Installs Microsoft Office silently during SetupComplete using either:
      1. Local Office Deployment Tool (Office\setup.exe + Office\Configuration.xml), or
      2. Winget fallback (Microsoft.Office) if setup.exe is not pre-staged.
.NOTES
    File: Office\Install-Office.ps1
    Version: 2026.12.24.6
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OfficeDir = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"
$ScriptVersion = "2026.12.24.6"

$LogFile = Join-Path $env:WINDIR "Temp\Install-Office.log"
Start-Transcript -Path $LogFile -Append | Out-Null

try {
    Write-Host "[Install-Office v$ScriptVersion] Starting..." -ForegroundColor Cyan
    $odtExe = Join-Path $OfficeDir "setup.exe"
    $cfgXml = Join-Path $OfficeDir "Configuration.xml"

    if ((Test-Path -LiteralPath $odtExe) -and (Test-Path -LiteralPath $cfgXml)) {
        Write-Host "[Install-Office] Running Office Deployment Tool ($odtExe /configure $cfgXml)..." -ForegroundColor Cyan
        $proc = Start-Process -FilePath $odtExe -ArgumentList @("/configure", "`"$cfgXml`"") -Wait -NoNewWindow -PassThru
        Write-Host "[Install-Office] ODT exited with code $($proc.ExitCode)."
    }
    else {
        Write-Warning "[Install-Office] Office\setup.exe not found in $OfficeDir. Attempting winget fallback (Microsoft.Office)..."
        $wingetCmd = Get-Command winget.exe -ErrorAction SilentlyContinue
        if ($wingetCmd) {
            & $wingetCmd.Source install --id Microsoft.Office --exact --silent --accept-package-agreements --accept-source-agreements
        }
        else {
            Write-Warning "[Install-Office] Neither Office\setup.exe nor winget.exe is available; skipping Office installation."
        }
    }
}
finally {
    Stop-Transcript | Out-Null
}
