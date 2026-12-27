//
//  MonitorModel.swift
//  Lightweight observable state, sampling loop, settings persistence, and
//  user LaunchAgent lifecycle for MenuBarApp.
//

import AppKit
import Darwin
import Foundation
import Observation
import ProcexpGraphs
import ProcexpModel
import ProcexpNetwork
import ProcexpSampling

@MainActor
@Observable
final class MonitorModel {
    // History rings (capacity 120, newest last).
    var systemHistoryTimestamps = HistoryRing<Date>(capacity: 120)
    var cpuHistory = HistoryRing<Double>(capacity: 120)
    var memoryHistory = HistoryRing<Double>(capacity: 120)
    var swapHistory = HistoryRing<Double>(capacity: 120)
    var diskHistory = HistoryRing<Double>(capacity: 120)
    var networkHistory = HistoryRing<Double>(capacity: 120)
    var gpuHistory = HistoryRing<Double>(capacity: 120)
    var ioHistory = HistoryRing<Double>(capacity: 120)
    var batteryHistory = HistoryRing<Double>(capacity: 120)
    var batteryInfo: BatteryInfo = .unavailable
    let hasBattery: Bool
    var loadLevels: [MonitorMetric: MonitorLoadLevel] = [:]

    // Index-aligned top-consumer rings (populated when popover is open).
    var cpuTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var memoryTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var ioTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var networkTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var gpuTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var batteryTopHistory = HistoryRing<MonitorTopConsumer>(capacity: 120)
    var busiestProcess: MonitorTopConsumer = .none

    // Live process snapshot & derived rates for the Popover ranked process drawer.
    var latestProcessSnapshot: ProcessSnapshot = .empty
    var processDiskRates: [ProcessID: Double] = [:]
    var processPowerWatts: [ProcessID: Double] = [:]
    var processSocketCounts: [ProcessID: ProcessSocketSummary]? = nil
    private var rateTracker = ProcessRateTracker()
    private var socketScanInFlight = false
    private var socketScanTask: Task<Void, Never>?

    /// Currently expanded chart metric in the Popover showing ranked processes.
    var activeRankingMetric: MonitorMetric? = nil {
        didSet {
            if activeRankingMetric == .network {
                scheduleSocketScanIfNeeded()
            } else {
                cancelSocketScan()
            }
        }
    }

    // Persisted preferences.
    private var settingsLoaded = false
    private var normalizingMetrics = false
    private var normalizingSummaryMetrics = false

    var refreshInterval: TimeInterval = 1.0 {
        didSet {
            guard refreshInterval > 0 else {
                refreshInterval = 1.0
                return
            }
            persistSettings()
        }
    }

    var metrics: [MonitorMetric] = MonitorMetric.defaultEnabledMetrics {
        didSet {
            guard !normalizingMetrics else { return }
            let normalized = Self.normalizedMetrics(metrics)
            if normalized != metrics {
                normalizingMetrics = true
                metrics = normalized
                normalizingMetrics = false
            }
            persistSettings()
        }
    }

    var displayStyle: MonitorDisplayStyle = .valueOnly {
        didSet { persistSettings() }
    }

    var colorizePercentageValues: Bool = true {
        didSet { persistSettings() }
    }

    var summaryMetrics: [MonitorMetric] = MonitorMetric.summaryMetrics {
        didSet {
            guard !normalizingSummaryMetrics else { return }
            let normalized = Self.normalizedMetrics(summaryMetrics)
            if normalized != summaryMetrics {
                normalizingSummaryMetrics = true
                summaryMetrics = normalized
                normalizingSummaryMetrics = false
            }
            persistSettings()
        }
    }

    // Runtime state.
    var paused: Bool = false
    var isPopoverOpen: Bool = false
    var isDisplayOrSystemSuspended: Bool = false
    var isLowPowerModeActive: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    var launchAtLoginEnabled: Bool = false

