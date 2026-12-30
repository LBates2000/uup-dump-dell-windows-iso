# PROJECT_HANDOFF.md

**Document Version:** `v2026.12.29.3`  
**Repository:** `uup-dump-dell-windows-iso`  
**Primary Maintainer:** `lbates`

---

## 1. Project Goals & Architecture Overview

This repository automates building up-to-date retail **Windows 11 x64** installation ISOs via **UUP dump** (`uup-dump-get-windows-iso.ps1`) and customizing them for specific Dell desktop, workstation, and laptop models using GitHub Actions.

### Two-Workflow CI Design
1. **Base ISO Pipeline (`.github/workflows/build-base-iso.yml`):**
   * Periodically (or via manual dispatch) fetches the latest retail Windows 11 x64 UUP set, builds a clean uncustomized base ISO, and caches/publishes it so downstream model builds do not repeatedly hit UUP dump servers.
2. **Model Customization Pipeline (`.github/workflows/build.yml`):**
   * Consumes the cached/built base Windows 11 ISO, mounts `install.wim` and `boot.wim`, injects Dell drivers defined in `Models/<profile>/drivers.json` (plus any custom add-on drivers), stages model-specific `SetupComplete.cmd` / `partition.cmd` / `autounattend.xml` assets, provisions offline packages/codecs, rebuilds a bootable UEFI/BIOS ISO via `oscdimg.exe`, and uploads both the finished ISO and the `Tools/New-NativeWindowsUsb/` companion utility as workflow artifacts.

---

## 2. Target Hardware Profiles (`Models/`)

Each folder under `Models/` defines a target profile with its own `drivers.json` manifest and optional model-specific setup scripts:

* **`generic-hardware`:** Clean retail Windows 11 build with baseline offline customizations and no vendor-specific driver injection.
* **`optiplex-790` (Dell System ID `04AD`):**
  * Requires special handling for legacy Intel Management Engine Interface / Serial Over LAN (`heci.inf`) on Windows 11—explicitly pinned via `pnputil` and protected from Windows Update auto-replacement using `DenyDeviceIDs` registry policies in `ModelSetupComplete.cmd`.
  * Includes custom WinPE `partition.cmd` support for multi-boot / triple-boot disk layouts.
* **`precision-3620` (Dell System ID `06C6`):** Precision tower workstation driver set (chipset, Intel RST/storage, graphics, networking, management).
* **`precision-3630` (Dell System ID `0874`):** Precision tower workstation driver set.
* **`xps-8900`:** XPS desktop driver set (chipset, audio, networking, discrete/integrated graphics).
* **`xps-15-9575` (Dell System ID `081A`):** XPS 15 2-in-1 (Kaby Lake-G) driver set (chipset, Thunderbolt, dynamic tuning, audio, input/sensors).
* **`latitude-e7440` (Dell System ID `05BE`):** Latitude ultrabook driver set.
* **`latitude-e6530` (Dell System ID `0534`):** Legacy Latitude laptop driver set.

---

## 3. Script & Tooling Inventory

### CI & Driver Automation (`Scripts/`)
* **`Scripts/Sync-DellModelDrivers.ps1`:** Queries Dell's static XML/CAB enterprise catalogs (`CatalogPC.cab`, `DriverPackCatalog.cab`) hosted on `downloads.dell.com` to resolve Dell Update Packages (DUPs) and driver packs for a given System ID, verifying SHA-256 hashes and updating `Models/<profile>/drivers.json`.
* **`Scripts/Register-CustomAddonDriver.ps1`:** Helper to register third-party or manually extracted drivers (such as non-catalog GPU, Wi-Fi, or legacy controller packages) into a model's manifest.
* **`Scripts/Inspect-DellSystemHardware.ps1`:** Local hardware audit utility that enumerates PCI/USB PnP device IDs, installed INF versions, and System IDs on a target Dell machine to generate or validate `drivers.json` entries.
* **`Scripts/uup-dump-get-windows-iso.ps1`:** Automates UUP dump API queries and Aria2/DISM assembly of the retail Windows 11 x64 base ISO.

### End-User USB Creation Utility (`Tools/New-NativeWindowsUsb/`)
* **`Tools/New-NativeWindowsUsb/New-NativeWindowsUsb.cmd` (`v2026.12.29.4`):** Double-clickable UAC-elevated wrapper that launches PowerShell with `-NoProfile -ExecutionPolicy Bypass -STA` (required for `System.Windows.Forms.OpenFileDialog`) and conditionally forwards CLI arguments (`if "%~1"==""` guard prevents `Start-Process -ArgumentList ''` errors).
* **`Tools/New-NativeWindowsUsb/New-NativeWindowsUsb.ps1` (`v2026.12.29.6`):**
  * **Interactive & CLI Modes:** Supports File Explorer ISO selection + numbered USB disk prompt, or headless execution via `-IsoPath`, `-DiskNumber`, `-Layout`, `-VolumeLabel`, `-SplitSizeMB`, `-Force`, `-Eject`, and `-SkipVerify`.
  * **Dual Partition Layouts (`-Layout`):**
    * `TwoPartition` (**Default**, labeled `Two-Partition FAT32/NTFS`): Creates a `1024 MB` FAT32 boot partition (`BOOT-UEFI`) containing `\efi`, `\boot`, `bootmgr*`, and `\sources\boot.wim`, plus a full-capacity NTFS data partition (`ESD-USB`) containing all ISO files unsplit. Stages `autounattend.xml` to both partitions and `$OEM$` to `\sources\$OEM$`.
    * `SingleFat32` (`Single-Partition FAT32`): Formats a single GPT/FAT32 partition (capped at `32 GB` per Windows native FAT32 limits) and splits `install.wim` ≥ 4 GB into `2048 MB` (2 GiB) `.swm` chunks via `DISM /Split-Image`.
  * **Integrity & Safety:** Strictly filters target drives by `BusType -eq 'USB'`, handles already-initialized disks after `Clear-Disk` (`RAW` vs `MBR` vs `GPT`), flushes write caches (`Write-VolumeCache`), runs a post-copy SHA-256 verification pass on boot/install/split/staged files, and safely ejects via Windows Shell.

