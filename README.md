# Custom Windows 11 ISO Builder for Dell Systems

Automates building updated Windows 11 ISO images via GitHub Actions with slipstreamed patches, optional inbox apps and codecs, optional Office Click-to-Run staging, and hash-checked Dell model and add-on hardware drivers.

## Folder Structure

- `.github/workflows/build.yml` — Workflow definition for model, edition, app, and Office options.
- `DriverCache/` — Stores `driver_hashes.json`, per-model caches (`optiplex-790/`), and `Addon/` packages (`.zip`, `.cab`, or split `.7z.001+` archives).
- `Models/` — Contains per-model `drivers.json` manifests (`optiplex-790`, `latitude-e7440`, `precision-3620`, `precision-3630`, `xps-15-9575`) and optional model-specific `autounattend.xml` overrides.
- `Scripts/` — Holds `Sync-DellModelDrivers.ps1` alongside local helpers for enumerating hardware IDs and packaging AMD or Boot Camp drivers.
- `autounattend.xml` — Default answer file configuring a 1 GB EFI partition, three equal OS partitions, and legacy driver blocks.
- `uup-dump-get-windows-iso.ps1` — Queries UUP dump, configures conversion settings, and builds the final ISO.

## Workflow Inputs

Run **Build Custom Windows 11 ISO (Multi-Model Dell Skeleton)** from the **Actions** tab with these options:

- **Target Model (`dell_model`)**: Picks the hardware profile (`optiplex-790` by default, or other supported Dell profiles).
- **Edition (`windows_edition`)**: Chooses `Professional` (default), `ProfessionalWorkstation`, `Core`, or `Enterprise` with cumulative updates enabled.
- **Model Drivers (`include_model_drivers`)**: Slipstreams base drivers for the chosen model (enabled by default).
- **Add-on Drivers (`include_addon_hardware`)**: Injects all archives from `DriverCache/Addon/` into Windows `DriverStore` for offline detection (disabled by default).
- **Inbox Apps (`include_inbox_apps`)**: Controls UWP Store apps and media codecs (`apps=1` when enabled).
- **Office Staging (`install_office_c2r` & `office_channel_and_suite`)**: Stages the Office Deployment Tool and runs a silent install at first logon.
- **Cache Updates (`commit_updated_drivers`)**: Commits refreshed driver files and hashes back to the repository.

## Onboarding Another Dell Model

1. Create `Models/<model-id>/` matching the option name in `build.yml`.
2. Copy a template `drivers.json` into that folder and define each package using `DirectUrl`, `CatalogId`, or a pre-cached file under `DriverCache/<model-id>/`.
3. Optionally place a custom `autounattend.xml` in `Models/<model-id>/` to override the root disk layout or driver locks.

## Credits & Upstream Attribution

- **Direct Fork Source:** Forked and adapted from [marcinmajsc/uup-dump-build-and-get-windows-iso](https://github.com "GitHub - marcinmajsc/uup-dump-build-and-get-windows-iso") by [@marcinmajsc](https://github.com "GitHub - marcinmajsc").
- **Original Upstream Wrapper:** Based on [rgl/uup-dump-get-windows-iso](https://github.com "GitHub - rgl/uup-dump-get-windows-iso") by Rui Lopes ([@rgl](https://github.com "GitHub - rgl")).
- **Windows UUP Download & Conversion Pipeline:** Powered by [UUP dump](https://uupdump.net "UUP dump") and the UUP converter scripts.