    // Providers.
    private let systemStats: any SystemStatsProviding
    private let gpuStats = GPUStatsProvider()
    private let batteryStats: any BatteryStatsProviding
    private let processProvider: any ProcessDataProviding
    private let networkProvider: any NetworkProviding
    private var powerObserver: BatteryPowerNotificationObserver?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?
    private var screenUnlockObserver: NSObjectProtocol?
    private var lowPowerObserver: NSObjectProtocol?

    static let backgroundBatteryRefreshInterval: TimeInterval = 20.0
    static let popoverOnlyBackgroundRefreshInterval: TimeInterval = 4.0

    private var samplingTask: Task<Void, Never>?
    private var popoverPrimeTask: Task<Void, Never>?
    private var streamGeneration = 0
    private var lastBatteryPollUptime: TimeInterval?
    private var lastPopoverOnlyPollUptime: TimeInterval?
    private var lastCachedSwap: UInt64?
    private var lastCachedDiskRate: UInt64?
    private var lastCachedNetworkRate: UInt64?
    private var lastCachedGPUPercent: Double?

    init(
        settingsEnabled: Bool = true,
        systemStats: any SystemStatsProviding = SystemStatsProvider(),
        batteryStats: (any BatteryStatsProviding)? = nil,
        processProvider: any ProcessDataProviding = LibprocDataProvider(),
        networkProvider: any NetworkProviding = NetworkProvider()
    ) {
        self.systemStats = systemStats
        let resolvedBattery = batteryStats ?? BatteryStatsProvider()
        self.batteryStats = resolvedBattery
        self.hasBattery = resolvedBattery.hasInternalBattery
        self.processProvider = processProvider
        self.networkProvider = networkProvider

        if settingsEnabled {
            self.metrics = MonitorMetric.defaultMetrics(hasBattery: resolvedBattery.hasInternalBattery)
            let migrated = MonitorSettingsStore.load(into: self)
            refreshLaunchAtLoginStatus()
            settingsLoaded = true
            if migrated {
                MonitorSettingsStore.save(from: self)
            }
        } else {
            refreshLaunchAtLoginStatus()
            settingsLoaded = false
        }
    }

    var effectiveSamplingInterval: TimeInterval {
        let base = max(0.25, refreshInterval)
        if !isPopoverOpen && isLowPowerModeActive && base < 2.0 {
            return max(base * 2.0, 2.0)
        }
        return base
    }

    var effectiveTimerTolerance: TimeInterval {
        let interval = effectiveSamplingInterval
        if isPopoverOpen {
            return min(interval * 0.1, 0.1)
        }
        let fraction = isLowPowerModeActive ? 0.35 : 0.25
        return min(interval * fraction, 0.5)
    }

