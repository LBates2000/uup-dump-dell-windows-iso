# Custom Windows 11 ISO Builder

Automates building up-to-date Windows 11 ISOs on GitHub Actions with optional Dell driver slipstreaming, add-on hardware packages, conditional per-model disk partitioning, apps, codecs, Office, and hardware/OOBE toggles.

## Two-Workflow Architecture

1. **`.github/workflows/build-base-iso.yml` (Scheduled Weekly / Post-Patch Tuesday):** Queries UUP dump for the newest retail Windows 11 x64 build, slipstreams cumulative updates with `VirtualEditions=1` (Home, Pro, Pro for Workstations, Education, Enterprise), and caches the clean base ISO.
2. **`.github/workflows/build.yml` (Per-Model or Generic ISO Builder):** Restores the cached base ISO, exports either the single requested edition or all editions (`multi-edition`), and applies model drivers, conditional WinPE partitioning, software payloads, and `autounattend.xml` settings.

## Key Workflow Options (`build.yml`)

- **`dell_model`**: Pick a supported Dell profile (`optiplex-790`, `precision-3620`, `precision-3630`, `xps-8900`, `xps-15-9575`, `latitude-e7440`, `latitude-e6530`) or **`generic-hardware`** for a hardware-agnostic ISO with no Dell drivers, partitioning hooks, or driver locks.
- **`driver_scope`**: `base-and-addon`, `base-only`, `addon-only`, or `none`.
- **`windows_build`**: `"latest"` (auto-resolves newest retail build) or a specific release/build (e.g., `26H2` or `26300`).
- **`windows_edition`**: `Professional` (default), `Home`, `ProfessionalWorkstation`, `Education`, `Enterprise`, or `multi-edition`.
- **`install_apps`, `install_codecs`, `install_office`, `include_netfx3`**: Toggle optional software bundles (`Apps\`, `Codecs\`, `Office\`) and offline .NET Framework 3.5.
- **`bypass_win11_checks` & `bypass_oobe_local_account`**: Toggle TPM/CPU/RAM/SecureBoot bypasses and `BypassNRO` local-account OOBE independently.
- **`inject_autounattend`**: Injects root `autounattend.xml` (or `Models\<dell_model>\autounattend.xml` if present) for interactive partition selection and OOBE automation.

## Conditional Per-Model Partitioning & Provisioning

- **Optional `Models\<dell_model>\partition.cmd`**: If a model directory contains `partition.cmd`, `build.yml` injects it alongside `Scripts\Invoke-ModelPartition.cmd` into `boot.wim` (`Index 2`) via `winpeshl.ini`.
  - When **Disk 0 has no partitions**, `Invoke-ModelPartition.cmd` automatically runs `partition.cmd` before launching Windows Setup.
  - When **Disk 0 already has partitions** (or when a model has no `partition.cmd`), auto-partitioning is skipped and Windows Setup opens its standard partition wizard.
  - **`optiplex-790` Layout (`Models\optiplex-790\partition.cmd`)**: Creates a 1024 MB `EFI` partition, 16 MB `MSR`, `"Windows"` NTFS partition immediately after MSR, 1024 MB `Recovery` partition, and two equal-sized partitions for Linux and macOS (triple-boot layout).
- **Optional `Models\<dell_model>\SetupComplete.cmd`**: Runs post-install tasks on first boot (e.g., `optiplex-790` pins legacy Intel MEI/SOL drivers via `pnputil` and `DenyDeviceIDs` policies and runs staged `setupComplete` DUP installers).

## Repository Layout

```text
├── .github/workflows/
│   ├── build-base-iso.yml          # Scheduled/manual multi-edition base ISO builder
│   └── build.yml                   # Per-model or generic-hardware custom ISO builder
├── Apps/                           # Optional offline installers & winget manifest
├── Codecs/                         # Optional offline Appx/MSIX & OEM media codecs
├── DriverCache/                    # Local driver cache (build outputs gitignored; Addon/ tracked)
├── Models/                         # Per-model drivers.json and optional partition.cmd / SetupComplete.cmd
├── Office/                         # Optional Office Deployment Tool (ODT) configuration
├── Scripts/
│   ├── Invoke-ModelPartition.cmd   # WinPE conditional partition launcher
│   ├── Sync-DellModelDrivers.ps1   # Dell CatalogPC/DriverPack sync, verify, extract & dedupe
│   └── uup-dump-get-windows-iso.ps1# UUP dump API query & ISO conversion wrapper
├── Utils/                          # Bundled Windows x64 7za.exe and aria2c.exe
└── autounattend.xml                # Root answer file (interactive partitioning + bypasses)
```

## Local Driver Sync (`Scripts\Sync-DellModelDrivers.ps1`)

- Supports `-DriverScope` (`base-and-addon`, `base-only`, `addon-only`, `none`), `-ValidateOnly`, `-WhatIf`, `-DownloadOnly`, and `-ForceRefresh`.
- Verifies URLs against `CatalogPC.cab` and `DriverPackCatalog.cab`, tracks remote fingerprints in `driver_hashes.json` to skip unchanged downloads/extractions, stages `SetupComplete` installers, and prints phase timers.