---

## 4. Non-Negotiable Technical Constraints & Conventions

Future AI agents (VS Code, Copilot, or CLI assistants) working on this repository **must** follow these rules:

1. **Never Scrape `www.dell.com` Support Pages Directly:** Dell's web frontend enforces aggressive Akamai WAF bot protection (`403 Forbidden`). All automated driver discovery must use the static CAB/XML catalogs on `downloads.dell.com`.
2. **Split URL Construction in Scripts:** Construct `https://` URLs via split string variables in PowerShell scripts to avoid automated link-truncation or scanner mangling.
3. **Strict Mode Compatibility (`Set-StrictMode -Version Latest`):** All PowerShell scripts run under `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`. Always wrap single-item pipeline outputs in `@(...)` before checking `.Count` and verify property existence safely.
4. **No Third-Party USB Bootloaders (`UEFI:NTFS`):** `Tools/New-NativeWindowsUsb/` intentionally avoids Rufus/Ventoy and third-party UEFI NTFS drivers in favor of 100% native Microsoft boot structures (`TwoPartition` FAT32+NTFS or `SingleFat32` + `.swm` split). Do not replace `DISM`/`Robocopy`/`New-Partition` logic with third-party binaries.
5. **Interactive GUI Elements in `Tools/` Are Intentional:** Do not flag `OpenFileDialog`, `Read-Host`, or `Write-Host` inside `Tools/New-NativeWindowsUsb/` as defects—it is an interactive desktop utility, unlike headless CI scripts under `Scripts/`.
6. **File Versioning & Commit Messages:** Increment script/workflow version headers (`vYYYY.MM.DD.N`) when modifying scripts or workflows, and include a concise Git commit message with every change.

---

## 5. Git Hygiene & CI Packaging

* **`.gitignore`:** Excludes temporary local test payloads staged inside `Tools/New-NativeWindowsUsb/autounattend.xml` and `Tools/New-NativeWindowsUsb/$OEM$/` so personal test files are never committed.
* **CI Companion Artifact:** `.github/workflows/build.yml` packages `Tools/New-NativeWindowsUsb/New-NativeWindowsUsb.cmd` and `Tools/New-NativeWindowsUsb/New-NativeWindowsUsb.ps1` into the `New-NativeWindowsUsb-v2026.12.29.6` workflow artifact alongside each built ISO.

---

## 6. Quick-Start Troubleshooting Checklist

### A. GitHub Actions (`build-base-iso.yml` & `build.yml`)
* **UUP dump download stalls or fails with HTTP 429/503:** Re-run the failed job; UUP dump mirrors occasionally throttle burst requests. Verify `aria2c` retry flags remain intact in `Scripts/uup-dump-get-windows-iso.ps1`.
* **DISM mount/unmount error (`0xc1420127` / image already mounted):** Ensure cleanup steps run with `if: always()` and execute `dism /Cleanup-Wim` before retrying on self-hosted runners.
* **`oscdimg.exe` fails to create bootable ISO:** Confirm the `-bootdata:2#p0,e,b...#pEF,e,b...` argument has no spaces around `#` or `,` and points to valid `etfsboot.com` and `efisys.bin` paths inside the mounted ISO.

### B. Dell Driver Syncing & Hardware Profiles (`Scripts/` & `Models/`)
* **`Sync-DellModelDrivers.ps1` returns HTTP 403:** Verify the script is querying `downloads.dell.com` CAB catalogs (`CatalogPC.cab` / `DriverPackCatalog.cab`) and not an HTML `dell.com/support` URL.
* **OptiPlex 790 (`04AD`) yellow bang or BSOD on Intel MEI after Windows Update:** Confirm `heci.inf` is present in `Models/optiplex-790/` and that `ModelSetupComplete.cmd` applies the `DenyDeviceIDs` policy for `PCI\VEN_8086&DEV_1C3A` so Windows Update cannot overwrite the pinned legacy driver.
* **Discrete GPU hides Intel iGPU during hardware audit (`Inspect-DellSystemHardware.ps1`):** Enable *Intel Multi-Display* in Dell BIOS before capturing hardware IDs if QuickSync/iGPU drivers are also needed alongside a discrete card.

### C. Native UEFI USB Creator (`Tools\New-NativeWindowsUsb\`)
* **File Explorer ISO dialog opens behind other windows or hangs:** Always launch via `New-NativeWindowsUsb.cmd` (which passes `-STA` to `powershell.exe`), not from a non-STA PowerShell session.
* **`Initialize-Disk` fails with `StorageWMI 41001` (`The disk has already been initialized`):** Fixed in `v2026.12.29.4+`—the script inspects `PartitionStyle` after `Clear-Disk` and uses `Set-Disk -PartitionStyle GPT` when the disk is already initialized as MBR.
* **Older Dell UEFI firmware does not list the USB drive in `TwoPartition` mode:** Re-run with `-Layout SingleFat32` (option `[2]` in the interactive prompt), which formats a single FAT32 partition and splits `install.wim` into 2048 MB `.swm` chunks.
* **SHA-256 verification fails at the end of USB creation:** Suspect a failing flash drive or unstable USB port/hub; test the stick with a different port or replace the flash drive.
