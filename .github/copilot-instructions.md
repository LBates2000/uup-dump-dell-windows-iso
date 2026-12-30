# GitHub Copilot & VS Code Agent Instructions (`uup-dump-dell-windows-iso`)

Read `PROJECT_HANDOFF.md` in the repository root for the complete system architecture, model matrix, and script inventory before making changes.

## Core Rules for Agents Working in This Repository

1. **Respect Intentional Standalone Tools (`Tools/New-NativeWindowsUsb/`):**
   - `Tools/New-NativeWindowsUsb/New-NativeWindowsUsb.ps1` and `New-NativeWindowsUsb.cmd` are an end-user desktop utility, **not** a headless CI script.
   - Do **not** flag `Write-Host`, `System.Windows.Forms.OpenFileDialog`, `Read-Host`, or `-STA` as defects or replace them with CI logging helpers.
   - Keep `.swm` splitting on native `DISM /Split-Image` with a default of `2048` MB (`-SplitSizeMB`) so single-partition FAT32 UEFI USB drives never require `UEFI:NTFS` secondary partitions.
   - Keep `Tools/New-NativeWindowsUsb/autounattend.xml` and `Tools/New-NativeWindowsUsb/$OEM$/` in `.gitignore`.

2. **Dell Driver Downloads & Catalogs (`Scripts/Sync-DellModelDrivers.ps1`):**
   - Never query `www.dell.com/support/...` HTML/API endpoints (blocked by Akamai 403). Use `CatalogPC.cab` and `DriverPackCatalog.cab` on `downloads.dell.com`.
   - Always construct external hostnames via split variables (e.g., `$dlHost = @("downloads", "dell", "com") -join "."`).
   - Preserve `Set-StrictMode -Version Latest` compliance by checking `$obj.PSObject.Properties["..."]` before reading optional properties on `drivers.json` or `addon.json`.

3. **Workflow & ISO Build Conventions (`.github/workflows/build.yml` & `build-base-iso.yml`):**
   - Keep `generic-hardware` forced to `DRIVER_SCOPE=none` with Dell driver locks (`DenyDeviceIDs`) and `partition.cmd` stripped.
   - Keep `oscdimg.exe` `-bootdata:2#p0,e,b$etfsBoot#pEF,e,b$efisysBoot` free of inner quotes (prevents exit code `123`).
   - Keep `actions/upload-artifact` artifact names free of colons (`:`) and `${env:...}` interpolation.

4. **Versioning & Git Hygiene:**
   - Bump the `Version:` header (`YYYY.MM.DD.N` / `vYYYY.MM.DD.N`) whenever updating any `.yml`, `.ps1`, `.cmd`, or `.xml` file.
   - Never commit `repo-snapshot.txt`, `BuildWork/`, `DriverCache/*/Downloads/`, `DriverCache/*/Extracted/`, `DriverCache/*/DISM_Ready/`, or `*.iso` files.
