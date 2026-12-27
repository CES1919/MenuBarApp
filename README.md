<div align="center">

<img src="./Resources/AppIcon.svg" width="96" height="96" alt="MenuBarApp Icon" />

# MenuBarApp

**A lightweight, ultra-low-energy, zero-dependency native macOS menu bar system & battery monitor.**

<p>
  <strong>English</strong> · <a href="./README.zh-CN.md">简体中文</a>
</p>

<p>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Intel-blue" alt="Apple Silicon & Intel" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-brightgreen" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/Built%20with-Vibe%20Coding-8A2BE2" alt="Vibe Coding" />
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT License" /></a>
</p>

</div>

---

## Overview

**MenuBarApp** is a standalone, unprivileged macOS menu bar agent (`LSUIElement = true`, no Dock icon) written purely in Swift on top of native Apple frameworks (`AppKit`, `SwiftUI`, `Observation`, `IOKit`, `Darwin`).

It delivers real-time system telemetry, a native-proportioned battery indicator, and an interactive Popover dashboard with live top-process rankings—while staying whisper-quiet in the background (~15 MB memory footprint, < 1 idle wakeup/sec).

> **Note:** This project is a **vibe coding** product, built iteratively through AI-assisted development and human review/testing.

---

## Key Features

### Menu Bar Widgets
- **8 Configurable Metrics**: `CPU`, `Physical Memory`, `GPU`, `Disk`, `Network`, `Swap`, `I/O`, and `Battery` — toggle any subset and reorder freely.
- **3 Display Styles**: `Value Only` (compact stacked text), `Graph & Value`, and `Graph Only`.
- **Hysteresis Status Coloring**: Load-level color bands with anti-flicker hysteresis and inverted battery polarity, adapting dynamically to Light and Dark menu bars (including multi-display setups with mixed light/dark wallpapers).
- **Native-Proportioned Battery Icon**: Compact battery gauge with proportional charge fill, charging/AC status glyph, high-contrast dual-clipped percentage digits, and instant plug/unplug updates via system power notifications.

### Interactive Popover & Top Process Rankings
- **Live History Charts**: Drag cards directly inside the Popover to swap positions; hover any chart for a synchronized time crosshair and the top process at that moment.
- **Click-to-Expand Top Processes**: Click any chart card (or the battery status pill) to inspect the live Top 10 processes:
  - **CPU**: Per-process instantaneous CPU% (`100% = 1 core`).
  - **Memory / Swap**: Physical memory footprint and page-ins.
  - **Disk / I/O**: Live per-process throughput (`B/s`) with cumulative byte fallback.
  - **Battery / Energy**: Live per-process SoC power draw (`W` / `mW`) alongside battery health, power draw, adapter rating, cycle count, voltage, and time remaining.
  - **Network**: On-demand active IPv4/IPv6 TCP & UDP socket rankings.
- **Quick Process Actions**: Right-click any process row to copy Name & PID, copy PID, reveal the executable in Finder, or launch macOS `Activity Monitor.app`.

### Low-Energy Design
- **Automatic Sleep & Lock Suspension**: Pauses background sampling when the display sleeps, the screen locks, or the Mac enters sleep, and resumes immediately on wake/unlock.
- **Apple Silicon Efficiency-Core Scheduling**: Runs background polling off the main thread at utility QoS with timer coalescing and automatic Low Power Mode throttling.
- **On-Demand Process Scanning**: Skips full process enumeration completely while the Popover is closed; refreshes background Popover-only metrics and battery telemetry at reduced cadence while keeping 2-minute history charts ready.
- **Redraw Deduplication & Lazy Tooltips**: Avoids redundant menu bar rendering when displayed values are unchanged, caches fonts and SF Symbols, and computes tooltips on demand when hovered.
- **Clean LaunchAgent Lifecycle**: Optional Launch at Login auto-restarts on unexpected crashes while allowing normal quit (`Quit MenuBarApp` / `⌘Q`).

---

## System & Hardware Requirements

### Operating System
| Item | Requirement |
| :--- | :--- |
| **macOS** | **macOS 14.0 (Sonoma)** or later |
| **Permissions** | Standard user account — **no `root`, `sudo`, Full Disk Access, or helper daemon required** |

