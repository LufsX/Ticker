# Changelog

[中文](../../CHANGELOG.md) | English

## Dev

### 2027-01-02

- Added CLI commands --brief, --smart, --wifi, --kill-port (with protocol/PID filtering and protected-process checks), and --processes --sort power.
- Upgraded the compact HUD with Grid and Single-Line Pill modes, 2–6 customizable metrics, opacity and click-through controls (hold Option to interact), and an inline Keep Awake toggle; added 4 new global hotkeys, ticker:// URL automation, and faster settings saves.
- Added rootless SSD health and temperature (SMART), Wi-Fi link rate and signal quality, USB-PD adapter profiles and charging pause diagnostics, battery voltage, on-demand memory bandwidth, and display refresh/HDR info with matching thresholds and runner ranges; power-flow rendering uses fewer resources.
- Added sleep battery drain reports and system event markers on history charts (sleep/wake, power source switches, thermal throttling, alerts, and Keep Awake), following history persistence and cache cleanup; long-window charts and overlays render more smoothly.
- Port details now support sending SIGHUP with confirmation and copying a curl command, with a cleaner narrow-panel action bar that keeps Reveal in Finder.
- Processes now show real-time power draw, power sorting, peak memory, and Neural Engine memory, automatically hiding lower-priority columns on narrow windows.
- Added smooth transitions with threshold hysteresis for the power flow diagram between external power and battery assist, plus smoother animations for ring/gauge dials, thermal/GPU bars, and tile drag sorting.
- Alert rules can now switch menu bar presets, toggle Keep Awake, or run opt-in local commands; local commands stay disabled by default and require explicit per-command approval on this Mac.
- Process details now include Pause/Resume, Lower Priority, and Awake Until Exit controls, with inline badges for paused and low-priority processes.
- Added built-in rootless Keep Awake controls in the menu bar menu, popover banner, standalone window, and CLI (--awake), with timers, keep-display-on, and low-battery auto-stop.
- Multi-fan Macs now show per-fan speeds in Overview, System Brief, and the standalone window. History plots all fans together on Fan Speed and Target Fan Speed charts with per-fan hover readings and CSV export.

### 2026-12-29

- The overview list uses less CPU by refreshing only visible cards. Hidden process and port tiles no longer trigger scans in the editor.
- Switching between half-width and full-width tiles keeps them inside the editor and prevents the switch from flashing black.
- Choose primary and secondary readings for each CPU and GPU tile. Try the new combined view or move along a chart to inspect a sample.
- The list now offers a compact two-column view, groups cores by type, and keeps trends visible when cards are collapsed. The power card shows component readings and the last minute’s average and peak.
- Create multiple custom tiles with two to four metrics each. New tiles show load, cooling, system pressure, and estimated energy use for this session.
- The dashboard lets less background color through. The menu bar preview and footer use a simple translucent fill. You can turn off Liquid Glass in Settings → General → Appearance.
- The dashboard defaults to M (frequency × utilization). Switch to M% to see the maximum frequency of each CPU core group and the GPU, along with their load relative to that maximum.
- In the standalone window, hover details appear immediately, stay put as you pass over other items, and linger briefly when you move away. Per-core readings wrap into rows to keep every core visible.

### 2026-12-27

#### Experience & Performance

- On macOS 26 and later, Liquid Glass extends across the popover, dashboard, and mini window, including cards, buttons, sliders, switches, and text fields. Earlier systems and Macs with Reduce Transparency enabled keep the original appearance.
- Power readings have no preset wattage limit. By default, they use up to three digits, such as 0.22W, 12.3W, 123W, or 1.23kW. You can still choose milliwatts in the menu bar.
- Fixed CPU and memory power readings getting stuck at zero on some Macs at fast refresh rates and reduced spurious spikes in history.
- The menu bar and dashboard use less CPU when refreshing power and frequency readings together.

### 2026-12-18

#### New Features

- When Bluetooth permission has not been granted, both Overview (Tiles & List) and Settings → Panel now persistently show a Permission Needed prompt with an action to authorize or open Bluetooth privacy settings.

#### Experience & Performance

- Improved tile context menus: live updates pause while the menu is open and resume with a single smooth refresh instead of bursting repeatedly on cancel.
- Refined Overview and Activity tab transitions and removed the duplicate List/Tiles switcher from the Overview header (configure layout in Settings → Panel).
- Fixed repeated animations when clicking Revert in the Panel Tiles settings editor.
- Added hover highlights to the Top Processes and Local Services tiles (including half-width port chips) in Overview.
- Cleaned up and unified UI wording across Chinese and English, pruned unused translation entries, and fixed duplicate “cycles” wording for battery cycle count in English.

### 2026-12-17

#### New Features

- Added a customizable Tiles layout for Overview with half-width/full-width pairing, multiple visualization styles (including a 3-column power flow diagram, top processes, and local services), and a one-click List/Tiles switcher at the top.
- Added a live tile layout editor in Settings with drag-and-drop ordering, quick empty-slot filling, flip-to-configure styles and widths, presets with undo, and opt-in Bluetooth headset battery authorization; fanless or desktop Macs automatically hide unsupported fan/battery items.

