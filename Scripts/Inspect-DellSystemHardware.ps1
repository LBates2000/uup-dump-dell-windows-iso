<#
.SYNOPSIS
    Comprehensive, human-readable + machine-ready hardware detection script for Dell Base
    configurations and Add-On hardware configurations.

.DESCRIPTION
    Solves the Windows dGPU-hides-iGPU limitation by supporting two explicit operating modes:
      -Mode Base   : Run on the bare system (with dGPU removed or iGPU enabled in BIOS) to capture
                     exact motherboard SMBIOS System ID, BIOS version, CPU, Chipset, Intel MEI/HECI,
                     onboard iGPU, onboard Audio, onboard NIC, and SATA/NVMe controllers.
      -Mode Addon  : Run after installing add-on PCIe/USB cards (dGPU, Thunderbolt AIC, 10GbE NIC,
                     Wi-Fi/BT card, SATA HBA). Automatically diffs against a saved Base snapshot
                     (if present) so ONLY newly added PCIe/USB hardware is isolated for
                     Register-CustomAddonDriver.ps1 and addon.json!

    Produces:
      1. Clean, human-readable console output + Markdown report (*.md)
      2. Structured JSON snapshot (*.json) for automated diffing and repo wiring

.PARAMETER Mode
    'Base'  = Capture baseline motherboard/onboard hardware (run with dGPU removed or iGPU active).
    'Addon' = Capture full system + isolate add-on hardware by diffing against the Base snapshot.

.PARAMETER DellModel
    Optional model slug (e.g., 'optiplex-790'). If omitted, auto-detects from Win32_ComputerSystem.

.PARAMETER OutputDir
    Directory where reports and snapshots are saved. Defaults to '.\HardwareAudit\<DellModel>\'.

.PARAMETER BaseSnapshotPath
    Optional path to a previous *-base.json snapshot when running -Mode Addon.
    Auto-discovers the latest Base snapshot in OutputDir if omitted.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Base", "Addon")]
    [string]$Mode,

    [Parameter(Mandatory = $false)]
    [string]$DellModel,

    [Parameter(Mandatory = $false)]
    [string]$OutputDir,

    [Parameter(Mandatory = $false)]
    [string]$BaseSnapshotPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# 1. Gather SMBIOS / System Identity
$cs   = Get-CimInstance -ClassName Win32_ComputerSystem
$csp  = Get-CimInstance -ClassName Win32_ComputerSystemProduct
$bios = Get-CimInstance -ClassName Win32_BIOS
$bb   = Get-CimInstance -ClassName Win32_BaseBoard
$cpu  = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
$os   = Get-CimInstance -ClassName Win32_OperatingSystem

