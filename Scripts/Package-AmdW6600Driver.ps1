[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$AmdDriversDir,

    [string]$OutputBase = "$PWD\DriverCache\Addon\AMD-Radeon-Pro-W6600-x64.7z",

    [string]$VolumeSize = "85m"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path $AmdDriversDir)) {
    throw "AmdDriversDir not found: $AmdDriversDir"
}

$7zCmd = Get-Command 7z.exe -ErrorAction SilentlyContinue
if (-not $7zCmd) {
    $fallback7z = "C:\Program Files\7-Zip\7z.exe"
    if (Test-Path $fallback7z) {
        $7zPath = $fallback7z
    } else {
        throw "7z.exe is required to create split <100MB 7z volumes."
    }
} else {
    $7zPath = $7zCmd.Source
}

$stagingRoot = Join-Path $env:TEMP ("AMD_W6600_Stage_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $stagingRoot -Force | Out-Null

try {
    $allInfs = Get-ChildItem -Path $AmdDriversDir -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue
    if (-not $allInfs) {
        throw "No .inf files found under $AmdDriversDir. Verify the path points to Packages\Drivers."
    }

    $matchedInfDirs = @{}
    foreach ($inf in $allInfs) {
        $content = Get-Content -Path $inf.FullName -Raw -ErrorAction SilentlyContinue
        if ($content -match 'DEV_73E3' -or $content -match 'DEV_AB28' -or $inf.Name -match '^AtihdWT6\.inf$') {
            $matchedInfDirs[$inf.Directory.FullName] = $inf.Name
        }
    }

    if ($matchedInfDirs.Count -eq 0) {
        throw "Could not find INF files matching DEV_73E3 (Radeon Pro W6600) or DEV_AB28 (AMD HDMI Audio) in $AmdDriversDir."
    }

    $topLevelDirs = @()
    foreach ($dir in ($matchedInfDirs.Keys | Sort-Object Length)) {
        $isChild = $false
        foreach ($parent in $topLevelDirs) {
            if ($dir.StartsWith($parent + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
                $isChild = $true
                break
            }
        }
        if (-not $isChild) {
            $topLevelDirs += $dir
        }
    }

    $index = 1
    foreach ($dirPath in $topLevelDirs) {
        $infName = $matchedInfDirs[$dirPath]
        $folderLeaf = Split-Path -Leaf $dirPath
        $destSubDir = Join-Path $stagingRoot ("{0:D2}_{1}" -f $index, $folderLeaf)
        Write-Host "[STAGE] Copying driver folder '$folderLeaf' ($infName)..."
        Copy-Item -Path $dirPath -Destination $destSubDir -Recurse -Force
        $index++
    }

    Get-ChildItem -Path $stagingRoot -Recurse -Include "*.pdb","*.msi","*.exe" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

    $outDir = Split-Path -Parent $OutputBase
    if (-not [string]::IsNullOrWhiteSpace($outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }

    $baseStem = [System.IO.Path]::GetFileNameWithoutExtension($OutputBase)
    Get-ChildItem -Path $outDir -Filter "$baseStem.*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

    Write-Host "[7Z-SPLIT] Compressing with LZMA2 (-mx=9) into $VolumeSize volumes at $OutputBase..."
    & $7zPath a -t7z -mx=9 -ms=on "-v$VolumeSize" "$OutputBase" "$stagingRoot\*" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "7z.exe failed with exit code $LASTEXITCODE"
    }

    $volumes = Get-ChildItem -Path $outDir -Filter "$([System.IO.Path]::GetFileName($OutputBase)).*" | Sort-Object Name
    if (-not $volumes) {
        throw "No output volumes created matching $OutputBase.*"
    }

    $totalMB = [math]::Round((($volumes | Measure-Object Length -Sum).Sum / 1MB), 2)
    Write-Host "`n[SUCCESS] Packaged AMD Radeon Pro W6600 drivers into $($volumes.Count) GitHub-safe volumes (Total: $totalMB MB):" -ForegroundColor Green
    foreach ($vol in $volumes) {
        $volMB = [math]::Round($vol.Length / 1MB, 2)
        $volHash = (Get-FileHash -Path $vol.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        Write-Host ("  {0,-38} {1,6:N2} MB  SHA256: {2}" -f $vol.Name, $volMB, $volHash)
    }
}
finally {
    if (Test-Path $stagingRoot) {
        Remove-Item -Path $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
