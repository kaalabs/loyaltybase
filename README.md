<p align="center">
  <img src="scripts/AppIcon.png" alt="LoyaltyBase App Icon" width="128" height="128">
</p>

<h1 align="center">LoyaltyBase</h1>

<p align="center">
  A native macOS and Linux (Omarchy / Arch) loyalty card manager for scanning, designing, printing, and privately syncing barcode and QR code cards.
</p>

<p align="center">
  <a href="https://github.com/kaalabs/loyaltybase/releases/latest">
    <img src="https://img.shields.io/github/v/release/kaalabs/loyaltybase?sort=semver" alt="Latest Release">
  </a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20(Apple%20Silicon)-blue" alt="Platform: macOS 15+ Apple Silicon">
  <img src="https://img.shields.io/badge/Linux-Omarchy%20%2F%20Arch%20(x86__64)-1793d1" alt="Platform: Linux Omarchy / Arch x86_64">
  <img src="https://img.shields.io/badge/written%20in-Blood-crimson" alt="Written in Blood">
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-GPL--3.0-green" alt="License: GPL-3.0">
  </a>
</p>

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
  - [Download Release (Recommended)](#download-release-recommended)
  - [Build & Package from Source](#build--package-from-source)
- [Configuration](#configuration)
  - [Appearance & Themes](#appearance--themes)
  - [Google Gemini AI](#google-gemini-ai)
  - [Remote Access & iOS Sync](#remote-access--ios-sync)
  - [Local Data Storage](#local-data-storage)
- [Keyboard Navigation](#keyboard-navigation)
- [Architecture](#architecture)
- [Development & Testing](#development--testing)
- [License](#license)

---

## Overview

**LoyaltyBase** helps you digitize physical and digital loyalty cards on **macOS** and **Linux / Omarchy (Arch Linux + Hyprland/Wayland)**, restore or generate crisp full-bleed card artwork, print accurately sized cards or nested A4 pocket booklets with scannable barcodes and QR codes, and optionally sync your card library privately to iOS over your own Tailscale tailnet — with no third-party cloud database.

The desktop application, core domain library, barcode/QR encoders, print imposition engine, SQLite store, and sync server are written in [Blood](https://github.com/anomalyco/blood) with thin native platform bridges:
- **macOS:** Metal + AppKit (`pkg/ui`), Apple Vision, ImageIO, CoreGraphics/CoreText, AVFoundation, and `NSPrintPanel`.
- **Linux / Omarchy:** Native Wayland/X11 + Vulkan/wgpu (`pkg/ui`), HarfBuzz/FreeType/Fontconfig, Cairo/Pango vector card & PDF/CUPS printing, ZBar barcode/QR decoding, V4L2 camera capture, and live Omarchy theme tracking (`~/.config/omarchy/current/theme/`).

---

## Features

### Card Library & Native Desktop UI
- **Dark, Light & System Appearance**: Automatically follows macOS system appearance or your active **Omarchy** / Freedesktop desktop theme in real time, or lets you force Light or Dark mode across all windows.
- **Fast Organization**: Drag-and-drop card reordering (with native reorder handles), multi-card selection (`⌘`/`Ctrl`-click, `⇧`-click, `⇧↑`/`⇧↓`), and full keyboard arrow navigation with automatic sidebar scrolling.
- **1D Barcode & QR Code Templates**: Pure-Blood **EAN-13**, **Code 128**, and **ISO 18004 QR Code** encoders with live print-accurate previews and barcode density warnings.

### Camera Scanning & Photo Import
- **Live Camera Card Scanner**: Uses AVFoundation + Apple Vision on macOS and V4L2 + ZBar on Linux to capture cards and decode barcodes or QR codes directly from your camera (including two-sided front-artwork + back-barcode capture).
- **Photo Rectification**: Import or paste a photo of a physical card to extract artwork and card numbers.

### Google Gemini AI & Artwork Studio *(Optional)*
- **Google-Grounded Web Artwork Search**: Discovers official brand card graphics in a single Google Search-grounded Gemini pass (`gemini-4-hydrogen` default) with clickable grounding chips.
- **Calibrated Visual Ranking**: Ranks candidate artwork using `gemini-decision-2` (or your selected vision model) to automatically highlight the cleanest on-brand match.
- **Artwork Studio**: Generate full-bleed 3:2 (Barcode) or 1:1 (QR Code) print-ready card artwork or restore scanned photos using Nano Banana 3 (`gemini-nano-banana-3`), removing glare, scratches, old barcodes, and printed member details.
- **Automatic Field Extraction**: Extracts program name, member name, card number, and expiry date from scanned or imported cards.

### Print Templates & Booklet Imposition
- **Built-In Print Templates**:
  - **Full-Sheet Compact** — `75.0 × 47.3 mm` with crop marks
  - **Full-Sheet Standard (ID-1)** — `85.6 × 53.98 mm` (standard credit-card size) with crop marks
  - **Pocket Page** — `90.0 × 140.0 mm` (3 cards per page, `64.0 × 40.36 mm` each)
- **Nested A4 Booklet Imposition**: Prints multi-card pocket booklets with automatic page layout, crop marks, native `NSPrintPanel` template/booklet accessory controls on macOS, and a built-in Print & Vector PDF modal with CUPS printing on Linux.
- **Print-Grade Rendering**: CoreGraphics/CoreText (macOS) and Cairo/PangoCairo vector PDF (Linux) rendering with printer PPD awareness and barcode eligibility checks.

### Private Remote Access & iOS Companion Sync *(Optional)*
- **Embedded Tailscale Node**: Runs a private built-in Tailscale edge (`loyaltybase-tsnet-edge`) over HTTPS with WhoIs identity verification — no public ports required.
- **Single-Use QR Pairing**: Pair the companion iOS client (`Apps/LoyaltyBaseClient`) by scanning a 5-minute single-use QR code directly from macOS Settings.
- **Real-Time Sync & Device Management**: Revision-based HTTP/1.1 + SSE sync, per-device revocation, custom Headscale control URL support, and an optional macOS menu bar status item that keeps serving when the main window is closed.

### Data Safety
- **Local SQLite Store**: Backed by `bsqlite` with atomic writes and SHA-256 deduplicated card artwork.
- **Schema Downgrade Guard & Automatic Backups**: Stamps `PRAGMA user_version`, refuses to downgrade databases created by newer app versions, and automatically creates rolling backups (retaining the 5 most recent) before schema migrations.
- **Automatic Legacy Migration**: Performs a one-time migration from legacy SwiftData stores and `NSUserDefaults` preferences.

### Self-Updating (macOS & Linux / Omarchy)
- **GitHub Releases-Backed Updates**: Checks [GitHub Releases](https://github.com/kaalabs/loyaltybase/releases) for newer macOS (`LoyaltyBase-<version>.dmg`) and Arch Linux / Omarchy (`loyaltybase-<version>-<pkgrel>-x86_64.pkg.tar.zst`) artifacts and verifies every downloaded package against its SHA-256 digest before staging or installing.
- **Unobtrusive Titlebar Pill & Popover**: Hidden when up to date; appears in the top toolbar when an update is available, pre-downloading (with a circular progress ring), or ready to install. Clicking the pill opens an anchored popover with version/size/release date details, `Skip`, `Later`, `Install and Relaunch`, and a `View Release Notes` link. Supports `⇧⌘U` (macOS) / `Ctrl+Shift+U` (Linux) to install when an update is ready.
- **Settings → General → App Version**: Displays the installed version and build number, lets you check manually, choose update automation (`Off`, `Notify`, or `Download` to pre-fetch updates in the background), and switch between `Stable` and `Pre-release` channels.
- **Native Platform Installation**:
  - **macOS**: Silently mounts the verified `.dmg`, checks bundle ID, version, `codesign`, and team continuity, atomically swaps `LoyaltyBase.app`, and relaunches.
  - **Linux / Omarchy**: Validates `.PKGINFO` via `pacman -Qp`, runs `pkexec pacman -U --noconfirm` via Polkit (falling back automatically to an Omarchy terminal running `sudo pacman -U` if no Polkit agent is active), and cleanly relaunches `/usr/bin/loyaltybase`.

---

## Requirements

### Running LoyaltyBase
- **macOS:** macOS 15.0 (Sequoia) or later on Apple Silicon (`arm64`)
- **Linux / Omarchy:** Arch Linux / Omarchy (`x86_64`) on Wayland (Hyprland) or X11 with Vulkan (hardware driver or `vulkan-swrast`); `libwgpu_native.so` and `loyaltybase-tsnet-edge` are bundled directly in the `.pkg.tar.zst` package
- *(Optional)* A **Google Gemini API key** for web artwork search, visual ranking, Artwork Studio, and AI field extraction
- *(Optional)* A **Tailscale** (or **Headscale**) account for syncing cards to iOS

### Building from Source
- **macOS:** macOS 15+ (Apple Silicon) with Xcode Command Line Tools / Clang 16+ and the [Blood](https://github.com/anomalyco/blood) toolchain
- **Linux / Omarchy:** Arch Linux / Omarchy (`x86_64`) with Clang 19+, Blood toolchain (with `#6534` Linux `.blood.deplibs` support), `wgpu-native` v29, Wayland/Cairo/Pango/ZBar development headers, and `base-devel` (`makepkg`) — or Docker/Colima on macOS to build the Arch package cleanly via `scripts/package-linux.sh`
- *(Optional)* **Go 1.27+** if packaging with `--remote-access` (to build `Tools/tsnet-edge`)

---

## Installation

### Download Release (Recommended)

#### macOS (Apple Silicon)
1. Download `LoyaltyBase-<version>.dmg` from [GitHub Releases](https://github.com/kaalabs/loyaltybase/releases/latest).
2. Open the `.dmg` and drag **LoyaltyBase.app** into **Applications**.
3. Launch **LoyaltyBase** from Applications.

#### Linux / Omarchy (Arch Linux `x86_64`)
1. Download `loyaltybase-<version>-1-x86_64.pkg.tar.zst` from [GitHub Releases](https://github.com/kaalabs/loyaltybase/releases/latest).
2. Install natively with `pacman`:
   ```bash
   sudo pacman -U loyaltybase-<version>-1-x86_64.pkg.tar.zst
   ```
3. Launch **LoyaltyBase** from Walker / your Hyprland app launcher (`Super+Space`) or run `loyaltybase`.

> **Note:** Release packages never include a card database. On first launch, LoyaltyBase initializes an empty local store in `~/Library/Application Support/LoyaltyBase/` (macOS) or `~/.local/share/loyaltybase/` (Linux).

### Build & Package from Source

```bash
git clone git@github.com:kaalabs/loyaltybase.git
cd loyaltybase

# Run tests and type checks
blood check && blood test

# macOS: Build and package LoyaltyBase.app + .dmg
./scripts/package-app.sh --no-bump --remote-access --dmg

# Linux / Omarchy: Build native Arch .pkg.tar.zst (runs natively on Arch/Omarchy, or via Docker on macOS)
./scripts/package-linux.sh --remote-access
```

#### Packaging Script Options (`scripts/package-app.sh`)

| Flag | Description |
| :--- | :--- |
| `--bump <build\|patch\|minor\|major>` | Increment version in `scripts/Info.plist` before packaging (default: `build`) |
| `--version <X.Y[.Z]>` | Set an explicit marketing version and increment build number |
| `--no-bump` | Package without modifying `scripts/Info.plist` |
| `--remote-access` | Build and bundle `Contents/Helpers/loyaltybase-tsnet-edge` |
| `--no-remote-access` | Exclude the Tailscale helper (default) |
| `--dmg` | Also create a compressed `LoyaltyBase-<version>.dmg` with an `/Applications` symlink |

Set `CODESIGN_IDENTITY` (for example, `CODESIGN_IDENTITY="Apple Development: ..."`) when running `scripts/package-app.sh` to preserve a stable macOS Keychain ACL across rebuilds.

#### Packaging Script Options (`scripts/package-linux.sh`)

| Flag | Description |
| :--- | :--- |
| `--remote-access` | Build and bundle `/usr/lib/loyaltybase/loyaltybase-tsnet-edge` (default) |
| `--no-remote-access` | Exclude the Tailscale helper |
| `--skip-tests` | Skip `blood check && blood test` before building |
| `--native` | Build directly on the current Arch/Omarchy Linux host |
| `--docker` | Build inside Docker (auto-uses native `linux/arm64` cross-compilation against the Arch `x86_64` sysroot with persistent caches on Apple Silicon / ARM64 Docker hosts) |
| `--clean-cache` | Reset persistent Docker and local `.build/linux-x86_64` caches before building |
| `--emulate` | Force full `x86_64` QEMU container build on ARM64 Docker hosts |
| `--version <X.Y.Z>` | Override package version (default: from `scripts/Info.plist`) |
| `--pkgrel <N>` | Arch package release number (default: `1`) |

---

## Configuration

### Appearance & Themes

Open **Settings** (gear icon in the top-right toolbar) → **General** → **Appearance** to choose between:

- **System** *(default)* — Follows your macOS Light/Dark appearance or your active **Omarchy** (`~/.config/omarchy/current/theme/`) / Freedesktop desktop theme and updates live when you switch themes.
- **Light** — Always uses Light mode across all windows.
- **Dark** — Always uses Dark mode across all windows.

### Google Gemini AI

Configure your API key in **Settings → Google AI** (stored securely in macOS Keychain), or provide it via environment variable:

```bash
export GEMINI_AI_API_KEY="your-key"
# or
export GEMINI_API_KEY="your-key"
```

From **Settings → Google AI**, you can also choose your Vision & Search model (`Gemini 4 Hydrogen`, `Gemini 3.5 Flash-Lite`, `Gemini 4 Neon`, `Gemini 4 Carbon`), Artwork Studio model (`Nano Banana 3`, `Nano Banana 2.1`, `Nano Banana Pro`, `Nano Banana 2 Lite`), and toggle `Gemini Decision 2` calibrated visual ranking.

### Remote Access & iOS Sync

When packaged with `--remote-access` (or enabled via `--remote-access` / `LOYALTYBASE_REMOTE_ACCESS=1`):

1. Open **Settings → Remote Access** and enable **Serve cards over Tailscale**.
2. Complete Tailscale sign-in (and enable Tailscale HTTPS if prompted).
3. Click **Pair iOS Device…** and scan the QR code from the LoyaltyBase iOS app.
4. Expand **Advanced (Headscale & Auth Key)** to configure a custom Control URL or reusable Tailscale auth key.

### Local Data Storage

By default, LoyaltyBase stores all user data under:
- **macOS:** `~/Library/Application Support/LoyaltyBase/`
- **Linux / Omarchy:** `${XDG_DATA_HOME:-~/.local/share}/loyaltybase/`

```text
<data-dir>/
├── store.sqlite          # Card metadata, sync revisions, tombstones, paired devices
├── preferences.json      # Theme mode, print template, camera, AI & remote access settings
├── .secrets.json         # Mode-0600 API/auth secrets on Linux (macOS uses Keychain)
├── images/               # Card artwork files (PNG/JPEG)
├── backups/              # Rolling automatic pre-migration SQLite backups
└── tailscale-state/      # Embedded Tailscale node state (when Remote Access is enabled)
```

Override the storage location with `LOYALTYBASE_DATA_DIR=/path/to/dir`.

---

## Keyboard Navigation

In the main Library window:

| Shortcut | Action |
| :--- | :--- |
| `↑` / `↓` | Move selection to previous / next card (auto-scrolls sidebar) |
| `⇧↑` / `⇧↓` | Extend multi-card selection up / down |
| `Home` / `End` | Jump to first / last card in the library |
| `⌘` + Click | Toggle individual card selection for batch printing or deletion |
| `⇧` + Click | Select a contiguous range of cards |

---

## Architecture

```mermaid
flowchart LR
    App["app (loyaltybase_app) — Cross-platform Blood UI"]
    Core["core (loyaltybase_core) — Barcodes/QR, Print, Scan, AI, bsqlite Store"]
    Plat["platform (loyaltybase_platform) — macOS (AppKit/Vision/CG) & Linux (Cairo/Pango/ZBar/V4L2/Omarchy)"]
    Srv["server (loyaltybase_server) — HTTP/1.1 + SSE Sync, Pairing, EdgeSupervisor"]
    Edge["Tools/tsnet-edge (Go) — Embedded Tailscale TLS/WhoIs Proxy"]
    iOS["Apps/LoyaltyBaseClient — Offline-first SwiftUI iOS App"]

    App --> Core
    App --> Plat
    App --> Srv
    Plat --> Core
    Srv --> Core
    Srv <-->|AF_UNIX| Edge
    Edge <-->|Tailscale HTTPS + SSE| iOS
```

### Repository Layout

| Path | Description |
| :--- | :--- |
| [`workspace.blood`](workspace.blood) | Blood 4-package workspace manifest and capability grants |
| [`core/`](core/) | Pure-Blood domain types, EAN-13/Code 128/QR encoders, print templates & booklet layout, scan math, Gemini API codecs, and `bsqlite` card store |
| [`platform/`](platform/) | Cross-platform native FFI bridges: macOS Objective-C (`csrc/macos/` — Vision, ImageIO, CoreGraphics/CoreText, `NSPrintPanel`, AVFoundation, menu bar, appearance) and Linux C (`csrc/linux/` — Cairo/Pango card & vector PDF/CUPS printing, ZBar barcode/QR decoding, V4L2 camera, Omarchy/XDG live appearance watcher, Wayland/XDG desktop helpers) |
| [`server/`](server/) | Structured-concurrency HTTP/1.1 + SSE sync server, single-use rate-limited pairing manager, and `EdgeSupervisor` |
| [`app/`](app/) | Native macOS & Linux/Omarchy Blood UI (Library, Card Editor, Camera Scanner, Settings, Pair iOS Device, Linux Print Dialog), credential adapter, preferences, and Gemini HTTP client |
| [`Tools/tsnet-edge/`](Tools/tsnet-edge/) | Go `tsnet` helper binary terminating Tailscale TLS and forwarding WhoIs identity over an `AF_UNIX` socket |
| [`Apps/LoyaltyBaseClient/`](Apps/LoyaltyBaseClient/) | Companion offline-first SwiftUI iOS client |
| [`packaging/`](packaging/) | Arch Linux / Omarchy `PKGBUILD`, `.desktop` entry (`StartupWMClass=loyaltybase`), and reproducible Arch Docker builder |
| [`scripts/`](scripts/) | macOS `.app`/`.dmg` packaging ([`package-app.sh`](scripts/package-app.sh)), Linux/Omarchy `.pkg.tar.zst` packaging ([`package-linux.sh`](scripts/package-linux.sh)), version management ([`bump-version.sh`](scripts/bump-version.sh)), icon, and `Info.plist` |

---

## Development & Testing

```bash
# Run all workspace tests (core, platform-macos, server, app)
blood test

# Run targeted test files during development
blood test app/src/app_tests.blood
blood test core/src/core_tests.blood
blood test platform/src/platform_tests.blood
blood test server/src/server_tests.blood

# Full static verification
blood check
blood lint

# Run the macOS app directly from source
blood run loyaltybase_app.main

# Bump version without packaging
./scripts/bump-version.sh show
./scripts/bump-version.sh patch
```

To test the Go Tailscale edge helper:

```bash
cd Tools/tsnet-edge && go test ./...
```

---

## License

LoyaltyBase is licensed under the **GNU General Public License v3.0**. See [`LICENSE`](LICENSE) for the full text.