#### Experience & Performance

- Dramatically improved switching smoothness between Overview and Settings in both the menu bar popover and Dashboard window, even in Tiles mode.
- Dramatically sped up switching between the Menu Bar and Panel tabs in Settings, eliminating tab-switch lag.
- Added smooth sliding and directional transitions for the Overview List/Tiles bar, Settings category bars, tile Half/Full width switches, and slider taps.
- Further trimmed UI code and build output for a smaller app bundle.
- Stopped prompting for Bluetooth permission automatically; headset batteries are now read only after permission is granted or explicitly enabled.

### 2026-12-16

#### Experience & Performance

- Pet pack recommended state rules now adapt to the distinct animations actually included in each pack, avoiding duplicate rules and adjusting CPU load thresholds automatically.
- Reworked the menu bar group `+` and bottom Add Item menus into a native categorized menu with all metrics (including per-core CPU), appending to the last group by default.

### 2026-12-15

#### New Features

- Menu bar supports custom groups: split items into multiple separate icons and set each group's name, layout, separator, spacing and click action.
- The animated icon is now part of your menu bar groups, so it can be reordered and moved between groups like any other item, or live in its own icon.

#### Experience & Performance

- Redesigned the menu bar group editor: preview and list locate each other, with drag-and-drop and one-click group moves.
- Unified the wording and terms across menu bar settings.
- Fixed lag when toggling or switching options in the animated icon settings.
- Fixed the delay when switching the menu bar popover between groups.
- Lower background monitoring energy use and memory footprint.
- Smaller app bundle and lighter UI rendering.
- Smoother process and port list refreshes, and expanding a process detail shows the latest data right away.
- Settings feels smoother when you scroll or expand and collapse items.

### 2026-12-12

#### Experience & Performance

- Fixed History staying on the old time range after switching ranges quickly.
- Process search no longer misses results: processes you have not scrolled to, or beyond the display limit, are found too.
- Fixed icons that occasionally stopped refreshing and empty details for some processes.
- Fixed pinned processes bypassing the search filter while paused, and jumping by start time no longer picks a new process that reuses the same PID.

### 2026-12-11

#### New Features

- The update card now shows the new version, its size and download progress, and lets you skip a version you do not want.
- Update checks fall back to another mirror automatically, and a verified download can relaunch right away.
- Clicking an available or installed update notification opens the update card.

#### Experience & Performance

- Pausing now also stops the Overview process ranking, and picking a process from that ranking still opens its details.
- Fixed list content jumping while a process row expands, and manual refresh no longer blocked by scrolling.
- Fixed temperature and fan readings that could stop updating after reloading settings.

---

## v0.2.0

### 2026-12-09

#### New Features

- Added one-click **System Brief** copy in the app and `--brief` on the command line.
- Added a compact floating **HUD** mode for the monitor window that stays on top and toggles back to full view in one click.
- History now supports dual-metric overlay comparison (with suggested pairings, shared or dual Y-axes) and live pause/resume.
- Processes now include a process tree view, disk I/O and wakeup metrics, and one-click termination for an entire process tree.
- Alerts now keep a history list and support muting for 30 minutes or 1 hour from both Settings and the menu bar context menu.
- Added GPU renderer usage, tiler usage, and allocated memory metrics to Overview and pickers.
- Added `--processes`, `--ports`, and `--kill-port` commands to the CLI.

#### Experience & Performance

- Improved history saving and recovery so closing the window or restarting no longer leaves blank gaps or drops the last 60 seconds of high-resolution data.
- Smoother transitions when switching History metrics, time ranges, and overlays, with full Reduce Motion support.
- Expanding the Network card now shows interface, VPN badge, and IP without a delayed height jump, and Overview sparklines no longer shift the layout.
- Clamped minimum and maximum sizes for the monitor window and compact HUD, and fixed a crash triggered after closing windows.
- Smaller app bundle and lower idle CPU and memory usage for smoother menu bar rendering and longer battery life.

### 2026-12-06

#### New Features

- Activity is now split into a list and a detail pane, showing command, thread count, and grouped instances.
- History gains a metric sidebar with search, categories, and an order toggle.
- Overview cards render from a compact spec, so refreshes cost less.
- Update checks can be cancelled, so a stalled network no longer leaves you waiting.
- Menu bar drawing, pet pack decoding, and history writes cost less.
- Lists scroll smoothly now: content refreshes wait until scrolling stops, and app icons decode in the background.
- Update checks can use a mirror, fall back to the next one automatically, and show a hint when they do.

#### Experience & Performance

- Charts redraw only the area that changed, so long windows scroll smoothly.
- The monitor window keeps updating while minimized, so restoring it shows fresh data.

### 2026-12-05

#### New Features

