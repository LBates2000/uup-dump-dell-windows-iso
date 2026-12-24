[CmdletBinding()]
param(
    [string]$ReportPath = "$PWD\OptiPlex790-AddonHardware.json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Write-Host "=== Enumerating PCI, USB, Display, and Network Add-on Hardware ===" -ForegroundColor Cyan

# 1. PCI / PCIe Devices (GPU, PCIe Wi-Fi, PCIe USB-C Host Controllers)
$pciDevices = Get-PnpDevice | Where-Object {
    $_.InstanceId -like 'PCI\*' -and
    $_.Class -in @('Display', 'Net', 'USB', 'Bluetooth', 'System', 'Unknown')
} | ForEach-Object {
    $hwIds = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data
    $driverVer = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction SilentlyContinue).Data
    $driverInf = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction SilentlyContinue).Data
    [PSCustomObject]@{
        Bus           = 'PCIe'
        Class         = $_.Class
        Status        = $_.Status
        FriendlyName  = $_.FriendlyName
        InstanceId    = $_.InstanceId
        HardwareIds   = $hwIds
        DriverVersion = $driverVer
        DriverInf     = $driverInf
    }
}

# 2. USB Devices (Captures internal USB Bluetooth radio on PCIe Wi-Fi/BT combo cards)
$usbDevices = Get-PnpDevice | Where-Object {
    $_.InstanceId -like 'USB\*' -and
    $_.Class -in @('Bluetooth', 'Net', 'USBDevice', 'Unknown')
} | ForEach-Object {
    $hwIds = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction SilentlyContinue).Data
    $driverVer = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction SilentlyContinue).Data
    $driverInf = (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction SilentlyContinue).Data
    [PSCustomObject]@{
        Bus           = 'USB'
        Class         = $_.Class
        Status        = $_.Status
        FriendlyName  = $_.FriendlyName
        InstanceId    = $_.InstanceId
        HardwareIds   = $hwIds
        DriverVersion = $driverVer
        DriverInf     = $driverInf
    }
}

$allResults = @($pciDevices) + @($usbDevices)
$allResults | Format-Table Bus, Class, Status, FriendlyName, @{Label='PrimaryHardwareId';Expression={$_.HardwareIds | Select-Object -First 1}}, DriverVersion -AutoSize

$allResults | ConvertTo-Json -Depth 5 | Set-Content -Path $ReportPath -Encoding UTF8
Write-Host "`nSaved full hardware & PnP ID report to: $ReportPath" -ForegroundColor Green