$rawModelName = ($cs.Model).Trim()
if ([string]::IsNullOrWhiteSpace($DellModel)) {
    $DellModel = ($rawModelName -replace '^Dell\s+Inc\.?\s*', '' -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant()
}

if (-not $OutputDir) {
    $OutputDir = Join-Path (Join-Path (Get-Location).Path "HardwareAudit") $DellModel
}
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

# Attempt to extract Dell 4-char System ID from SMBIOS SystemSKU or BIOS strings
$systemSku = if ($cs.PSObject.Properties["SystemSKUNumber"] -and $cs.SystemSKUNumber) { $cs.SystemSKUNumber.Trim() } else { "" }

# 2. Enumerate All PnP Devices with Driver & Hardware ID Details
Write-Host "[Audit] Enumerating PnP devices, Hardware IDs, and active drivers..." -ForegroundColor Cyan

$pnpDevices = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue
$deviceRecords = foreach ($dev in $pnpDevices) {
    $instanceId = $dev.InstanceId
    # Filter to hardware buses relevant to driver slipstreaming
    if ($instanceId -notmatch '^(PCI|USB|HDAUDIO|ACPI|HID|BTHENUM|SCSI|NVME|IDE)\\') {
        continue
    }

    $hwIds = @()
    $compatIds = @()
    $driverInf = ""
    $driverVer = ""
    $driverDate = ""
    $driverProvider = ""
    $locationInfo = ""

    try {
        $props = Get-PnpDeviceProperty -InstanceId $instanceId -ErrorAction SilentlyContinue
        foreach ($p in $props) {
            switch ($p.KeyName) {
                "DEVPKEY_Device_HardwareIds"          { $hwIds = @($p.Data) }
                "DEVPKEY_Device_CompatibleIds"        { $compatIds = @($p.Data) }
                "DEVPKEY_Device_DriverInfPath"        { $driverInf = [string]$p.Data }
                "DEVPKEY_Device_DriverVersion"        { $driverVer = [string]$p.Data }
                "DEVPKEY_Device_DriverDate"           { if ($p.Data) { $driverDate = ([datetime]$p.Data).ToString("yyyy-MM-dd") } }
                "DEVPKEY_Device_DriverProvider"       { $driverProvider = [string]$p.Data }
                "DEVPKEY_Device_LocationInfo"         { $locationInfo = [string]$p.Data }
            }
        }
    }
    catch {
        # Fallback if property query fails on protected/virtual node
    }

    $primaryHwId = if ($hwIds.Count -gt 0) { $hwIds[0] } else { $instanceId }
    $shortVenDev = ""
    if ($primaryHwId -match '((?:PCI|USB|HDAUDIO)\\VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}|USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4})') {
        $shortVenDev = $Matches[1].ToUpperInvariant()
    }

    # Extract SUBSYS if present (critical for Dell OEM vs generic vendor detection)
    $subsys = ""
    if ($primaryHwId -match 'SUBSYS_([0-9A-F]{8})') {
        $subsys = $Matches[1].ToUpperInvariant()
    }

    # Classify device category for human readability
    $cls = if ($dev.Class) { $dev.Class } else { "Other" }
    $category = switch -Regex ($cls) {
        '^Display$'                  { "GPU / Display Adapter" }
        '^Net$'                      { "Network (Ethernet / Wi-Fi)" }
        '^MEDIA$|^AudioEndpoint$'    { "Audio Controller" }
        '^HDC$|^SCSIAdapter$|^DiskDrive$' { "Storage Controller / Drive" }
        '^USB$'                      { "USB / Thunderbolt Controller" }
        '^Bluetooth$'                { "Bluetooth Adapter" }
        '^System$'                   { "Chipset / MEI / System Bridge" }
        '^HIDClass$'                 { "HID / Touch / Stylus" }
        default                      { $cls }
    }

    # Skip generic Windows inbox volume/monitor/root-hub noise unless problem status
    if ($dev.Status -eq "OK" -and $dev.FriendlyName -match '^(Generic PnP Monitor|USB Root Hub|Generic USB Hub|Volume|Microsoft Basic)') {
        continue
    }

    [PSCustomObject]@{
        Category         = $category
        PnpClass         = $cls
        Status           = [string]$dev.Status
        ProblemCode      = [string]$dev.Problem
        FriendlyName     = [string]$dev.FriendlyName
        InstanceId       = $instanceId
        ShortVenDev      = $shortVenDev
        Subsys           = $subsys
        PrimaryHwId      = $primaryHwId
        AllHardwareIds   = $hwIds
        LocationInfo     = $locationInfo
        DriverInf        = $driverInf
        DriverVersion    = $driverVer
        DriverDate       = $driverDate
        DriverProvider   = $driverProvider
    }
}

# Sort cleanly by Category, then FriendlyName
$deviceRecords = @($deviceRecords | Sort-Object Category, FriendlyName, InstanceId)

# Flag specific hardware findings (iGPU visibility, MEI status, problem devices)
$gpus = @($deviceRecords | Where-Object { $_.PnpClass -eq "Display" })
$intelIgpuPresent = ($gpus | Where-Object { $_.PrimaryHwId -match 'VEN_8086' }).Count -gt 0
$discreteGpuPresent = ($gpus | Where-Object { $_.PrimaryHwId -match 'VEN_(10DE|1002)' }).Count -gt 0
$problemDevices = @($deviceRecords | Where-Object { $_.Status -ne "OK" })

# 3. If -Mode Addon, load Base snapshot and compute delta
$addonDeltaDevices = @()
$baseReferenceUsed = $null

if ($Mode -eq "Addon") {
    if (-not $BaseSnapshotPath) {
        $latestBase = Get-ChildItem -LiteralPath $OutputDir -Filter "*-base.json" -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($latestBase) {
            $BaseSnapshotPath = $latestBase.FullName
        }
    }

    if ($BaseSnapshotPath -and (Test-Path -LiteralPath $BaseSnapshotPath)) {
        $baseReferenceUsed = $BaseSnapshotPath
        $baseData = Get-Content -LiteralPath $BaseSnapshotPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $baseInstanceSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $baseVenDevSet   = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($bDev in $baseData.Devices) {
            if ($bDev.InstanceId)  { [void]$baseInstanceSet.Add($bDev.InstanceId) }
            if ($bDev.ShortVenDev) { [void]$baseVenDevSet.Add($bDev.ShortVenDev) }
        }

        $addonDeltaDevices = @(
            $deviceRecords | Where-Object {
                (-not $baseInstanceSet.Contains($_.InstanceId)) -and
                ([string]::IsNullOrWhiteSpace($_.ShortVenDev) -or (-not $baseVenDevSet.Contains($_.ShortVenDev)))
            }
        )
    }
    else {
        Write-Warning "No Base snapshot found in $OutputDir. Run with -Mode Base first (with dGPU removed/iGPU active) to enable automatic delta isolation."
    }
}

# 4. Build Snapshot Object & Write JSON + Human-Readable Markdown Report
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$modeLower = $Mode.ToLowerInvariant()
$jsonPath  = Join-Path $OutputDir "${DellModel}-${modeLower}.json"
$mdPath    = Join-Path $OutputDir "${DellModel}-${modeLower}-report.md"

$snapshot = [PSCustomObject]@{
    CapturedAtUtc       = (Get-Date).ToUniversalTime().ToString("o")
    AuditMode           = $Mode
    DellModelSlug       = $DellModel
    SystemManufacturer  = $cs.Manufacturer
    SystemModel         = $rawModelName
    SystemSKU           = $systemSku
    BaseBoardProduct    = $bb.Product
    BIOSVersion         = $bios.SMBIOSBIOSVersion
    BIOSReleaseDate     = if ($bios.ReleaseDate) { ([datetime]$bios.ReleaseDate).ToString("yyyy-MM-dd") } else { "" }
    Processor           = $cpu.Name.Trim()
    OSCaption           = $os.Caption.Trim()
    OSBuild             = $os.BuildNumber
    IntelIgpuVisible    = $intelIgpuPresent
    DiscreteGpuVisible  = $discreteGpuPresent
    BaseReferenceFile   = $baseReferenceUsed
    ProblemDeviceCount  = $problemDevices.Count
    AddonDeltaCount     = $addonDeltaDevices.Count
    Devices             = $deviceRecords
    AddonDeltaDevices   = $addonDeltaDevices
}

$snapshot | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding UTF8

# Generate Human-Readable Markdown Report
$md = New-Object System.Collections.Generic.List[string]
$md.Add("# Hardware Detection Report: $rawModelName (``$DellModel``)")
$md.Add("")
$md.Add("- **Audit Mode:** ``$Mode``")
$md.Add("- **Captured (UTC):** $($snapshot.CapturedAtUtc)")
$md.Add("- **System SKU / Board:** ``$systemSku`` / ``$($bb.Product)``")
$md.Add("- **BIOS Version:** ``$($bios.SMBIOSBIOSVersion)`` ($($snapshot.BIOSReleaseDate))")
$md.Add("- **CPU:** $($snapshot.Processor)")
$md.Add("- **Running OS:** $($snapshot.OSCaption) (Build $($snapshot.OSBuild))")
$md.Add("- **Intel iGPU Visible:** **$intelIgpuPresent** | **Discrete GPU Visible:** **$discreteGpuPresent**")
$md.Add("")

if ($Mode -eq "Base" -and $discreteGpuPresent -and (-not $intelIgpuPresent)) {
    $md.Add("> **WARNING (iGPU Hidden by dGPU):** A discrete GPU is currently active and the Intel iGPU is hidden by firmware. Remove the dGPU (or enable Multi-Display/iGPU in BIOS) and re-run ``-Mode Base`` so the onboard iGPU Hardware IDs are captured.")
    $md.Add("")
}

if ($problemDevices.Count -gt 0) {
    $md.Add("## Devices With Errors / Missing Drivers ($($problemDevices.Count))")
    $md.Add("")
    $md.Add("| Device Name | Status | Problem | Primary Hardware ID | Current INF |")
    $md.Add("|---|---|---|---|---|")
    foreach ($p in $problemDevices) {
        $md.Add("| $($p.FriendlyName) | $($p.Status) | $($p.ProblemCode) | ``$($p.PrimaryHwId)`` | ``$($p.DriverInf)`` |")
    }
    $md.Add("")
}

if ($Mode -eq "Addon") {
    $md.Add("## Isolated Add-On Hardware (Delta vs. Base Snapshot)")
    $md.Add("")
    if ($baseReferenceUsed) {
        $md.Add("Diffed against: ``$baseReferenceUsed``")
        $md.Add("")
        if ($addonDeltaDevices.Count -eq 0) {
            $md.Add("_No new PCIe/USB hardware detected beyond the Base snapshot._")
        }
        else {
            $md.Add("| Category | Device Name | Short VEN/DEV | Full Primary Hardware ID | Active INF & Version |")
            $md.Add("|---|---|---|---|---|")
            foreach ($a in $addonDeltaDevices) {
                $drvLabel = if ($a.DriverInf) { "``$($a.DriverInf)`` ($($a.DriverVersion))" } else { "_None_" }
                $md.Add("| $($a.Category) | $($a.FriendlyName) | ``$($a.ShortVenDev)`` | ``$($a.PrimaryHwId)`` | $drvLabel |")
            }
        }
    }
    else {
        $md.Add("_No Base snapshot found. Run ``-Mode Base`` first to isolate add-on cards automatically._")
    }
    $md.Add("")
}

$md.Add("## Complete Detected Hardware Inventory ($($deviceRecords.Count) Devices)")
$md.Add("")
$md.Add("| Category | Friendly Name | Status | Short VEN/DEV | Primary Hardware ID | INF | Driver Version & Date |")
$md.Add("|---|---|---|---|---|---|---|")
foreach ($d in $deviceRecords) {
    $infCol = if ($d.DriverInf) { "``$($d.DriverInf)``" } else { "-" }
    $verCol = if ($d.DriverVersion) { "$($d.DriverVersion) ($($d.DriverDate))" } else { "-" }
    $md.Add("| $($d.Category) | $($d.FriendlyName) | $($d.Status) | ``$($d.ShortVenDev)`` | ``$($d.PrimaryHwId)`` | $infCol | $verCol |")
}

$md -join "`r`n" | Set-Content -LiteralPath $mdPath -Encoding UTF8

# 5. Print Clean Console Summary
Write-Host ""
Write-Host "==================================================================" -ForegroundColor Green
Write-Host " Hardware Audit Complete [$Mode] -> $rawModelName ($DellModel)" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "  BIOS / Board   : $($bios.SMBIOSBIOSVersion) | $($bb.Product) (SKU: $systemSku)"
Write-Host "  CPU            : $($snapshot.Processor)"
Write-Host "  iGPU Visible   : $intelIgpuPresent   |   dGPU Visible : $discreteGpuPresent"
Write-Host "  Problem Nodes  : $($problemDevices.Count)"
if ($Mode -eq "Addon" -and $baseReferenceUsed) {
    Write-Host "  Add-On Delta   : $($addonDeltaDevices.Count) new device(s) isolated vs. Base" -ForegroundColor Cyan
}
Write-Host ""
Write-Host "  Markdown Report: $mdPath" -ForegroundColor Yellow
Write-Host "  JSON Snapshot  : $jsonPath" -ForegroundColor Yellow
Write-Host "==================================================================" -ForegroundColor Green

if ($Mode -eq "Base" -and $discreteGpuPresent -and (-not $intelIgpuPresent)) {
    Write-Warning "dGPU is hiding the Intel iGPU! Pull the dGPU (or enable iGPU in BIOS) and re-run -Mode Base to capture onboard graphics."
}

if ($Mode -eq "Addon" -and $addonDeltaDevices.Count -gt 0) {
    Write-Host "`nIsolated Add-On Hardware Summary:" -ForegroundColor Cyan
    $addonDeltaDevices | Format-Table Category, FriendlyName, ShortVenDev, DriverInf, DriverVersion -AutoSize
}
