# Development & Build Guide

[中文](../development.md) | English

## Prerequisites

- Apple Silicon Mac, macOS 14.0+
- Xcode Command Line Tools (full Xcode is not required)
- Rust 1.85+

---

## Common Make Targets

```sh
make build           # Build Rust hardware core and Release Swift binary
make bundle          # Assemble and ad-hoc sign Ticker.app
make run             # Build and restart Ticker.app
make install         # Install to /Applications/Ticker.app and launch (override via INSTALL_DIR)
make bench           # Run a 60s benchmark (startup time, RSS / footprint, CPU, wakeups)
make hardware-check  # Run Rust hardware core and tooling unit tests
make version         # Show current version, commits since last tag, and pending changelog summary
make release         # Launch interactive version bump & release wizard (or pass TO=minor DRY_RUN=1 / TAG=1 / PUSH=1)
make clean           # Remove build artifacts
```

---

## Command-Line Interface

```sh
# Show help and full build version (<semver>-r<commitCount>-<shortHash>)
Ticker.app/Contents/MacOS/Ticker --help
Ticker.app/Contents/MacOS/Ticker --version

# List all built-in and library icon IDs; pass <id> to list pet pack actions (supports --json)
Ticker.app/Contents/MacOS/Ticker --icons
Ticker.app/Contents/MacOS/Ticker --icons whale-girl-66a37c

# Send a system notification through Ticker (automatically attaches current icon/pet thumbnail;
# use --action / --icon to customize)
Ticker.app/Contents/MacOS/Ticker --notify "Build Complete" "Ticker.app bundled"
Ticker.app/Contents/MacOS/Ticker --notify --title "Build Complete" --body "Took 12s" --action happy --silent
Ticker.app/Contents/MacOS/Ticker --notify "Heads up" --icon calico --action notification

# Query or switch runner state, toggle runner, apply presets, or switch theme
Ticker.app/Contents/MacOS/Ticker --set-state working   # Lock state (pass auto to resume; omit to query)
Ticker.app/Contents/MacOS/Ticker --runner toggle       # Toggle animated runner (on|off|toggle; omit to query)
Ticker.app/Contents/MacOS/Ticker --preset              # List presets; pass a preset name to apply
Ticker.app/Contents/MacOS/Ticker --theme dark          # Query or switch appearance (system|light|dark)

# Open the standalone monitor window or popover on a specific page
# Supported: overview | dashboard | ports | processes | history | settings
Ticker.app/Contents/MacOS/Ticker --open dashboard      # Open standalone monitor window
Ticker.app/Contents/MacOS/Ticker --open ports          # Open popover on the Ports tab

# Stream hardware telemetry as JSON lines (example: 5 samples at 1000 ms intervals)
Ticker.app/Contents/MacOS/Ticker --sample 5 1000
```

> Launching `Ticker.app` while an instance is already running forwards the request to the existing instance and opens the standalone monitor window. To run an isolated test instance, pass `--allow-multiple` or set `TICKER_CONFIG=/path/to/config.json`.

---

## Configuration File

All preferences live in a single hot-reloaded JSON file. If corrupted, Ticker backs it up to `.bak` on startup and falls back to defaults:

```text
~/Library/Application Support/Ticker/config.json
```

You can also open, reveal, export, or import your configuration directly under **Settings → General**.

---

## Design Principles & Performance

Ticker has zero third-party runtime dependencies and follows a single-timer, wake-on-demand architecture:

- The entire process maintains a single `DispatchSourceTimer` for tiered sampling, on-demand port/process scans, and menu bar animations.
- Closing the popover or standalone monitor window immediately stops the corresponding SwiftUI rendering, port/process polling, and preview animations, releasing transient caches; switching tabs in the window lazily instantiates models and reclaims inactive pages.
- Screen lock, display sleep, or battery power automatically throttles or pauses sampling and resets delta baselines upon wake.

Reference measurements on Apple M1 (macOS 15, `arm64`):

<!--prettier-ignore-->
| Metric | Reference |
| --- | --- |
| `Ticker.app` bundle size | ~3.0 MB (release ZIP ~1.7 MB) |
| Idle memory (`phys_footprint`, popover & window closed) | ~12–18 MB |
| Idle CPU (popover & window closed) | < 0.3 % |
| Idle wakeups | < 1 /s |
| Cold launch | < 200 ms |
| Third-party runtime dependencies / network calls | 0 / none by default (GitHub Releases is contacted only by a manual update check or after opting into daily automatic checks) |

---

## Project Layout

```text
Ticker/
├── Makefile                    Build, bundle, benchmark, and release targets
├── Package.swift               SwiftPM manifest
├── Resources/
│   ├── Info.plist              App metadata and base version
│   └── i18n.tsv                Localization table (zh-Hans / zh-Hant / en)
├── Sources/
│   ├── Ticker/
│   │   ├── main.swift / CLI.swift
│   │   ├── App/                Status item, menu bar renderer, DSL, hotkeys, notifications, runner engine
│   │   ├── Core/               Single-timer sampler, history ring buffer, config, versioning, alerts, updater
│   │   ├── Providers/          CPU / memory / network / disk / battery & power / peripherals
│   │   ├── Ports/              On-demand port & process scanner, protected process killer
│   │   └── UI/
│   │       ├── Dashboard/      Standalone monitor window and widescreen overview
│   │       ├── Panel/          Menu bar popover shell and controller
│   │       ├── Overview/       Popover metric cards and peripheral widgets
│   │       ├── Activity/       Process & port lists and split-view inspectors
│   │       ├── History/        90-day history charts, metric sidebar, and CSV export
│   │       ├── Settings/       Modular settings, live menu bar preview, asset library, and updater UI
│   │       └── DesignSystem/   Shared card surfaces, motion tokens, and native chart controls
│   └── TickerHardware/         Zero-dependency Rust `#![no_std]` static library
├── .github/workflows/          PR build check & automated Nightly / Release workflows
├── Scripts/                    Rust build & benchmark helper tools
└── docs/                       Documentation (Chinese / English) and preview screenshots
```

---

## Related Documentation

- [Apple Silicon Telemetry Notes](private-apis.md)
- [Packaging & Release Guide](release.md)
