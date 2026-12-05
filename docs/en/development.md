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

# Query or switch runner state, toggle runner, apply presets, switch theme, or open a popover tab
Ticker.app/Contents/MacOS/Ticker --set-state working   # Lock state (pass auto to resume; omit to query)
Ticker.app/Contents/MacOS/Ticker --runner toggle       # Toggle animated runner (on|off|toggle; omit to query)
Ticker.app/Contents/MacOS/Ticker --preset              # List presets; pass a preset name to apply
Ticker.app/Contents/MacOS/Ticker --theme dark          # Query or switch appearance (system|light|dark)
Ticker.app/Contents/MacOS/Ticker --open ports          # Open running popover on a specific tab

# Stream hardware telemetry as JSON lines (example: 5 samples at 1000 ms intervals)
Ticker.app/Contents/MacOS/Ticker --sample 5 1000
```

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
- Closing the popover immediately stops SwiftUI rendering, port polling, and preview animations, releasing transient UI caches.
- Screen lock, display sleep, or battery power automatically throttles or pauses sampling and resets delta baselines upon wake.

Reference measurements on Apple M1 (macOS 15, `arm64`):

<!--prettier-ignore-->
| Metric | Reference |
| --- | --- |
| `Ticker.app` bundle size | ~2.3 MB |
| Idle memory (`phys_footprint`, popover closed) | ~13–18 MB |
| Idle CPU (popover closed) | < 0.3 % |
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
│   │   ├── Core/               Single-timer sampler, history ring buffer, config, versioning, alert rules
│   │   ├── Providers/          CPU / memory / network / disk / battery & power / peripherals
│   │   ├── Ports/              On-demand port & process scanner, protected process killer
│   │   └── UI/                 Popover shell, overview, activity, 90-day history, modular settings
│   └── TickerHardware/         Zero-dependency Rust `#![no_std]` static library
├── .github/workflows/          PR build check & automated Nightly / Release workflows
├── Scripts/                    Rust build & release helper tools
└── docs/                       Documentation (Chinese / English) and preview screenshots
```

---

## Related Documentation

- [Apple Silicon Telemetry Notes](private-apis.md)
- [Packaging & Release Guide](release.md)
