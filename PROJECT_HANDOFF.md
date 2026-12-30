# Project Handoff & Architecture Specification: `uup-dump-dell-windows-iso`

> **Document Version:** `2026.12.29.2`  
> **Repository State Captured:** All workflows, scripts, manifests, and utilities as of `2026-12-29`  
> **Purpose:** Authoritative technical reference for future AI agents (GitHub Copilot, VS Code Agent Mode, or external LLM assistants) and maintainers working on this repository.

---

## 1. Executive Summary & Core Goals

This repository automates building up-to-date, reproducible, retail **Windows 11 x64 ISOs** via **GitHub Actions** (`windows-latest`), tailored for a fleet of legacy and modern **Dell desktops, workstations, and laptops** as well as **hardware-agnostic (`generic-hardware`) systems**.

### Primary Objectives
1. **Automated Retail Windows 11 Base Media:** Query the UUP dump API for the newest retail Windows 11 x64 build, slipstream cumulative updates with `VirtualEditions=1` (producing `Home`, `Pro`, `Pro for Workstations`, `Education`, and `Enterprise` in one WIM), and cache the clean base ISO in GitHub Actions.
2. **Deterministic Dell Driver Slipstreaming:** Resolve, download, MD5-verify, extract, deduplicate, and inject x64 drivers from Dell's static XML catalogs (`CatalogPC.cab` and `DriverPackCatalog.cab`) without hitting Akamai-protected `dell.com` web support pages.
3. **Modular Add-On Hardware Framework:** Support fleet-wide (`DriverCache\_SharedAddons\`) and model-specific (`DriverCache\<model>\Addon\`) third-party PCIe/USB hardware drivers (dGPUs, Thunderbolt 3 AICs, 10GbE NICs, Broadcom/Apple Wi-Fi+BT cards) selectable at build time via `driver_scope`.
4. **Hardware-Agnostic Mode (`generic-hardware`):** Allow building clean, universal Windows 11 ISOs with all Dell driver injections, partitioning hooks, and driver locks stripped out while retaining software bundles, codecs, Office, `.NET 3.5`, and Windows 11 hardware/OOBE bypasses.
5. **Conditional Per-Model Partitioning & Legacy Driver Locking:** Support automatic WinPE GPT partitioning (`Models\<model>\partition.cmd`) only when Disk 0 is unpartitioned, and post-install driver pinning (`Models\<model>\SetupComplete.cmd` + `DenyDeviceIDs` policies) for legacy hardware like the Dell OptiPlex 790.
6. **100% Native UEFI/GPT Bootable USB Deployment (`Tools\New-NativeWindowsUsb`):** Provide a self-contained PowerShell + UAC `.cmd` utility that builds single-partition FAT32 UEFI/GPT USB drives from ISOs with >4 GB `install.wim` files by splitting `install.wim` into 2048 MB `.swm` chunks using native `DISM`—eliminating Rufus's secondary `UEFI:NTFS` partition.

---

## 2. Two-Workflow GitHub Actions Architecture

### Workflow 1: `.github/workflows/build-base-iso.yml` (`v2026.12.29.1`)
* **Trigger:** Scheduled weekly every Wednesday at `10:00 UTC` (`cron: '0 10 * * 3'`, morning after Patch Tuesday) + manual `workflow_dispatch` (`force_rebuild` boolean).
* **Function:**
  1. Queries `https://api.uupdump.net/listid.php?search=windows%2011%20amd64&sortByDate=1` (filtering out `Insider Preview|Dev Channel|Canary|Beta Channel|Server|ARM64|Next`).
  2. Checks `actions/cache@v5` using key `win11-base-multiedition-${{ env.WIN_RELEASE }}`.
  3. On cache miss (or `force_rebuild: true`), runs `Scripts\uup-dump-get-windows-iso.ps1` with `-Edition "multi-edition" -MultiEdition` (which requests `Core;Professional` and sets `VirtualEditions=1`, `AddUpdates=1`, `ResetBase=1` in `ConvertConfig.ini`).
  4. Saves the resulting base ISO to `BuildWork\ISO_Raw` cache and uploads artifact `Win11-Base-MultiEdition-${{ env.WIN_RELEASE }}` (7-day retention).

### Workflow 2: `.github/workflows/build.yml` (`v2026.12.29.3`)
* **Trigger:** Manual `workflow_dispatch` with 12 inputs:
  * `dell_model`: `generic-hardware`, `latitude-e6530`, `latitude-e7440`, `optiplex-790` *(default)*, `precision-3620`, `precision-3630`, `xps-15-9575`, `xps-8900`.
  * `driver_scope`: `base-and-addon` *(default)*, `base-only`, `addon-only`, `none`.
  * `windows_build`: `'latest'` *(default; resolves via UUP dump API with `'26H2'` fallback)* or explicit build/release string.
  * `windows_edition`: `Professional` *(default)*, `ProfessionalWorkstation`, `Home`, `Education`, `Enterprise`, `multi-edition`.
  * `install_apps` (`true`), `install_codecs` (`true`), `install_office` (`false`), `include_netfx3` (`true`), `bypass_win11_checks` (`true`), `bypass_oobe_local_account` (`true`), `inject_autounattend` (`true`), `force_refresh_drivers` (`false`).
* **Pipeline Stages & Outcomes:**
  1. **Edition & Prerequisite Mapping:** Maps `windows_edition` to WIM `ImageName` regex; if `dell_model == 'generic-hardware'`, forces `DRIVER_SCOPE=none`. Resolves `oscdimg.exe` from `Utils\oscdimg` or Windows ADK.
  2. **Pre-Flight Driver Manifest Validation:** Runs `Scripts\Sync-DellModelDrivers.ps1 -ValidateOnly` (HTTP HEAD verification of all resolved Dell CAB/DUP URLs) before downloading large files.
  3. **Driver Cache & Staging:** Restores `DriverCache\_Catalog`, `Downloads`, and `Extracted` via `actions/cache@v5`, runs `Sync-DellModelDrivers.ps1`, and copies matching folders from `DISM_Ready` into `BuildWork\StagedDrivers` according to `driver_scope` (`990_SharedAddons` and `999_ModelAddon` are treated as add-ons).
  4. **Base ISO Acquisition:** Restores `win11-base-multiedition-${{ env.WIN_RELEASE }}` via `actions/cache/restore@v5`, falling back to live UUP dump generation if uncached.
  5. **WIM Mount, Slipstream & Provisioning:**
     * Exports the requested single edition index from `install.wim` (or keeps all indexes if `multi-edition`).
     * Mounts target `install.wim` index(es) and runs single-pass `dism.exe /Add-Driver /Driver:"BuildWork\StagedDrivers" /Recurse /ForceUnsigned`.
     * Enables `NetFx3` offline from `sources\sxs` if `include_netfx3 == true`.
     * Provisions offline `.appx`/`.msix` bundles from `Codecs\` if `install_codecs == true`.
     * Builds `Windows\Setup\Scripts\SetupComplete.cmd` dynamically: stages `DellDrivers\`, executes `995_SetupCompleteInstallers\installers.json` DUPs, writes `DenyDeviceIDs` registry policies for any `pinHardwareIds`, hooks `Apps\Install-Apps.ps1`, `Codecs\Install-Codecs.ps1`, `Office\Install-Office.ps1` (or ODT `setup.exe /configure Configuration.xml`), and appends `Models\<model>\SetupComplete.cmd` as `ModelSetupComplete.cmd`.
     * Mounts `sources\boot.wim` (`Index 2`): injects staged drivers, injects `HKLM\SYSTEM\Setup\LabConfig` bypass keys (`BypassTPMCheck`, `BypassSecureBootCheck`, `BypassRAMCheck`, `BypassCPUCheck`, `BypassStorageCheck`) if `bypass_win11_checks == true`, and injects `Scripts\Invoke-ModelPartition.cmd` + `Models\<model>\partition.cmd` via `Windows\System32\winpeshl.ini` if the model defines `partition.cmd`.
     * Customizes and injects `autounattend.xml` into ISO root (stripping `LabConfig`, `BypassNRO`, or `DenyDeviceIDs` lines dynamically when their corresponding toggles are disabled or `generic-hardware` is selected).
  6. **Bootable ISO Creation & Artifacts:** Builds dual-boot (`etfsboot.com` + `efisys.bin`) UDF ISO with `oscdimg.exe -m -o -u2 -udfver102`, writes `.sha256` sidecar, uploads ISO + `.sha256` + `driver_inventory.csv`, uploads `New-NativeWindowsUsb-v2026.12.29.3` utility artifact, and publishes a step timing breakdown table to `$env:GITHUB_STEP_SUMMARY`.

---

## 3. Supported Hardware Profiles (`Models\`)

| Model Slug | Display Name | System ID | Dell Win11 Support | Driver Source Strategy | Special Hooks |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `generic-hardware` | Generic Hardware | N/A | N/A | None (`DRIVER_SCOPE=none`) | Strips all Dell drivers, partitioning hooks, and `DenyDeviceIDs` locks. |
| `optiplex-790` | Dell OptiPlex 790 (MT/DT/SFF/USFF) | `04AD` | `false` | Win7 A09 CAB (`GTMXV`) + Win8.1/Win7/Win10 DUPs (`MPGY4`, `T7WCW`, `NNGMH`, `W74GJ`, `X5K1K`, `3H23X`, `NGH46`) | `partition.cmd` (1024MB EFI, 16MB MSR, Windows, 1024MB Recovery, Linux, macOS exFAT); `SetupComplete.cmd` pins Intel MEI/SOL (`DEV_1C3A`/`DEV_1C3D`) & runs `3H23X`/`NGH46` DUPs. |
| `precision-3620` | Dell Precision Tower 3620 | `06B7` | `false` | Win10 Enterprise Driver Pack CAB (`7T7FD`, A12) | Add-on support for Thunderbolt 3 AIC, Dual 10GbE NIC. |
| `precision-3630` | Dell Precision 3630 Tower | `0874` | `true` | Native Win11 Driver Pack CAB (`T7F59`, A00) | Add-on support for Alpine Ridge TB3 AIC, Intel X540/X550 10GbE, RTX 3080 Ti / RTX 3060 / RX 6700 XT. |
| `xps-8900` | Dell XPS 8900 Desktop | `06B8` | `false` | Win10 x64 DUPs (`GJTX1`, `X37VM`, `02RN8`, `4FY5P`) — no enterprise CAB exists | Add-on support for RTX 4060, Intel X540-T2 10GbE. |
| `xps-15-9575` | Dell XPS 15 9575 2-in-1 | `081F` | `false` | Win10 Driver Pack CAB (`GJDT1`, A07 — Kaby Lake-G / Vega M GL) | Add-on support for Wacom Active Pen / Touch HID. |
| `latitude-e7440` | Dell Latitude E7440 | `05CA` | `false` | Win10 Driver Pack CAB (`J1YD9`, A04) | Standard base + shared add-ons. |
| `latitude-e6530` | Dell Latitude E6530 | `0534` | `false` | Win10 Driver Pack CAB (`PXT6R`, A01) | Standard base + shared add-ons. |

---

## 4. Script & Utility Inventory

* **`Scripts\Sync-DellModelDrivers.ps1` (`v2026.12.28.1`):** Downloads & caches `CatalogPC.cab` and `DriverPackCatalog.cab` from `downloads.dell.com`, resolves `dellDriverId`s (with `fallbackRelativePath` support), validates URLs via HTTP `HEAD`, verifies MD5 hashes, selectively extracts x64-only driver files using bundled `Utils\7z\windows-x64\7za.exe`, deduplicates INFs by `DriverVer`/`DriverDate` (honoring `pinHardwareIds` overrides), stages `990_SharedAddons`, `999_ModelAddon`, and `995_SetupCompleteInstallers`, writes `driver_inventory.csv` and `driver_hashes.json`, and purges transient `Downloads/` and `Extracted/` folders.
* **`Scripts\uup-dump-get-windows-iso.ps1` (`v2026.12.28.1`):** Queries UUP dump API (`api.uupdump.net`), downloads the converter package (`uupdump.net`), injects bundled `Utils\aria2\windows-x64\aria2c.exe` and `7za.exe`, patches `ConvertConfig.ini` (`AutoStart=1`, `AutoExit=1`, `AddUpdates=1`, `ResetBase=1`, `VirtualEditions=1`), strips interactive `pause` commands from `uup_download_windows.cmd`, builds the ISO, and preserves `oscdimg.exe` to `BuildWork\Tools\oscdimg.exe`.
* **`Scripts\Invoke-ModelPartition.cmd` (`v2026.12.28.1`):** WinPE `winpeshl.ini` entry point. Checks `Get-Partition -DiskNumber 0`; executes `%SystemRoot%\Setup\Scripts\partition.cmd` **only** when Disk 0 has zero partitions, then launches `X:\setup.exe`.
* **`Scripts\Inspect-DellSystemHardware.ps1`:** Two-mode (`-Mode Base` / `-Mode Addon`) hardware audit tool that generates Markdown + JSON PnP/SMBIOS snapshots, warns when a dGPU hides the Intel iGPU, and diffs `Addon` snapshots against `Base` snapshots to isolate newly installed cards.
* **`Scripts\Register-CustomAddonDriver.ps1`:** Packages extracted driver directories, `.zip`, `.cab`, or `.exe` files into `DriverCache\_SharedAddons\<AddonName>\` (`-SharedFleet`) or `DriverCache\<DellModel>\Addon\<AddonName>\`, strips 32-bit folders, parses INF `DriverVer` and Hardware IDs, and generates `addon.json`.
* **`Scripts\Package-AmdW6600Driver.ps1` & `Scripts\Package-BootCampWiFiBT.ps1`:** Specialized helper packagers for AMD Radeon Pro W6600 (`DEV_73E3` / `DEV_AB28`, split into `<100 MB` `.7z` volumes for GitHub file-size compliance) and Apple/Broadcom `BCM94360CD` Boot Camp Wi-Fi + Bluetooth drivers.
* **`Scripts\Get-AddonHardwareIds.ps1`:** Quick PnP enumeration script for PCIe and USB add-on devices.
* **`Apps\Install-Apps.ps1` & `Apps\apps.json` (`v2026.12.24.6`):** Installs enabled offline `.exe`/`.msi` installers from `Apps\OfflineInstallers\` and machine-scoped `winget` packages (`7-Zip`, `Notepad++`, `HWiNFO64`, `VLC` enabled by default).
* **`Codecs\Install-Codecs.ps1` & `Codecs\codecs.json` (`v2026.12.24.6`):** Provisions local `.appx`/`.msix` bundles from `Codecs\Packages\`, runs ordered OEM EXE installers (e.g., Dolby Atmos OEM Access Key), and supports optional `msstore` fallback.
* **`Office\Install-Office.ps1` & `Office\Configuration.xml` (`v2026.12.24.6`):** Silent 64-bit Office Deployment Tool (`setup.exe /configure Configuration.xml`) or `winget` (`Microsoft.Office`) installer.
* **`Tools\New-NativeWindowsUsb\New-NativeWindowsUsb.ps1` (`v2026.12.29.3`) & `New-NativeWindowsUsb.cmd` (`v2026.12.29.2`):** Interactive (File Explorer `OpenFileDialog` + numbered USB menu) and CLI-automatable (`-IsoPath`, `-DiskNumber`, `-VolumeLabel`, `-SplitSizeMB` default `2048`, `-Force`, `-Eject`, `-SkipVerify`) native GPT/FAT32 USB creator with `DISM /Split-Image`, `autounattend.xml` / `$OEM$` staging, write-cache flush, SHA-256 verification, and safe eject.

---

## 5. Non-Negotiable Technical Constraints & Conventions

Future agents **must** adhere to these project rules:
1. **Never Scrape `dell.com` Support Pages:** Dell's web support pages block automated requests via Akamai (`403 Forbidden`). Always resolve Dell packages through `CatalogPC.cab` / `DriverPackCatalog.cab` on `downloads.dell.com` or `fallbackRelativePath`.
2. **Construct URLs via Split Variables Inside Scripts:** In PowerShell scripts and workflow inline scripts, construct domain URLs from split arrays (e.g., `@("downloads", "dell", "com") -join "."` or `@("api", "uupdump", "net") -join "."`) to prevent URL truncation/mangling across tooling.
3. **StrictMode & Defensive Property Lookups:** All PowerShell scripts run under `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'` (or `'Continue'` in `SetupComplete` wrappers). Always check `$obj.PSObject.Properties["propName"]` before accessing optional JSON properties.
4. **No Outer Quotes Around `-bootdata` in `oscdimg.exe`:** Pass `-bootdata:2#p0,e,b$etfsBoot#pEF,e,b$efisysBoot` as an unquoted argument string; wrapping `-bootdata:...` in inner quotes causes `oscdimg.exe` error `123`.
5. **Preserve Interactive GUI & Standalone Design in `Tools\New-NativeWindowsUsb\`:** Do **not** refactor `New-NativeWindowsUsb.ps1` to remove `Write-Host`, `OpenFileDialog`, `Read-Host`, or `DISM /Split-Image` (`2048` MB default). Keep `.cmd` and `.ps1` together in `Tools\New-NativeWindowsUsb\`, and keep `Tools/New-NativeWindowsUsb/autounattend.xml` and `$OEM$/` gitignored.
6. **File Versioning & Commit Messages:** Increment version stamps (`vYYYY.MM.DD.N` or `YYYY.MM.DD.N`) in file headers whenever modifying scripts or workflows, and always provide a clear Git commit message alongside file updates.

---

## 6. Quick-Start Troubleshooting Checklist

Use this checklist to diagnose and resolve the most common issues across GitHub Actions builds, driver syncing, and USB deployment:

### A. GitHub Actions Workflow (`build.yml` / `build-base-iso.yml`)
* **UUP Dump API Lookup Fails or Returns Empty Build List:**
  * *Cause:* Temporary UUP dump rate-limiting or transient API downtime.
  * *Fix:* `build.yml` automatically falls back to `26H2`. Re-run the workflow after a few minutes or enter an explicit build number (e.g., `26200` or `26300`) in `windows_build`.
* **`oscdimg.exe` Not Found or Exits with Error `123`:**
  * *Cause:* `oscdimg.exe` is missing from `Utils\oscdimg\` and `BuildWork\Tools\`, or `-bootdata` contains inner quotes around `$etfsBoot` / `$efisysBoot`.
  * *Fix:* Verify `build.yml` falls back to `winget install --id Microsoft.WindowsADK` and keep `$bootDataArg = "-bootdata:2#p0,e,b$etfsBoot#pEF,e,b$efisysBoot"` free of inner quotes.
* **`actions/upload-artifact` Fails with Invalid Artifact Name:**
  * *Cause:* Colons (`:`), quotes, or unexpanded `${env:...}` syntax in the `name:` field.
  * *Fix:* Use `${{ env.VAR_NAME }}` GitHub Actions expression syntax and stick to alphanumeric characters, hyphens, underscores, and dots.

### B. Dell Driver Sync (`Sync-DellModelDrivers.ps1`)
* **HTTP `403 Forbidden` or `404 Not Found` on a Dell Package:**
  * *Cause:* Pointing at a `www.dell.com/support/...` webpage instead of `downloads.dell.com`, or an outdated `fallbackRelativePath` after Dell superseded a package.
  * *Fix:* Run `.\Scripts\Sync-DellModelDrivers.ps1 -DellModel <model> -ValidateOnly -ForceRefresh` to refresh `CatalogPC.cab` / `DriverPackCatalog.cab` and verify the resolved `downloads.dell.com` URL via HTTP `HEAD`.
* **Newer Generic Intel MEI Driver Overwrites Legacy Dell `heci.inf` on OptiPlex 790:**
  * *Cause:* `pinHardwareIds` missing from `Models\optiplex-790\drivers.json` (`MPGY4`) or `SetupComplete.cmd` failed to apply `DenyDeviceIDs` policies.
  * *Fix:* Check `%SystemRoot%\Temp\OptiPlex790_SetupComplete.log` on the target machine and verify `HKLM\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions\DenyDeviceIDs` lists `PCI\VEN_8086&DEV_1C3A` and `PCI\VEN_8086&DEV_1C3D`.
* **dGPU Hides Intel iGPU During `Inspect-DellSystemHardware.ps1 -Mode Base`:**
  * *Cause:* Dell BIOS automatically disables onboard Intel graphics when a PCIe discrete GPU is installed unless Multi-Display is enabled.
  * *Fix:* Remove the discrete GPU (or enable Intel Multi-Display in BIOS) before running `-Mode Base`, then reinstall the dGPU and run `-Mode Addon`.

### C. Native UEFI USB Creator (`Tools\New-NativeWindowsUsb\`)
* **File Explorer ISO Picker Dialog Does Not Appear or Hangs Behind Windows:**
  * *Cause:* Running `New-NativeWindowsUsb.ps1` from a PowerShell session started in MTA mode instead of STA mode.
  * *Fix:* Always launch via **`New-NativeWindowsUsb.cmd`** (which passes `-STA` and elevates via UAC) or pass `-IsoPath "C:\Path\To\File.iso"` on the command line.
* **`Format-Volume` Fails on 64 GB / 128 GB USB Flash Drives:**
  * *Cause:* Windows' native FAT32 formatter enforces a 32 GB maximum volume size.
  * *Fix:* `New-NativeWindowsUsb.ps1` automatically caps the FAT32 partition at `32GB` whenever `$targetDisk.Size -gt 32GB`. Do not remove that `32GB` cap.
* **Target PC Fails to Boot from the Created USB Stick:**
  * *Cause:* Target system BIOS is set to **Legacy / CSM** instead of **UEFI**, or Secure Boot is blocking an unsigned third-party driver/bootloader.
  * *Fix:* Enable **UEFI Boot** in the target PC's BIOS (`F2` / `F12` boot menu) and disable Legacy Option ROMs. Because `New-NativeWindowsUsb` uses a single native FAT32 partition and Microsoft's signed `/efi/boot/bootx64.efi`, it boots natively under UEFI without `UEFI:NTFS`.