    func start() {
        stop()
        ensurePowerObserver()
        ensureSystemLifecycleObservers()
        guard !paused, !isDisplayOrSystemSuspended else { return }

        streamGeneration += 1
        let generation = streamGeneration

        samplingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.streamGeneration == generation {
                await self.sampleOnce(includeProcesses: self.isPopoverOpen)
                if Task.isCancelled || self.streamGeneration != generation { break }
                let sleepInterval = self.effectiveSamplingInterval
                let sleepTolerance = self.effectiveTimerTolerance
                try? await Task.sleep(for: .seconds(sleepInterval), tolerance: .seconds(sleepTolerance))
            }
        }
    }

    func stop() {
        streamGeneration += 1
        samplingTask?.cancel()
        samplingTask = nil
        popoverPrimeTask?.cancel()
        popoverPrimeTask = nil
    }

    func suspendForDisplayOrSleep() {
        guard !isDisplayOrSystemSuspended else { return }
        isDisplayOrSystemSuspended = true
        stop()
    }

    func resumeFromDisplayOrSleep() {
        guard isDisplayOrSystemSuspended else { return }
        isDisplayOrSystemSuspended = false
        lastBatteryPollUptime = nil
        lastPopoverOnlyPollUptime = nil
        if !paused {
            start()
        } else if hasBattery {
            Task { [weak self] in
                await self?.refreshBatteryImmediately()
            }
        }
    }

    func togglePause() {
        paused.toggle()
        if paused {
            stop()
        } else {
            start()
        }
    }

    /// Invoked when the Summary Popover opens to immediately capture a baseline
    /// and a rapid delta pass so CPU %, Disk B/s, and Energy W rankings populate
    /// without waiting for a long polling interval.
    func beginPopoverSession() {
        isPopoverOpen = true
        lastBatteryPollUptime = nil
        lastPopoverOnlyPollUptime = nil
        rateTracker.reset()
        processDiskRates = [:]
        processPowerWatts = [:]
        popoverPrimeTask?.cancel()
        popoverPrimeTask = Task { [weak self] in
            guard let self else { return }
            async let batteryRefresh: Void = self.hasBattery ? self.refreshBatteryImmediately() : ()
            await self.sampleProcessesOnly()
            _ = await batteryRefresh
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, self.isPopoverOpen else { return }
            await self.sampleProcessesOnly()
        }
    }

    func endPopoverSession() {
        isPopoverOpen = false
        popoverPrimeTask?.cancel()
        popoverPrimeTask = nil
        cancelSocketScan()
        activeRankingMetric = nil
        processSocketCounts = nil
        latestProcessSnapshot = .empty
        processDiskRates = [:]
        processPowerWatts = [:]
        busiestProcess = .none
        rateTracker.reset()
    }

    func toggleRankingMetric(_ metric: MonitorMetric) {
        if activeRankingMetric == metric {
            activeRankingMetric = nil
        } else {
            activeRankingMetric = metric
        }
    }

    func rankingResult(for metric: MonitorMetric, limit: Int = ProcessRanker.defaultLimit) -> ProcessRankingResult {
        ProcessRanker.rank(
            kind: metric.rankingKind,
            snapshot: latestProcessSnapshot,
            diskRates: processDiskRates,
            powerWatts: processPowerWatts,
            socketCounts: metric == .network ? processSocketCounts : nil,
            limit: limit
        )
    }

    private func computeSamplingPlan(now: TimeInterval) -> (
        statsOptions: SystemStatsOptions,
        pollGPU: Bool,
        pollBattery: Bool,
        polledPopoverOnly: Bool,
        reuseSwap: Bool,
        reuseDisk: Bool,
        reuseNetwork: Bool,
        reuseGPU: Bool
    ) {
        let menuSet = Set(metrics)
        let summarySet = Set(summaryMetrics)
        let tracked = menuSet.union(summarySet)

        let shouldPollPopoverOnly: Bool
        if isPopoverOpen {
            shouldPollPopoverOnly = true
        } else if let last = lastPopoverOnlyPollUptime {
            shouldPollPopoverOnly = (now - last) >= Self.popoverOnlyBackgroundRefreshInterval
        } else {
            shouldPollPopoverOnly = true
        }

        func shouldPoll(_ metricNeeded: Bool, inMenuBar: Bool) -> (poll: Bool, reuse: Bool) {
            guard metricNeeded else { return (false, false) }
            if inMenuBar || shouldPollPopoverOnly {
                return (true, false)
            }
            return (false, true)
        }

        let swapPlan = shouldPoll(tracked.contains(.swap), inMenuBar: menuSet.contains(.swap))
        let diskNeeded = tracked.contains(.disk) || tracked.contains(.io)
        let diskInMenu = menuSet.contains(.disk) || menuSet.contains(.io)
        let diskPlan = shouldPoll(diskNeeded, inMenuBar: diskInMenu)

        let netNeeded = tracked.contains(.network) || tracked.contains(.io)
        let netInMenu = menuSet.contains(.network) || menuSet.contains(.io)
        let netPlan = shouldPoll(netNeeded, inMenuBar: netInMenu)

        let gpuPlan = shouldPoll(tracked.contains(.gpu), inMenuBar: menuSet.contains(.gpu))

        var options: SystemStatsOptions = [.cpu, .memory]
        if swapPlan.poll { options.insert(.swap) }
        if diskPlan.poll { options.insert(.disk) }
        if netPlan.poll { options.insert(.network) }

        let pollBattery: Bool
        if !hasBattery {
            pollBattery = (lastBatteryPollUptime == nil)
        } else if isPopoverOpen {
            pollBattery = true
        } else if let last = lastBatteryPollUptime {
            pollBattery = (now - last) >= Self.backgroundBatteryRefreshInterval
        } else {
            pollBattery = true
        }

        return (
            statsOptions: options,
            pollGPU: gpuPlan.poll,
            pollBattery: pollBattery,
            polledPopoverOnly: shouldPollPopoverOnly,
            reuseSwap: swapPlan.reuse,
            reuseDisk: diskPlan.reuse,
            reuseNetwork: netPlan.reuse,
            reuseGPU: gpuPlan.reuse
        )
    }

    func sampleOnce(includeProcesses: Bool = false) async {
        let now = ProcessInfo.processInfo.systemUptime
        let plan = computeSamplingPlan(now: now)
        let cachedBattery = batteryInfo
        let sysProvider = systemStats
        let gpuProvider = gpuStats
        let batProvider = batteryStats
        let procProvider = processProvider
        let priority: TaskPriority = (isPopoverOpen || includeProcesses) ? .userInitiated : .utility

        // Run kernel/IOKit polling off MainActor at `.utility` QoS while idle so
        // Apple Silicon schedules background ticks on low-wattage E-cores.
        let collected = await Task.detached(priority: priority) { () -> (SystemStats, Double?, BatteryInfo, ProcessSnapshot?) in
            async let statsTask = sysProvider.stats(options: plan.statsOptions)
            async let gpuTask: Double? = plan.pollGPU ? gpuProvider.systemGPUPercent() : nil
            async let batteryTask: BatteryInfo = plan.pollBattery ? batProvider.batteryInfo() : cachedBattery
            let stats = await statsTask
            let gpuPercent = await gpuTask
            let battery = await batteryTask
            let processSnapshot: ProcessSnapshot? = includeProcesses ? await procProvider.snapshot() : nil
            return (stats, gpuPercent, battery, processSnapshot)
        }.value

        var stats = collected.0
        var gpuPercent = collected.1
        let battery = collected.2
        let processSnapshot = collected.3

        let completedAt = ProcessInfo.processInfo.systemUptime
        if plan.pollBattery {
            lastBatteryPollUptime = completedAt
        }
        if plan.polledPopoverOnly {
            lastPopoverOnlyPollUptime = completedAt
        }

        // Update or reuse cached values for Popover-only metrics polled on the slower cadence.
        if plan.statsOptions.contains(.swap) {
            lastCachedSwap = stats.unavailableMetrics.contains(.swap) ? nil : stats.swapUsed
        } else if plan.reuseSwap, let cachedSwap = lastCachedSwap {
            stats.swapUsed = cachedSwap
            stats.unavailableMetrics.remove(.swap)
        }

        if plan.statsOptions.contains(.disk) {
            lastCachedDiskRate = stats.unavailableMetrics.contains(.disk) ? nil : stats.diskBytesPerSec
        } else if plan.reuseDisk, let cachedDisk = lastCachedDiskRate {
            stats.diskBytesPerSec = cachedDisk
            stats.unavailableMetrics.remove(.disk)
        }

        if plan.statsOptions.contains(.network) {
            lastCachedNetworkRate = stats.unavailableMetrics.contains(.network) ? nil : stats.networkBytesPerSec
        } else if plan.reuseNetwork, let cachedNet = lastCachedNetworkRate {
            stats.networkBytesPerSec = cachedNet
            stats.unavailableMetrics.remove(.network)
        }

        if plan.pollGPU {
            lastCachedGPUPercent = gpuPercent
        } else if plan.reuseGPU {
            gpuPercent = lastCachedGPUPercent
        }

        appendSample(
            stats: stats,
            gpuPercent: gpuPercent,
            battery: battery,
            processSnapshot: processSnapshot
        )
    }

    /// Updates live process rankings in between regular system-history ticks
    /// without advancing the 120-point system graph timeline twice.
    private func sampleProcessesOnly() async {
        let snap = await processProvider.snapshot()
        guard isPopoverOpen else { return }
        ingestProcessSnapshot(snap, appendTopRings: false)
    }

    /// Immediately refreshes battery/charging state on `IOPowerSources` RunLoop push events.
    func refreshBatteryImmediately() async {
        let provider = batteryStats
        let latestBattery = await Task.detached(priority: .utility) {
            await provider.batteryInfo()
        }.value
        lastBatteryPollUptime = ProcessInfo.processInfo.systemUptime
        if batteryInfo != latestBattery {
            batteryInfo = latestBattery
        }
        let pct = latestBattery.isPresent ? latestBattery.chargePercent : .nan
        updateLoadLevel(for: .battery, value: pct.isFinite ? pct : nil)
    }

    private func ensurePowerObserver() {
        guard powerObserver == nil else { return }
        powerObserver = BatteryPowerNotificationObserver { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.refreshBatteryImmediately()
            }
        }
    }

    private func ensureSystemLifecycleObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        if sleepObserver == nil {
            sleepObserver = wsCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendForDisplayOrSleep()
                }
            }
        }
        if wakeObserver == nil {
            wakeObserver = wsCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumeFromDisplayOrSleep()
                }
            }
        }
        if screenSleepObserver == nil {
            screenSleepObserver = wsCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendForDisplayOrSleep()
                }
            }
        }
        if screenWakeObserver == nil {
            screenWakeObserver = wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumeFromDisplayOrSleep()
                }
            }
        }

        let distCenter = DistributedNotificationCenter.default()
        if screenLockObserver == nil {
            screenLockObserver = distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendForDisplayOrSleep()
                }
            }
        }
        if screenUnlockObserver == nil {
            screenUnlockObserver = distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumeFromDisplayOrSleep()
                }
            }
        }

        if lowPowerObserver == nil {
            lowPowerObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let active = ProcessInfo.processInfo.isLowPowerModeEnabled
                    if self.isLowPowerModeActive != active {
                        self.isLowPowerModeActive = active
                    }
                    if self.hasBattery {
                        await self.refreshBatteryImmediately()
                    }
                }
            }
        }
    }

    private func appendSample(
        stats: SystemStats,
        gpuPercent: Double?,
        battery: BatteryInfo,
        processSnapshot: ProcessSnapshot?
    ) {
        func value(_ metric: SystemStats.Metric, _ raw: Double) -> Double {
            stats.unavailableMetrics.contains(metric) ? .nan : raw
        }

        if batteryInfo != battery {
            batteryInfo = battery
        }
        let batteryPct = battery.isPresent && battery.chargePercent.isFinite ? battery.chargePercent : .nan

        systemHistoryTimestamps.append(Date())
        cpuHistory.append(value(.cpu, stats.cpuTotalPercent))
        let memPct = stats.memoryTotal > 0 && !stats.unavailableMetrics.contains(.memory)
            ? Double(stats.memoryUsed) / Double(stats.memoryTotal) * 100
            : .nan
        memoryHistory.append(memPct)
        swapHistory.append(value(.swap, Double(stats.swapUsed)))
        diskHistory.append(value(.disk, Double(stats.diskBytesPerSec)))
        networkHistory.append(value(.network, Double(stats.networkBytesPerSec)))
        gpuHistory.append(gpuPercent ?? .nan)
        ioHistory.append(
            stats.unavailableMetrics.isDisjoint(with: [.disk, .network])
                ? Double(stats.diskBytesPerSec) + Double(stats.networkBytesPerSec)
                : .nan
        )
        batteryHistory.append(batteryPct)

        updateLoadLevel(for: .cpu, value: cpuHistory.latest)
        updateLoadLevel(for: .memory, value: memoryHistory.latest)
        updateLoadLevel(for: .gpu, value: gpuHistory.latest)
        updateLoadLevel(for: .battery, value: batteryPct.isFinite ? batteryPct : nil)

        if let processSnapshot {
            ingestProcessSnapshot(processSnapshot, appendTopRings: true)
        } else {
            cpuTopHistory.append(.none)
            memoryTopHistory.append(.none)
            ioTopHistory.append(.none)
            networkTopHistory.append(.none)
            gpuTopHistory.append(.none)
            batteryTopHistory.append(.none)
        }
    }

    private func ingestProcessSnapshot(_ processSnapshot: ProcessSnapshot, appendTopRings: Bool) {
        latestProcessSnapshot = processSnapshot
        rateTracker.update(with: processSnapshot)
        processDiskRates = rateTracker.diskBytesPerSec
        processPowerWatts = rateTracker.powerWatts

        if activeRankingMetric == .network {
            scheduleSocketScanIfNeeded()
        }

        var cpu = MonitorTopConsumer.none
        var mem = MonitorTopConsumer.none
        var io = MonitorTopConsumer.none
        var net = MonitorTopConsumer.none
        var gpu = MonitorTopConsumer.none
        var energy = MonitorTopConsumer.none

        for record in processSnapshot.processes.values {
            if record.cpuPercent > cpu.value {
                cpu = MonitorTopConsumer(name: record.name, value: record.cpuPercent)
            }
            let memBytes = Double(record.physFootprint ?? record.residentSize)
            if memBytes > mem.value {
                mem = MonitorTopConsumer(name: record.name, value: memBytes)
            }
            let diskRate = processDiskRates[record.id] ?? 0
            if diskRate > io.value {
                io = MonitorTopConsumer(name: record.name, value: diskRate)
            }
            let netBytes = Double(record.networkBytesPerSec ?? 0)
            if netBytes > net.value {
                net = MonitorTopConsumer(name: record.name, value: netBytes)
            }
            let gpuPct = record.gpuPercent ?? 0
            if gpuPct > gpu.value {
                gpu = MonitorTopConsumer(name: record.name, value: gpuPct)
            }
            let watts = processPowerWatts[record.id] ?? 0
            if watts > energy.value {
                energy = MonitorTopConsumer(name: record.name, value: watts)
            }
        }

        busiestProcess = cpu
        if appendTopRings {
            cpuTopHistory.append(cpu)
            memoryTopHistory.append(mem)
            ioTopHistory.append(io)
            networkTopHistory.append(net)
            gpuTopHistory.append(gpu)
            batteryTopHistory.append(energy)
        }
    }

    private func cancelSocketScan() {
        socketScanTask?.cancel()
        socketScanTask = nil
        socketScanInFlight = false
    }

    private func scheduleSocketScanIfNeeded() {
        guard !socketScanInFlight else { return }
        let ids = Array(latestProcessSnapshot.processes.keys)
        guard !ids.isEmpty else { return }
        socketScanInFlight = true
        let provider = networkProvider

        socketScanTask = Task.detached(priority: .utility) { [weak self] in
            var counts: [ProcessID: ProcessSocketSummary] = [:]
            for id in ids {
                if Task.isCancelled { return }
                if let summary = await provider.socketSummary(of: id), summary.totalCount > 0 {
                    counts[id] = summary
                }
            }
            if Task.isCancelled { return }
            let snapshotCounts = counts
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.socketScanInFlight = false
                self.socketScanTask = nil
                if self.activeRankingMetric == .network {
                    self.processSocketCounts = snapshotCounts
                }
            }
        }
    }

    // MARK: - Metric ordering & selection

    static func normalizedMetrics(_ metrics: [MonitorMetric]) -> [MonitorMetric] {
        var seen = Set<MonitorMetric>()
        var normalized: [MonitorMetric] = []
        for metric in metrics where seen.insert(metric).inserted {
            normalized.append(metric)
        }
        return normalized.isEmpty ? [.cpu] : normalized
    }

    func toggleMetric(_ metric: MonitorMetric) {
        metrics = Self.toggling(metric, in: metrics)
    }

    func moveMetrics(fromOffsets source: IndexSet, toOffset destination: Int) {
        metrics = Self.moving(metrics, fromOffsets: source, toOffset: destination)
    }

    func setMetricOrder(_ order: [MonitorMetric]) {
        metrics = Self.normalizedMetrics(order)
    }

    func toggleSummaryMetric(_ metric: MonitorMetric) {
        summaryMetrics = Self.toggling(metric, in: summaryMetrics)
    }

    func moveSummaryMetrics(fromOffsets source: IndexSet, toOffset destination: Int) {
        summaryMetrics = Self.moving(summaryMetrics, fromOffsets: source, toOffset: destination)
    }

    func swapSummaryMetrics(_ first: MonitorMetric, _ second: MonitorMetric) {
        guard first != second,
              let firstIndex = summaryMetrics.firstIndex(of: first),
              let secondIndex = summaryMetrics.firstIndex(of: second) else { return }
        var updated = summaryMetrics
        updated.swapAt(firstIndex, secondIndex)
        summaryMetrics = updated
    }

    func setSummaryMetricOrder(_ order: [MonitorMetric]) {
        summaryMetrics = Self.normalizedMetrics(order)
    }

    private static func toggling(_ metric: MonitorMetric, in current: [MonitorMetric]) -> [MonitorMetric] {
        if let index = current.firstIndex(of: metric) {
            guard current.count > 1 else { return current }
            var updated = current
            updated.remove(at: index)
            return updated
        }
        return current + [metric]
    }

    private static func moving(
        _ current: [MonitorMetric],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [MonitorMetric] {
        let validIndices = source.filter { current.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return current }
        let moving = validIndices.map { current[$0] }
        var remaining = current
        for index in validIndices.reversed() {
            remaining.remove(at: index)
        }
        let removedBefore = validIndices.filter { $0 < destination }.count
        let insertIndex = max(0, min(remaining.count, destination - removedBefore))
        remaining.insert(contentsOf: moving, at: insertIndex)
        return remaining
    }

    // MARK: - LaunchAgent management

    func refreshLaunchAtLoginStatus() {
        launchAtLoginEnabled = MonitorLaunchAgent.isInstalled()
    }

    func setLaunchAtLogin(_ enabled: Bool) -> (ok: Bool, message: String) {
        defer { refreshLaunchAtLoginStatus() }
        do {
            if enabled {
                guard let executablePath = Bundle.main.executablePath, !executablePath.isEmpty else {
                    return (false, "Unable to determine the MenuBarApp executable path.")
                }
                try MonitorLaunchAgent.install(executablePath: executablePath)
                return (true, "Launch at Login enabled via LaunchAgent.")
            } else {
                try MonitorLaunchAgent.uninstall()
                return (true, "Launch at Login disabled.")
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func updateLoadLevel(for metric: MonitorMetric, value: Double?) {
        if let next = metric.loadLevel(for: value, previous: loadLevels[metric]),
           loadLevels[metric] != next {
            loadLevels[metric] = next
        }
    }

    private func persistSettings() {
        guard settingsLoaded else { return }
        MonitorSettingsStore.save(from: self)
    }
}

// MARK: - Settings Persistence

@MainActor
enum MonitorSettingsStore {
    private enum Key {
        static let schema = "monitor.schemaVersion"
        static let refreshInterval = "monitor.refreshInterval"
        static let metrics = "monitor.metrics"
        static let summaryMetrics = "monitor.summaryMetrics"
        static let displayStyle = "monitor.displayStyle"
        static let colorizeValues = "monitor.colorizeValues"
    }

    static let currentSchemaVersion = 2

    /// Loads persisted settings into `model`. Returns `true` when migrating from
    /// an earlier schema version so the caller can persist the upgraded schema.
    @discardableResult
    static func load(into model: MonitorModel, defaults: UserDefaults = .standard) -> Bool {
        let storedSchema = defaults.integer(forKey: Key.schema)
        guard storedSchema == 1 || storedSchema == currentSchemaVersion else { return false }

        if let interval = defaults.object(forKey: Key.refreshInterval) as? Double, interval > 0 {
            model.refreshInterval = interval
        }

        if let rawMetrics = defaults.array(forKey: Key.metrics) as? [String] {
            let restored = rawMetrics.compactMap(MonitorMetric.init(rawValue:))
            if !restored.isEmpty {
                model.metrics = restored
            }
        }

        if let rawSummary = defaults.array(forKey: Key.summaryMetrics) as? [String] {
            let restored = rawSummary.compactMap(MonitorMetric.init(rawValue:))
            if !restored.isEmpty {
                model.summaryMetrics = restored
            }
        }

        if let rawStyle = defaults.string(forKey: Key.displayStyle),
           let style = MonitorDisplayStyle(rawValue: rawStyle) {
            model.displayStyle = style
        }

        if defaults.object(forKey: Key.colorizeValues) != nil {
            model.colorizePercentageValues = defaults.bool(forKey: Key.colorizeValues)
        }

        // One-time schema v1 -> v2 migration: surface Battery in the menu bar on
        // Macs equipped with an internal battery while preserving existing order.
        if storedSchema == 1 {
            if model.hasBattery && !model.metrics.contains(.battery) {
                model.metrics = model.metrics + [.battery]
            }
            return true
        }
        return false
    }

    static func save(from model: MonitorModel, defaults: UserDefaults = .standard) {
        defaults.set(currentSchemaVersion, forKey: Key.schema)
        defaults.set(model.refreshInterval, forKey: Key.refreshInterval)
        defaults.set(model.metrics.map(\.rawValue), forKey: Key.metrics)
        defaults.set(model.summaryMetrics.map(\.rawValue), forKey: Key.summaryMetrics)
        defaults.set(model.displayStyle.rawValue, forKey: Key.displayStyle)
        defaults.set(model.colorizePercentageValues, forKey: Key.colorizeValues)
    }
}

// MARK: - User LaunchAgent

enum MonitorLaunchAgent {
    static let label = "com.menubarapp.monitor"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static func renderPlist(executablePath: String) -> String {
        let escapedPath = xmlEscaped(executablePath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escapedPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>SuccessfulExit</key>
                <false/>
            </dict>
            <key>ProcessType</key>
            <string>Standard</string>
        </dict>
        </plist>
        """
    }

    static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func install(executablePath: String) throws {
        let agentsDir = plistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        let plistContent = renderPlist(executablePath: executablePath)
        try plistContent.write(to: plistURL, atomically: true, encoding: .utf8)

        // Avoid killing ourselves if we are already executing inside this LaunchAgent.
        let runningAsSelf = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
        if !runningAsSelf {
            let domain = "gui/\(getuid())"
            _ = runLaunchctl(arguments: ["bootout", domain, plistURL.path])
            let result = runLaunchctl(arguments: ["bootstrap", domain, plistURL.path])
            if result.status != 0 {
                let message = result.stderr.isEmpty ? "launchctl bootstrap failed (exit \(result.status))." : result.stderr
                throw NSError(domain: "MonitorLaunchAgent", code: Int(result.status), userInfo: [
                    NSLocalizedDescriptionKey: message,
                ])
            }
        }
    }

    static func uninstall() throws {
        let url = plistURL
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let runningAsSelf = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
        if !runningAsSelf {
            let domain = "gui/\(getuid())"
            _ = runLaunchctl(arguments: ["bootout", domain, url.path])
        }
    }

    private static func xmlEscaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func runLaunchctl(arguments: [String]) -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, errText)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
