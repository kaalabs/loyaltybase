<p align="center">
  <img src="scripts/AppIcon.png" alt="LoyaltyBase App Icon" width="128" height="128">
</p>

<h1 align="center">LoyaltyBase</h1>

<p align="center">
  A native macOS loyalty card manager for scanning, designing, printing, and privately syncing barcode and QR code cards.
</p>

<p align="center">
  <a href="https://github.com/kaalabs/loyaltybase/releases/latest">
    <img src="https://img.shields.io/github/v/release/kaalabs/loyaltybase?sort=semver" alt="Latest Release">
  </a>
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B%20(Apple%20Silicon)-blue" alt="Platform: macOS 15+ Apple Silicon">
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

**LoyaltyBase** helps you digitize physical and digital loyalty cards on macOS, restore or generate crisp full-bleed card artwork, print accurately sized cards or nested A4 pocket booklets with scannable barcodes and QR codes, and optionally sync your card library privately to iOS over your own Tailscale tailnet — with no third-party cloud database.

The macOS app, core domain library, barcode/QR encoders, print imposition engine, SQLite store, and sync server are written in [Blood](https://github.com/anomalyco/blood) with thin native Objective-C/AppKit bridges for macOS Vision, ImageIO, CoreGraphics/CoreText, AVFoundation, and `NSPrintPanel`.

---

## Features

### Card Library & Native macOS UI
- **Dark, Light & System Appearance**: Automatically follows macOS system appearance in real time or lets you force Light or Dark mode across all windows.
- **Fast Organization**: Drag-and-drop card reordering (with native macOS reorder handles), multi-card selection (`⌘`-click, `⇧`-click, `⇧↑`/`⇧↓`), and full keyboard arrow navigation with automatic sidebar scrolling.
- **1D Barcode & QR Code Templates**: Pure-Blood **EAN-13**, **Code 128**, and **ISO 18004 QR Code** encoders with live print-accurate previews and barcode density warnings.

### Camera Scanning & Photo Import
- **Live Camera Card Scanner**: Uses AVFoundation and Apple Vision to detect card outlines, rectify perspective, and decode barcodes or QR codes directly from your Mac camera (including two-sided front-artwork + back-barcode capture).
- **Photo Rectification**: Import or paste a photo of a physical card to automatically rectify artwork and extract card numbers.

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
- **Nested A4 Booklet Imposition**: Prints multi-card pocket booklets with automatic page layout, crop marks, and native `NSPrintPanel` template/booklet accessory controls.
- **Print-Grade Rendering**: CoreGraphics/CoreText rendering with printer PPD awareness and barcode eligibility checks.

### Private Remote Access & iOS Companion Sync *(Optional)*
- **Embedded Tailscale Node**: Runs a private built-in Tailscale edge (`loyaltybase-tsnet-edge`) over HTTPS with WhoIs identity verification — no public ports required.
- **Single-Use QR Pairing**: Pair the companion iOS client (`Apps/LoyaltyBaseClient`) by scanning a 5-minute single-use QR code directly from macOS Settings.
- **Real-Time Sync & Device Management**: Revision-based HTTP/1.1 + SSE sync, per-device revocation, custom Headscale control URL support, and an optional macOS menu bar status item that keeps serving when the main window is closed.

### Data Safety
- **Local SQLite Store**: Backed by `bsqlite` with atomic writes and SHA-256 deduplicated card artwork.
- **Schema Downgrade Guard & Automatic Backups**: Stamps `PRAGMA user_version`, refuses to downgrade databases created by newer app versions, and automatically creates rolling backups (retaining the 5 most recent) before schema migrations.
- **Automatic Legacy Migration**: Performs a one-time migration from legacy SwiftData stores and `NSUserDefaults` preferences.

---

## Requirements

### Running LoyaltyBase
- **macOS 15.0 (Sequoia) or later** on **Apple Silicon (`arm64`)**
- *(Optional)* A **Google Gemini API key** for web artwork search, visual ranking, Artwork Studio, and AI field extraction
- *(Optional)* A **Tailscale** (or **Headscale**) account for syncing cards to iOS

### Building from Source
- **macOS 15+ (Apple Silicon)** with **Xcode Command Line Tools / Clang 16+**
- **[Blood](https://github.com/anomalyco/blood) toolchain** (`blood` CLI and `std-store`)
- *(Optional)* **Go 1.27+** if packaging with `--remote-access` (to build `Tools/tsnet-edge`)

---

## Installation

### Download Release (Recommended)

1. Download the latest `LoyaltyBase-<version>.dmg` from [GitHub Releases](https://github.com/kaalabs/loyaltybase/releases/latest).
2. Open the `.dmg` and drag **LoyaltyBase.app** into **Applications**.
3. Launch **LoyaltyBase** from Applications.

> **Note:** Release `.dmg` bundles never include a card database. On first launch, LoyaltyBase initializes an empty local store in `~/Library/Application Support/LoyaltyBase/`.

### Build & Package from Source

```bash
git clone git@github.com:kaalabs/loyaltybase.git
cd loyaltybase

# Run tests and type checks
blood check && blood test

# Build and package LoyaltyBase.app (standard build)
./scripts/package-app.sh --no-bump

# Or package with built-in Tailscale Remote Access and a compressed .dmg
./scripts/package-app.sh --no-bump --remote-access --dmg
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

---

## Configuration

### Appearance & Themes

Open **Settings** (gear icon in the top-right toolbar) → **General** → **Appearance** to choose between:

- **System** *(default)* — Follows your macOS Light/Dark appearance and updates live when macOS switches themes.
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

```text
~/Library/Application Support/LoyaltyBase/
├── store.sqlite          # Card metadata, sync revisions, tombstones, paired devices
├── preferences.json      # Theme mode, print template, camera, AI & remote access settings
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
    App["app (loyaltybase_app) — Multi-window Blood UI"]
    Core["core (loyaltybase_core) — Barcodes/QR, Print, Scan, AI, bsqlite Store"]
    Mac["platform-macos — AppKit, Vision, CoreGraphics, AVFoundation, PrintPanel"]
    Srv["server (loyaltybase_server) — HTTP/1.1 + SSE Sync, Pairing, EdgeSupervisor"]
    Edge["Tools/tsnet-edge (Go) — Embedded Tailscale TLS/WhoIs Proxy"]
    iOS["Apps/LoyaltyBaseClient — Offline-first SwiftUI iOS App"]

    App --> Core
    App --> Mac
    App --> Srv
    Mac --> Core
    Srv --> Core
    Srv <-->|AF_UNIX| Edge
    Edge <-->|Tailscale HTTPS + SSE| iOS
```

### Repository Layout

| Path | Description |
| :--- | :--- |
| [`workspace.blood`](workspace.blood) | Blood 4-package workspace manifest and capability grants |
| [`core/`](core/) | Pure-Blood domain types, EAN-13/Code 128/QR encoders, print templates & booklet layout, scan math, Gemini API codecs, and `bsqlite` card store |
| [`platform-macos/`](platform-macos/) | Thin Objective-C/C FFI bridge for Vision, ImageIO, CoreGraphics/CoreText card rendering, `NSPrintPanel`, AVFoundation camera, menu bar status item, and macOS system appearance observation |
| [`server/`](server/) | Structured-concurrency HTTP/1.1 + SSE sync server, single-use rate-limited pairing manager, and `EdgeSupervisor` |
| [`app/`](app/) | Native macOS Blood UI (Library, Card Editor, Camera Scanner, Settings, Pair iOS Device), Keychain adapter, preferences, and Gemini HTTP client |
| [`Tools/tsnet-edge/`](Tools/tsnet-edge/) | Go `tsnet` helper binary terminating Tailscale TLS and forwarding WhoIs identity over an `AF_UNIX` socket |
| [`Apps/LoyaltyBaseClient/`](Apps/LoyaltyBaseClient/) | Companion offline-first SwiftUI iOS client |
| [`scripts/`](scripts/) | App bundle & `.dmg` packaging ([`package-app.sh`](scripts/package-app.sh)), version management ([`bump-version.sh`](scripts/bump-version.sh)), icon, and `Info.plist` |

---

## Development & Testing

```bash
# Run all workspace tests (core, platform-macos, server, app)
blood test

# Run targeted test files during development
blood test app/src/app_tests.blood
blood test core/src/core_tests.blood
blood test platform-macos/src/platform_tests.blood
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