- Threshold colors can now be freely added or removed, and each rule can be enabled or disabled independently.
- Real-time color band preview when editing thresholds, with four preset color schemes available for one-click application.
- Built-in update checks with **Stable** and **Nightly** channels: check manually from **About & Updates**, get at most one automatic check per day, then download and install on relaunch or quit.
- New **About & Updates** section that keeps version, commit, and update status in one place.
- Send notifications from the command line (`--notify`), complete with your animated icon or pet action thumbnail.
- Switch themes, presets, icon states, open specific popover tabs, and list icon IDs from the terminal.
- Added a **Preview All** toggle in Animated Runner settings to animate every state and library asset at once.
- Library items now show their icon ID with one-click copy.
- Added an **About Ticker** card in Settings to view and copy the app version.
- The menu bar and charts can now show performance-core and efficiency-core usage separately.
- New standalone monitor window with roomier Overview, Activity, History, and Settings pages.
- The monitor window can stay on top and pause live updates, and closing it stops the matching sampling.
- Overview gains separate performance/efficiency core curves, memory pressure, average and peak power, total network traffic, disk throughput, and top processes.
- `Ticker --open dashboard` opens the monitor window from the terminal, and a repeat run hands the request to the instance already running.
- Power, charging wattage, and battery temperature now update in real time instead of lagging by tens of seconds.
- Cards in Settings light up on hover, so it is obvious which one you are editing.
- Coming back from History or Activity keeps the Overview list where you left it.

#### Experience & Performance

- The Processes tab refreshes with less overhead, keeping scrolling and tab switches smooth.
- Smoother pet pack loading and tab switching, plus an even smaller app size.
- Notifications now play a sound: after the first grant, Ticker asks once more if sound is still off, and falls back to the system alert tone when the system will not play it.
- Long-window history charts no longer jitter, even when only a few dozen points span 7 or 30 days.
- Power, voltage, and current metrics now use the correct units in the History chart.
- The confirm prompt for ending a process or closing a port now floats above the list instead of shoving the page around.
- With the menu bar popover and the monitor window both open, clicking elsewhere no longer jumps you back to the window's Space.
- Configuration warnings now slide in instead of popping out of nowhere.
- Animations across the app share one rhythm, and Reduce Motion is respected everywhere.
- Hidden Overview cards no longer keep collecting trend data, which saves power.
- Editing Settings redraws only the card you touched, so sliders and text fields keep up with your input.
- Settings opens faster, and the icon library is only counted when you open it.
- Frequency readings are now label-checked, so a few machines stop showing bogus values.
- Settings, Overview, and the monitor window share one card style, and charts redraw with less work.

---

## v0.1.0

### 2026-12-04

#### New Features

- Every menu bar item can choose single-line or two-line layout, with line, bar, or ring micro-charts and gradient colors.
- Upload and download speeds stack compactly by default and can be split or merged with one click in Settings.
- Import popular pet packs and custom GIF / APNG / WebP animations that switch automatically by load, idle state, or alerts.
- Overview now shows adapter input power, voltage/current, system power draw, Bluetooth battery levels, external drives, and all thermal sensors.
- Expand any Overview card to toggle individual readings, and adjust popover height to your liking.
- Save multiple menu bar presets and switch them from the menu bar right-click menu; added smooth fade transitions for light/dark mode.
- Pinned the live menu bar preview to the top of Settings so you can see changes without scrolling.

#### Experience & Performance

- Automatically pauses unnecessary polling on display sleep or screen lock for lower battery and memory use.

---

### 2026-12-03

#### New Features

- Added Simplified Chinese, Traditional Chinese, and English interfaces with instant switching in Settings.
- Added a **Processes** tab to Activity with sorting by CPU, memory, or name and grouping for matching processes.
- Port entries now show full command lines and memory usage, and automatically merge duplicate listeners.
- Extended history retention up to 90 days, preserved across app restarts.
- Introduced the animated menu bar runner, font weight controls, and a menu bar right-click menu.
- Disk space now shows both directly available and purgeable capacity.

#### Experience & Performance

- Significantly smaller app bundle and snappier multi-core charts and panel updates.

---

### 2026-12-02

#### New Features

- Unified Overview, Activity, History, and Settings into a single popover with `⌘1–⌘4` shortcuts and auto-dismiss on click outside.
- Added custom global hotkeys, Launch at Login, and live menu bar preview.
- Added two-line stacked menu bar layouts and per-item style customization.
- Added a dev-service filter to Ports along with app icons, working directories, and endpoint details.
- Added time-range controls and Y-axis ticks to History charts.

#### Experience & Performance

- Lower background CPU and memory usage while idle.

---

### 2026-12-01

#### Initial Release

- Lightweight menu bar system monitor for Apple Silicon Macs—view CPU, memory, network, disk, battery, power, frequency, GPU, temperatures, and fans without admin privileges.
- Includes live history charts, threshold colors, local alert notifications, on-demand port scanning, and one-click process termination with system-process protection.