### Hardware
| Hardware | Support & Notes |
| :--- | :--- |
| **Apple Silicon (`arm64`, M-series)** | **Full support**, including efficiency-core background scheduling, system GPU utilization, `AppleSmartBattery` power telemetry, and per-process SoC energy (`W` / `mW`). |
| **Intel Mac (`x86_64`)** | **Supported**; gracefully falls back when Apple Silicon–specific power/energy counters are unavailable. |
| **MacBooks (Internal Battery)** | Automatically enables the Battery widget, instant AC/charging notifications, and battery health/energy telemetry. |
| **Desktop Macs**<br>(Mac mini / Mac Studio / iMac / Mac Pro) | Automatically detects the absence of an internal battery and hides Battery from default menu bar items. |
| **Displays** | Retina (`@2x` / `@3x`) and multi-display ready, with dynamic per-display Light/Dark appearance support. |

### Build Requirements
- **Xcode Command Line Tools** (`xcode-select --install`, Swift 5.9+) — **full Xcode is not required**.
- **Zero third-party dependencies**.

---

## Quick Start

```sh
# 1. Build the Release app bundle (build/MenuBarApp.app)
bash Scripts/build_menubar_app.sh

# 2. Build, install to /Applications/MenuBarApp.app, and enable Launch at Login
bash Scripts/install_menubar_app.sh

# 3. Run regression tests & live system smoke check
bash Scripts/test_monitor_app.sh
swift run MonitorSmoke

# 4. Uninstall LaunchAgent and /Applications/MenuBarApp.app
bash Scripts/uninstall_menubar_app.sh
```

> Pass `BUILD_CONFIG=debug bash Scripts/build_menubar_app.sh` if you need an unoptimized debug build.

---

## Project Structure

| Path | Description |
| :--- | :--- |
| `App/` | Menu bar application: status item renderer, Popover dashboard, ranked process drawer, Settings window, and LaunchAgent lifecycle. |
| `Sources/ProcexpModel/` | Pure Foundation data models, fixed-capacity ring buffer, formatting helpers, and process ranking engine. |
| `Sources/ProcexpSampling/` | Unprivileged process sampling engine backed by macOS `libproc` and `proc_pid_rusage`. |
| `Sources/ProcexpGraphs/` | System CPU/memory/swap/disk/network telemetry, battery telemetry & power notifications, and AppKit history graph views. |
| `Sources/ProcexpNetwork/` | Per-process IPv4/IPv6 socket inspection and IOKit system GPU utilization reader. |
| `Sources/MonitorSmoke/` | Command-line smoke test verifying live system providers. |
| `Tests/MonitorAppRegression/` | Standalone regression test suite. |
| `Resources/AppIcon.svg` | Vector master app icon rendered into `AppIcon.icns` at build time. |
| `Scripts/` | Build, test, install, and uninstall shell scripts. |

---

## Privacy & Platform Boundaries

- **100% Local & Offline**: No network calls, no analytics, and no external telemetry. Stores only local `UserDefaults` (`com.menubarapp.monitor`) and an optional LaunchAgent (`~/Library/LaunchAgents/com.menubarapp.monitor.plist`).
- **Public macOS APIs Only**:
  - **Per-process GPU%**: macOS does not expose per-process GPU utilization through public unprivileged APIs; system-wide GPU utilization is shown and the GPU process drawer notes this limitation.
  - **Per-process Network Rate**: macOS does not provide a public per-PID network byte counter; to stay lightweight and avoid private frameworks, the Network drawer ranks processes by active IPv4/IPv6 sockets.
  - **Loopback Exclusion**: Loopback (`lo0`) traffic is excluded from system network throughput so local `127.0.0.1` IPC does not inflate external network rates.

---

## References & Inspirations

All source code in **MenuBarApp** is written independently in Swift against public Apple SDK frameworks—no third-party source code is copied or embedded. Design and system-API conventions draw inspiration from:

- **[exelban/stats](https://github.com/exelban/stats)** (`MIT`) — Inspiration for macOS menu bar system monitoring UX, IOKit battery/GPU conventions, and compact multi-metric presentation.
- **[giampaolo/psutil](https://github.com/giampaolo/psutil)** (`BSD-3-Clause`) — Reference for macOS `sysctl` (`VM_SWAPUSAGE`, `NET_RT_IFLIST2`), `proc_pid_rusage`, and `IOBlockStorageDriver` counter semantics.
- **Apple Developer Documentation** (`AppKit`, `SwiftUI`, `IOKit`, `Darwin` / `libproc`) — Official public macOS system and power-source APIs.

---

## License

Released under the **[MIT License](./LICENSE)**.
