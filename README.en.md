# Ticker

[中文](README.md) | English

A lightweight system monitor that lives in your macOS menu bar.

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20%7C%20Apple%20Silicon-black?logo=apple)](https://www.apple.com/macos/)
[![License](https://img.shields.io/badge/license-AGPL--3.0-blue.svg)](LICENSE)
[![Dependencies](https://img.shields.io/badge/runtime%20deps-0-brightgreen)](docs/en/development.md#design-principles--performance)

A clean, lightweight status bar companion for glancing at CPU, memory, temperatures, and power draw, checking open ports or history curves while coding, pulling out a standalone monitor window whenever you want more room, and keeping a little animated pet running along your menu bar at the pace of your system load. No background daemon, no root privileges, completely self-contained—it doesn't even have an app icon yet!

Built-in interface languages: **Simplified Chinese**, **Traditional Chinese**, and **English**.

---

## Preview

### Standalone Window

| Live Overview | Processes |
| :---: | :---: |
| ![Standalone Window Overview](docs/screenshots/dashboard-overview.png) | ![Standalone Window Processes](docs/screenshots/dashboard-processes.png) |

| History Charts | Menu Bar Settings |
| :---: | :---: |
| ![Standalone Window History](docs/screenshots/dashboard-history.png) | ![Standalone Window Settings](docs/screenshots/dashboard-settings.png) |

### Menu Bar Popover

| Live Overview | History Charts |
| :---: | :---: |
| ![Live Overview](docs/screenshots/overview.png) | ![History Charts](docs/screenshots/history.png) |

| Menu Bar Presets & Animated Runner | Library & Pet Pack Import |
| :---: | :---: |
| ![Menu Bar Presets & Animated Runner](docs/screenshots/menubar-settings.png) | ![Library & Pet Pack Import](docs/screenshots/runner-library.png) |

> Note: "Whale Girl" and "Calico" shown in the screenshots are external pet packs manually imported into the Library—**they are not bundled with Ticker**. See [Pet Pack Formats & Attribution](#pet-pack-formats--attribution) below.

---

## Key Features

- **Flexible Menu Bar Layout**: Single-line or stacked two-line layout, custom templates, live micro-charts, and separate P-core and E-core readings. Threshold colors support custom stops with live band previews, and upload/download speeds stack compactly by default or split with one click. Save multiple setups as presets and switch anytime from the menu bar right-click menu.
- **Animated Menu Bar Pets**: Ships with minimalist vector silhouettes and supports drag-and-drop import of GIF, APNG, WebP, image folders, and multi-action pet packs. Changes speed or switches actions based on CPU load, temperature, or alerts, lets you preview all animations at once, and rests automatically when idle or locked.
- **Popover & Standalone Window**: Click the menu bar or press your shortcut for a quick popover, or right-click and open the standalone monitor window with always-on-top pinning and one-click pause. Covers CPU, GPU, Neural Engine, memory, network, temperatures, disk, battery & power draw, Bluetooth peripherals, and fans—plus split-view process and port management and up to 90 days of searchable history with CSV export.
- **Native, Minimal, Nearly Offline**: Pure Swift paired with a zero-dependency Rust hardware core and a handy CLI. Small footprint and low idle usage. Nothing is ever uploaded: zero network requests by default—GitHub Releases is only contacted when you check for updates in **About & Updates** or opt into daily checks.

---

## Installation

> **Apple Silicon only**, macOS 14.0+. Hardware power, frequency, and thermal telemetry rely on Apple Silicon-specific interfaces; Intel Macs are not supported.

### Option 1: Download Prebuilt Binary

Prebuilt **Release** and **Nightly** builds are published automatically via GitHub Actions:

1. Open the **Releases** page on the right and download the latest `Ticker-*-macos-arm64.zip`, or pick **Nightly** for the latest `main` build.
2. Unzip and drag `Ticker.app` into `/Applications`.
3. Automated builds currently use **ad-hoc signing**. On first launch, if macOS says the app cannot be opened or is damaged, clear the quarantine attribute once in Terminal:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Ticker.app
   ```
4. Launch `Ticker.app`. Left-click the menu bar for the popover, or right-click to open the standalone window and switch presets. In **Settings → General**, you can enable Launch at Login, bind a global shortcut, and check for updates; in **Settings → Menu Bar**, you can switch layouts and import pet packs.

### Option 2: Build from Source

Requires an **Apple Silicon Mac**, macOS 14.0+, **Xcode Command Line Tools**, and **Rust 1.85+**—full Xcode is not needed:

```sh
make run       # Build and launch Ticker.app
make install   # Install to /Applications/Ticker.app and launch
```

---

## Pet Pack Formats & Attribution

The Ticker repository **does not bundle any third-party pet artwork or assets**—only built-in minimalist vector silhouettes are included out of the box. You can import your own characters under **Settings → Menu Bar → Animated Runner → Library**.

Ticker's importer is compatible with the following upstream formats and community resources, with credit to their respective authors:

- **`pack.json` pet pack format**: Originated from **[dsh-go](https://github.com/ccch1mneyyy/dsh-go)** ([DSH-TUI](https://dshtui.com/) ecosystem, **AGPL-3.0**).
- **"Whale Girl" pet pack in the screenshots**: From the **[DSH-TUI Whale Girl page](https://dshtui.com/pets/whale-girl-emoji/)**, the DSH-TUI mascot. All character and artwork copyrights belong to the original authors; used strictly for UI demonstration and not distributed with this repository.
- **`theme.json` theme pack format**: Compatible with **[clawd-on-desk](https://github.com/rullerzhou-afk/clawd-on-desk)** desktop pet themes; *Calico* in the Library screenshot is an imported example.
- **Other animation formats**: Supports **[RunCat RunnerGallery](https://runcat-dev.github.io/RunnerGallery/)** packs as well as standard GIF / APNG / WebP files and frame sequence folders.

---

## Documentation

- [Development & Build Guide](docs/en/development.md) — Make targets, project layout, CLI flags, configuration, and benchmarks
- [Apple Silicon Telemetry Notes](docs/en/private-apis.md) — Rootless IOReport / IOHID / SMC hardware telemetry notes
- [Packaging & Release Guide](docs/en/release.md) — Automated GitHub Actions releases and local signing & notarization
- [Changelog](docs/en/CHANGELOG.md) — User-facing updates and improvements
