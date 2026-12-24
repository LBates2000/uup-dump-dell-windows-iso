# Custom Windows 11 ISO Builder (Multi-Model Dell & Offline Driver Cache)

An automated GitHub Actions pipeline built around **UUP dump** that creates up-to-date Windows 11 ISOs with slipstreamed Cumulative Updates, optional UWP apps/codecs, optional Office Click-to-Run staging, and hash-verified Dell model and add-on hardware drivers.

---

## Repository Directory Layout

```text
your-repo/
├── .github/
│   └── workflows/
│       └── build.yml                          # GitHub Actions workflow with model, edition, apps & Office controls
├── DriverCache/
│   ├── driver_hashes.json                     # Auto-generated SHA-256 manifest for cached online downloads
│   ├── optiplex-790/                          # Cached base model downloads (populated automatically on first run)
│   └── Addon/                                 # Repo-maintained add-on hardware driver archives (.zip, .cab, .7z.001+)
│       ├── AMD-Radeon-Pro-W6600-x64.7z.001    # Split <85 MB volumes for AMD Radeon Pro W6600
│       ├── AMD-Radeon-Pro-W6600-x64.7z.002
│       └── Apple_BCM94360CD_BootCamp_x64.zip  # Apple BCM94360CD Wi-Fi + Bluetooth Boot Camp drivers
├── Models/
│   ├── optiplex-790/
│   │   ├── drivers.json                       # Per-model online/cached driver manifest
│   │   └── autounattend.xml                   # (Optional) Model-specific answer file; overrides root autounattend.xml
│   ├── latitude-e7440/
│   │   └── drivers.json                       # Skeleton template ready to populate
│   ├── precision-3620/
│   │   └── drivers.json                       # Skeleton template ready to populate
│   ├── precision-3630/
│   │   └── drivers.json                       # Skeleton template ready to populate
│   └── xps-15-9575/
│       └── drivers.json                       # Skeleton template ready to populate
├── Scripts/
│   ├── Sync-DellModelDrivers.ps1              # Hash-verifies, caches, and extracts model + add-on drivers
│   ├── Get-AddonHardwareIds.ps1               # Local helper to enumerate PCIe/USB Hardware IDs on a test PC
│   ├── Package-AmdW6600Driver.ps1             # Trims and splits AMD Adrenalin drivers into <85 MB .7z volumes
│   └── Package-BootCampWiFiBT.ps1             # Extracts Broadcom Wi-Fi + Apple BT from Brigadier Boot Camp ESDs
├── autounattend.xml                           # Default unattended answer file (1GB EFI + 3 equal OS partitions + driver locks)
└── uup-dump-get-windows-iso.ps1               # UUP dump API wrapper, ConvertConfig.ini patcher & ISO rebuilder
```

---

## Directory Responsibilities

* **`DriverCache\<dell_model>\`** (e.g., `DriverCache\optiplex-790\`): Stores downloaded and hash-verified base model drivers defined in `Models\<dell_model>\drivers.json`.
* **`DriverCache\Addon\`**: Stores repo-maintained add-on hardware driver archives (`.zip`, `.cab`, `.exe`, or split `.7z.001+` volumes). When `include_addon_hardware` is checked, every archive in `DriverCache\Addon\` is automatically discovered, extracted, and slipstreamed into Windows `DriverStore`.
* **`Models\<dell_model>\drivers.json`**: Defines the driver downloads (`DirectUrl` or Microsoft Update `CatalogId`) for a specific Dell model.
* **`Models\<dell_model>\autounattend.xml` (Optional)**: Overrides the root `autounattend.xml` when present for a given model.

---

## GitHub Actions Workflow Options (`build.yml`)

Trigger the workflow under **Actions -> Build Custom Windows 11 ISO (Multi-Model Dell Skeleton) -> Run workflow**:

| Input | Default | Description |
| :--- | :--- | :--- |
| **`dell_model`** | `optiplex-790` | Selects the target Dell hardware profile (`optiplex-790`, `none-generic`, `latitude-e7440`, `precision-3620`, `precision-3630`, `xps-15-9575`). |
| **`windows_edition`** | `Professional` | Selects the Windows 11 edition (`Professional`, `ProfessionalWorkstation`, `Core`, `Enterprise`). Always pulls the latest public UUP build and integrates Cumulative Updates (`AddUpdates=1`). |
| **`include_model_drivers`** | `true` | Downloads/verifies and slipstreams base drivers for the selected `dell_model`. |
| **`include_addon_hardware`** | `false` | Slipstreams all archives in `DriverCache\Addon\` directly into Windows `DriverStore` so add-on cards work offline at install time or when plugged in later. |
| **`include_inbox_apps`** | `true` | Passes `apps=1` to UUP dump to include built-in UWP Store apps and media codecs (AV1, HEVC, VP9, WebP). Uncheck for a stripped-down core OS image. |
| **`install_office_c2r`** | `false` | Downloads Microsoft's Office Deployment Tool (ODT), generates `configuration.xml`, and configures `SetupComplete.cmd` to silently install Office on first boot. |
| **`office_channel_and_suite`** | `O365ProPlusRetail-Current` | Selects the Office product ID and update channel when `install_office_c2r` is checked. |
| **`commit_updated_drivers`** | `true` | Commits refreshed online driver archives and `DriverCache\driver_hashes.json` back to the repository. |
