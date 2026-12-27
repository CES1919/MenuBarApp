//
//  MonitorModel.swift
//  Lightweight observable state, sampling loop, settings persistence, and
//  user LaunchAgent lifecycle for ProcExpMonitor.
//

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

    /// Currently expanded chart metric in the Popover showing ranked processes.
    var activeRankingMetric: MonitorMetric? = nil {
        didSet {
            if activeRankingMetric == .network {
                scheduleSocketScanIfNeeded()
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
    var launchAtLoginEnabled: Bool = false

    // Providers.
    private let systemStats: any SystemStatsProviding
    private let gpuStats = GPUStatsProvider()
    private let batteryStats: any BatteryStatsProviding
    private let processProvider: any ProcessDataProviding
    private let networkProvider: any NetworkProviding
    private var powerObserver: BatteryPowerNotificationObserver?

    private var samplingTask: Task<Void, Never>?
    private var popoverPrimeTask: Task<Void, Never>?
    private var streamGeneration = 0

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

    func start() {
        stop()
        ensurePowerObserver()
        guard !paused else { return }

        streamGeneration += 1
        let generation = streamGeneration
        let interval = max(0.25, refreshInterval)

        samplingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.streamGeneration == generation {
                await self.sampleOnce(includeProcesses: self.isPopoverOpen)
                if Task.isCancelled || self.streamGeneration != generation { break }
                try? await Task.sleep(for: .seconds(interval))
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
        rateTracker.reset()
        processDiskRates = [:]
        processPowerWatts = [:]
        popoverPrimeTask?.cancel()
        popoverPrimeTask = Task { [weak self] in
            guard let self else { return }
            await self.sampleProcessesOnly()
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, self.isPopoverOpen else { return }
            await self.sampleProcessesOnly()
        }
    }

    func endPopoverSession() {
        isPopoverOpen = false
        popoverPrimeTask?.cancel()
        popoverPrimeTask = nil
        activeRankingMetric = nil
        processSocketCounts = nil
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

    func sampleOnce(includeProcesses: Bool = false) async {
        async let statsTask = systemStats.stats()
        async let gpuTask = gpuStats.systemGPUPercent()
        async let batteryTask = batteryStats.batteryInfo()
        let stats = await statsTask
        let gpuPercent = await gpuTask
        let battery = await batteryTask

        let processSnapshot: ProcessSnapshot?
        if includeProcesses {
            processSnapshot = await processProvider.snapshot()
        } else {
            processSnapshot = nil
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
        let latestBattery = await batteryStats.batteryInfo()
        batteryInfo = latestBattery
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

    private func appendSample(
        stats: SystemStats,
        gpuPercent: Double?,
        battery: BatteryInfo,
        processSnapshot: ProcessSnapshot?
    ) {
        func value(_ metric: SystemStats.Metric, _ raw: Double) -> Double {
            stats.unavailableMetrics.contains(metric) ? .nan : raw
        }

        batteryInfo = battery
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
            let ioBytes = record.diskBytesRead.flatMap { read in
                record.diskBytesWritten.map { Double(read) + Double($0) }
            } ?? 0
            if ioBytes > io.value {
                io = MonitorTopConsumer(name: record.name, value: ioBytes)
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

    private func scheduleSocketScanIfNeeded() {
        guard !socketScanInFlight else { return }
        let ids = Array(latestProcessSnapshot.processes.keys)
        guard !ids.isEmpty else { return }
        socketScanInFlight = true
        let provider = networkProvider

        Task.detached(priority: .utility) { [weak self] in
            var counts: [ProcessID: ProcessSocketSummary] = [:]
            for id in ids {
                if let sockets = try? await provider.sockets(of: id), !sockets.isEmpty {
                    let active = sockets.reduce(0) { acc, sock in
                        let isActive = sock.state == "ESTABLISHED"
                            || (sock.proto == .udp4 && sock.remotePort != 0)
                            || (sock.proto == .udp6 && sock.remotePort != 0)
                        return acc + (isActive ? 1 : 0)
                    }
                    counts[id] = ProcessSocketSummary(activeCount: active, totalCount: sockets.count)
                }
            }
            let snapshotCounts = counts
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.socketScanInFlight = false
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
                    return (false, "Unable to determine the ProcExpMonitor executable path.")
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
        if let next = metric.loadLevel(for: value, previous: loadLevels[metric]) {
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
    static let label = "com.sysinternals.procexpmac.monitor"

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
            <true/>
            <key>ProcessType</key>
            <string>Interactive</string>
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
