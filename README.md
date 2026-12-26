# Custom Windows 11 ISO Builder

Automates building up-to-date Windows 11 ISOs on GitHub Actions with optional Dell driver slipstreaming, add-on hardware packages, apps, codecs, Office, and hardware/OOBE toggles.

## Two-Workflow Architecture

1. **`build-base-iso.yml` (Scheduled Weekly / Post-Patch Tuesday):** Queries UUP dump for the newest retail Windows 11 x64 build, slipstreams cumulative updates with `VirtualEditions=1` (Home, Pro, Pro for Workstations, Education, Enterprise), and caches the clean base ISO.
2. **`build.yml` (Per-Model or Vanilla ISO Builder):** Restores the cached base ISO, exports either the single requested edition or all editions (`multi-edition`), and applies model drivers, payloads, and `autounattend.xml` settings.

## Key Workflow Options (`build.yml`)

- **`dell_model`**: Pick a supported Dell profile (`optiplex-790`, `precision-3620`, `precision-3630`, `xps-8900`, `xps-15-9575`, `latitude-e7440`, `latitude-e6530`) or **`generic-hardware`** for a hardware-agnostic ISO with no Dell drivers or driver locks.
- **`windows_edition`**: `Professional` (default), `Home`, `ProfessionalWorkstation`, `Education`, `Enterprise`, or `multi-edition`.
- **`driver_scope`**: `base-and-addon`, `base-only`, `addon-only`, or `none`.
- **`bypass_win11_checks` & `bypass_oobe_local_account`**: Toggle TPM/CPU/RAM/SecureBoot bypasses and `BypassNRO` local-account OOBE independently (set both `false` with `generic-hardware` for a vanilla updated ISO).
- **`install_apps`, `install_codecs`, `install_office`, `include_netfx3`**: Toggle optional software bundles and offline .NET 3.5.

## Local Driver Sync (`Scripts\Sync-DellModelDrivers.ps1`)

- Supports `-ValidateOnly`, `-WhatIf`, `-DownloadOnly`, and `-ForceRefresh`.
- Verifies URLs against `CatalogPC.cab` and `DriverPackCatalog.cab`, tracks remote fingerprints in `driver_hashes.json` to skip unchanged downloads/extractions, stages `SetupComplete.cmd` installers, and prints phase timers.
