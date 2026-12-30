# uup-dump-dell-windows-iso

Automated GitHub Actions pipeline for building up-to-date retail **Windows 11 x64** ISOs via **UUP dump**, slipstreaming Dell enterprise/client drivers, applying model-specific hardware workarounds, provisioning offline packages/codecs/applications, and creating **100% native UEFI/GPT bootable USB drives** without third-party bootloaders.

---

## Repository Structure

```text
uup-dump-dell-windows-iso/
├── .github/
│   ├── copilot-instructions.md       # Workspace agent instructions
│   └── workflows/
│       ├── build-base-iso.yml        # Scheduled/manual UUP dump retail Windows 11 base ISO builder
│       └── build.yml                 # Main model-specific driver slipstream & ISO customization workflow
├── Models/                           # Hardware profile manifests & model-specific setup scripts
│   ├── generic-hardware/
│   ├── optiplex-790/
│   ├── precision-3620/
│   ├── precision-3630/
│   ├── xps-8900/
│   ├── xps-15-9575/
│   ├── latitude-e7440/
│   └── latitude-e6530/
├── Scripts/                          # Headless CI automation & Dell catalog/hardware helpers
│   ├── Sync-DellModelDrivers.ps1
│   ├── Register-CustomAddonDriver.ps1
│   ├── Inspect-DellSystemHardware.ps1
│   └── uup-dump-get-windows-iso.ps1
├── Tools/
│   └── New-NativeWindowsUsb/         # Standalone native UEFI/GPT bootable USB creator utility
│       ├── New-NativeWindowsUsb.cmd
│       └── New-NativeWindowsUsb.ps1
├── PROJECT_HANDOFF.md                # Full architecture, schema, and troubleshooting reference
└── README.md
```

---

## Supported Hardware Profiles (`Models/`)

| Profile | Dell System ID | Key Customizations |
| :--- | :--- | :--- |
| `generic-hardware` | — | Clean up-to-date Windows 11 base image without vendor-specific drivers |
| `optiplex-790` | `04AD` | Triple-boot `partition.cmd`, legacy Intel MEI/SOL (`heci.inf`) driver pinning & `DenyDeviceIDs` |
| `precision-3620` | `06C6` | Workstation chipset, storage, graphics, and management drivers |
| `precision-3630` | `0874` | Workstation chipset, storage, graphics, and management drivers |
| `xps-8900` | — | Desktop chipset, audio, networking, and GPU drivers |
| `xps-15-9575` | `081A` | 2-in-1 Kaby Lake-G chipset, Thunderbolt, audio, and touch/sensor drivers |
| `latitude-e7440` | `05BE` | Ultrabook chipset, Intel HD graphics, networking, and dock/power drivers |
| `latitude-e6530` | `0534` | Legacy Latitude chipset, storage, networking, and display drivers |

---

## Creating a Bootable UEFI USB Drive (`Tools\New-NativeWindowsUsb`)

Custom Windows 11 ISOs with injected drivers often have a `sources\install.wim` file larger than **4 GB**, which exceeds the maximum single-file limit of **FAT32**. Instead of relying on third-party tools that add secondary `UEFI:NTFS` bootloaders, this repository includes a self-contained utility under `Tools\New-NativeWindowsUsb\` (`v2026.12.29.6`) that builds a **100% native UEFI/GPT bootable USB drive** using built-in Windows tools (`DISM`, `Robocopy`, and PowerShell).

### Supported Partition Layouts

1. **`TwoPartition` (`Two-Partition FAT32/NTFS` — Default):**
   * Creates a **1024 MB FAT32** boot partition (`BOOT-UEFI`) holding `\efi`, `\boot`, `bootmgr*`, and `\sources\boot.wim`, followed by an **NTFS** data partition (`ESD-USB`) across the full remaining capacity holding the complete unsplit ISO contents (including >4 GB `install.wim` or `install.esd` files).
   * Uses 100% native Microsoft boot code—once `boot.wim` (Windows PE) loads into RAM from the FAT32 partition, Windows Setup natively reads the NTFS partition with no WIM splitting required and full USB capacity available.
2. **`SingleFat32` (`Single-Partition FAT32`):**
   * Formats the USB drive as GPT with a single FAT32 partition (automatically capped at 32 GB for drives larger than 32 GB).
   * Automatically splits `sources\install.wim` files ≥ 4 GB into **2048 MB** (2 GiB) `.swm` chunks (`install.swm`, `install2.swm`, etc.), which Windows Setup reads natively—ideal for older UEFI firmware implementations that prefer single-partition removable drives.

### Additional Features
* **Optional Post-Copy Staging:** Automatically copies an `autounattend.xml` file (to the USB root—or both partitions in `TwoPartition` mode) and/or a `$OEM$` folder (to `\sources\$OEM$`) if placed in the same directory as the script.
* **SHA-256 Verification & Safe Eject:** Flushes the volume write cache, verifies SHA-256 hashes of the boot, install, split `.swm`, and staged files directly against the USB media, and safely ejects the drive upon completion.

### Interactive Usage (Double-Click)
1. Ensure `New-NativeWindowsUsb.cmd` (`v2026.12.29.4`) and `New-NativeWindowsUsb.ps1` (`v2026.12.29.6`) remain in the same folder (`Tools\New-NativeWindowsUsb\`).
2. *(Optional)* Drop your `autounattend.xml` file and/or `$OEM$` folder into `Tools\New-NativeWindowsUsb\`.
3. Double-click **`New-NativeWindowsUsb.cmd`** and accept the Administrator (UAC) prompt.
4. Browse to your built `.iso` file in the File Explorer dialog.
5. Select the target USB drive number from the detected USB list and type **`YES`** to confirm wiping and formatting the drive.
6. Choose your preferred partition layout (**`[1]` Two-Partition FAT32/NTFS** default, or **`[2]` Single-Partition FAT32**).
7. Wait for the file copy (and optional `.swm` split) plus SHA-256 verification to complete, then press **Enter** at the safe-eject prompt.

### Command-Line Usage (Unattended / Scripted)
Run from an elevated PowerShell prompt for automated or scripted USB creation:

```powershell
.\Tools\New-NativeWindowsUsb\New-NativeWindowsUsb.ps1 `
    -IsoPath "D:\ISOs\Win11_Custom.iso" `
    -DiskNumber 2 `
    -Layout TwoPartition `
    -Force `
    -Eject
```

#### Available Parameters

| Parameter | Default | Description |
| :--- | :--- | :--- |
| `-IsoPath` | *(GUI Picker)* | Path to the Windows `.iso` image. Opens File Explorer if omitted. |
| `-DiskNumber` | *(Prompt)* | Target USB disk number from `Get-Disk`. Prompts interactively if omitted. |
| `-Layout` | *(Prompt / `TwoPartition`)* | Partition layout: `TwoPartition` (1 GB FAT32 Boot + Full NTFS Data) or `SingleFat32` (Single FAT32 + `.swm` split). |
| `-VolumeLabel` | `ESD-USB` | Primary data volume label (automatically truncated to 11 characters in `SingleFat32` mode). |
| `-SplitSizeMB` | `2048` | Chunk size in MB (`64`–`4090`) when splitting `install.wim` ≥ 4 GB in `SingleFat32` mode. |
| `-Force` | `$false` | Skips interactive confirmation prompts (defaults `-Layout` to `TwoPartition` if not specified). |
| `-Eject` | `$false` | Automatically ejects the USB drive upon completion without prompting. |
| `-SkipVerify` | `$false` | Skips the post-copy SHA-256 verification pass. |
