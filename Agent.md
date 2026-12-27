# Agent.md — MenuBarApp Development & Maintenance Guide

This document describes the architecture, CommandLineTools-only (no full Xcode) build constraints, and key implementation details of **MenuBarApp**.

---

## 1. Architecture Overview

- **Role**: Standalone, zero-dependency, unprivileged user-space macOS menu bar system & battery monitor (`LSUIElement = true`, no Dock icon).
- **Bundle Metadata**:
  - Install path: `/Applications/MenuBarApp.app`
  - Bundle ID: `com.menubarapp.monitor`
  - LaunchAgent plist: `~/Library/LaunchAgents/com.menubarapp.monitor.plist`
- **Module Layout**:
  - `Sources/ProcexpModel`: Pure Foundation value-type contracts (`ProcessID`, `ProcessRecord`, `SystemStats`, `SystemStatsOptions`, `BatteryInfo`, $O(1)$ circular `HistoryRing`, `RGBA`, `ByteFormat`) and the per-process rate/ranking engine (`ProcessRateTracker`, `ProcessRanker`).
  - `Sources/ProcexpSampling`: Unprivileged process sampler built on `libproc`, `proc_pid_rusage(RUSAGE_INFO_V6)` (including per-process cumulative energy `ri_energy_nj`), thread-safe `getpwuid_r` UID cache, live-PID path cache, lexical `.app` bundle-path extraction (zero Mach-O `mmap`), and coalesced snapshot execution (`SnapshotCoordinator`).
  - `Sources/ProcexpGraphs`: Mach/sysctl/IOKit system telemetry (`SystemStatsProvider` with loopback `IFF_LOOPBACK` filtering and single-property `IORegistryEntryCreateCFProperty` lookups), `IOPowerSources` + `AppleSmartBattery` telemetry with zero-latency RunLoop power notifications (`BatteryStatsProvider`), and AppKit history graph views (`HistoryGraphView`, `SparklineView`, `HistoryGraphRepresentable`).
  - `Sources/ProcexpNetwork`: Allocation-free per-process IPv4/IPv6 TCP/UDP socket counter (`NetworkProvider.socketSummary`) and IOKit `IOAccelerator` GPU utilization reader (`GPUStatsProvider`).
  - `App/`: Menu bar status-item renderer and `NSPopover` controller (`MonitorAppDelegate.swift`), `@Observable` state and low-energy adaptive sampling scheduler (`MonitorModel.swift`), metric metadata and hysteresis status coloring (`MonitorMetric.swift`), SwiftUI Popover dashboard, process ranking drawer, and Settings window (`MonitorGraphViews.swift`).

---

## 2. CommandLineTools-Only Build Constraints

1. **SwiftUI SDK Selection**:
   - In CommandLineTools-only environments (without full Xcode), newer SDKs may lack Xcode's `SwiftUIMacros` plugin.
   - `Scripts/build_menubar_app.sh` and `Scripts/test_monitor_app.sh` automatically select `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` when present and reuse `build/clt-spm` as the incremental SwiftPM scratch directory.
   - **Important**: Do not use `#Preview` macros under `App/` (CLT lacks `PreviewsMacros`).
2. **Release Build & Test Execution**:
   - `Scripts/build_menubar_app.sh` defaults to `BUILD_CONFIG=release` (SwiftPM `-c release` + `swiftc -O`); pass `BUILD_CONFIG=debug` when a debug bundle is needed.
   - Because CLT does not include `XCTest`, regression verification runs via `bash Scripts/test_monitor_app.sh` (compiles `App/` as a `-enable-testing` dynamic library and links `Tests/MonitorAppRegression`) alongside `swift run MonitorSmoke`.
3. **LaunchAgent Lifecycle & Quit Semantics**:
   - The LaunchAgent uses `RunAtLoad = true`, `KeepAlive = { SuccessfulExit = false }`, and `ProcessType = Standard`: launches at login, auto-restarts on unexpected crashes/signals, schedules energy-efficiently, and honors intentional `Quit MenuBarApp` (`exit(0)`) without respawning.

---

## 3. Key Design Details & Gotchas

1. **Low-Energy Background Scheduling & Auto-Suspension**:
   - Sampling automatically suspends on display sleep (`screensDidSleep`), system sleep (`willSleep`), and screen lock (`com.apple.screenIsLocked`), resuming immediately on wake/unlock.
   - Idle background polls execute off `@MainActor` at `.utility` QoS (Apple Silicon E-cores) with coalescing timer tolerance and `2×` interval relaxation when macOS Low Power Mode is active.
   - Metrics enabled in neither the menu bar nor Popover charts are skipped completely; Popover-only metrics poll on a `4s` background cadence while closed (preserving full 2-minute chart continuity); battery telemetry relies on zero-latency `IOPSNotificationCreateRunLoopSource` pushes plus a `20s` background sync while closed (switching to live per-tick updates when the Popover opens).
2. **On-Demand Process Scanning & 180 ms Delta Priming**:
   - Full process scanning is skipped whenever `isPopoverOpen == false`, and `endPopoverSession()` clears `latestProcessSnapshot`, derived rates, and `busiestProcess` to release memory and avoid stale UI data.
   - Opening the Popover (`beginPopoverSession()`) captures a baseline and runs a `180 ms` delta pass so instantaneous CPU%, disk `B/s`, and energy `W/mW` populate immediately without waiting for a full polling cycle.
   - Network socket scanning runs lazily on a utility task only while `.network` is selected and cancels immediately when switching metrics or closing the Popover.
3. **Menu Bar Rendering & Multi-Display Appearance**:
   - `MenuBarMonitorController` deduplicates status-item redraws via `MenuBarVisualSignature`, caches fonts and configured SF Symbols, uses `NSViewToolTipOwner` for lazy hover tooltips, and leaves `appearance: nil` in live rendering so `NSImage(size:flipped:drawingHandler:)` dynamically resolves `NSAppearance.currentDrawing()` per display (supporting mixed Light/Dark multi-monitor menu bars).
   - The battery gauge is drawn at 1:1 macOS ControlCenter proportions (`20.5 × 10.6 pt` body with inset stroke compensation + `1.35 × 3.8 pt` D-shaped terminal cap, `22.5 pt` total inside a `24 pt` tile) with dual-clipped SF Rounded Bold digits across the fill boundary.
4. **`NSPopover` Anchoring, Sizing & Cleanup**:
   - `NSStatusBarButton` has `isFlipped == true`, so the popover must anchor to `.maxY`; expanding/collapsing the process drawer calls `syncPopoverSize()` to recompute `hosting.view.fittingSize` and update `popover.contentSize`.
   - `MonitorAppDelegate.windowWillClose(_:)` releases `settingsWindow` on close so SwiftUI observation subscriptions and backing buffers are freed when Settings is dismissed.
5. **Fully Standalone Execution**:
   - The app has no external helper dependencies; the system process viewer action always opens macOS native `/System/Applications/Utilities/Activity Monitor.app`.

---

## 4. Common Commands

```sh
bash Scripts/test_monitor_app.sh
bash Scripts/build_menubar_app.sh
bash Scripts/install_menubar_app.sh
bash Scripts/uninstall_menubar_app.sh
swift run MonitorSmoke
```
