import AppKit
import Darwin
import Foundation
import ProcexpGraphs
import ProcexpModel
import ProcexpNetwork
import ProcexpSampling
@testable import MenuBarApp

enum RegressionFailure: Error {
    case failed(String)
}

private final class CountingBatteryProvider: BatteryStatsProviding, @unchecked Sendable {
    let hasInternalBattery: Bool
    private let lock = NSLock()
    private var _snapshot: BatteryInfo
    private var _pollCount = 0

    init(hasInternalBattery: Bool, snapshot: BatteryInfo) {
        self.hasInternalBattery = hasInternalBattery
        self._snapshot = snapshot
    }

    var pollCount: Int {
        lock.withLock { _pollCount }
    }

    func setSnapshot(_ next: BatteryInfo) {
        lock.withLock { _snapshot = next }
    }

    func batteryInfo() async -> BatteryInfo {
        lock.withLock {
            _pollCount += 1
            return _snapshot
        }
    }
}

private final class RecordingSystemStatsProvider: SystemStatsProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _lastOptions: SystemStatsOptions?

    var lastOptions: SystemStatsOptions? {
        lock.withLock { _lastOptions }
    }

    func stats() async -> SystemStats {
        await stats(options: .all)
    }

    func stats(options: SystemStatsOptions) async -> SystemStats {
        lock.withLock { _lastOptions = options }
        return SystemStats(
            cpuTotalPercent: 12.0,
            perCoreCPUPercent: [12.0],
            memoryUsed: 4 * 1024 * 1024 * 1024,
            memoryTotal: 16 * 1024 * 1024 * 1024
        )
    }
}

private struct StubBatteryProvider: BatteryStatsProviding {
    var hasInternalBattery: Bool
    var snapshot: BatteryInfo

    func batteryInfo() async -> BatteryInfo {
        snapshot
    }
}

@main
struct MonitorAppRegression {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared

        try verifyMetricMetadata()
        try verifyHistoryRingCircularBuffer()
        try verifyNetworkLoopbackFilterAndSocketSummary()
        try verifyBatterySemanticsAndHysteresis()
        try verifyProcessRateAndRanking()
        try await verifySamplingCoalescingAndCaching()
        try await verifyBackgroundBatteryThrottlingAndUnusedMetrics()
        try await verifyMonitorModel()
        try verifySettingsPersistenceAndMigration()
        try verifyLaunchAgentPlist()
        try verifyActivityMonitorResolution()
        try verifyHistoryGraphRedrawDeduplication()
        try verifyCompositeImageRendering()

        print("MonitorAppRegression passed")
    }

    private static func assert(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw RegressionFailure.failed(message)
        }
    }

    private static func verifyMetricMetadata() throws {
        try assert(
            MonitorMetric.summaryMetrics == [.cpu, .memory, .gpu, .disk, .network, .swap],
            "summaryMetrics mismatch"
        )
        try assert(
            MonitorMetric.defaultMetrics(hasBattery: true) == [.cpu, .memory, .battery],
            "defaultMetrics(hasBattery: true) should include battery"
        )
        try assert(
            MonitorMetric.defaultMetrics(hasBattery: false) == [.cpu, .memory],
            "defaultMetrics(hasBattery: false) should omit battery"
        )

        for metric in MonitorMetric.allCases {
            try assert(!metric.title.isEmpty, "\(metric) title must not be empty")
            try assert(!metric.panelTitle.isEmpty, "\(metric) panelTitle must not be empty")
            try assert(!metric.shortLabel.isEmpty, "\(metric) shortLabel must not be empty")
            try assert(metric.color.a > 0, "\(metric) color alpha must be > 0")
            try assert(metric.compactReadout(nil) == "—", "\(metric) nil compactReadout should be —")
            try assert(metric.compactReadout(.nan) == "—", "\(metric) NaN compactReadout should be —")
            try assert(metric.compactReadout(.infinity) == "—", "\(metric) infinity compactReadout should be —")
            try assert(metric.readout(nil).contains("Unavailable"), "\(metric) nil readout should state Unavailable")
            try assert(!metric.compactReadout(42.5).isEmpty, "\(metric) finite compactReadout must not be empty")
        }

        try assert(MonitorMetric.cpu.compactReadout(24.4) == "24%", "CPU compact readout mismatch")
        try assert(MonitorMetric.swap.compactReadout(0) == "0B", "Swap zero compact readout mismatch")
        try assert(MonitorMetric.disk.compactReadout(1536) == "1.5K/s", "Disk compact readout mismatch")
        try assert(MonitorMetric.battery.compactReadout(99.6) == "100%", "Battery compact readout mismatch")

        // Percentage status load levels (CPU / GPU vs Memory)
        for metric in [MonitorMetric.cpu, .gpu] {
            try assert(metric.loadLevel(for: 0) == .normal, "\(metric) 0% should be normal")
            try assert(metric.loadLevel(for: 39.9) == .normal, "\(metric) 39.9% should be normal")
            try assert(metric.loadLevel(for: 40) == .moderate, "\(metric) 40% should be moderate")
            try assert(metric.loadLevel(for: 69.9) == .moderate, "\(metric) 69.9% should be moderate")
            try assert(metric.loadLevel(for: 70) == .high, "\(metric) 70% should be high")
            try assert(metric.loadLevel(for: 84.9) == .high, "\(metric) 84.9% should be high")
            try assert(metric.loadLevel(for: 85) == .critical, "\(metric) 85% should be critical")
            try assert(metric.loadLevel(for: nil) == .unavailable, "\(metric) nil should be unavailable")
            try assert(metric.loadLevel(for: .nan) == .unavailable, "\(metric) NaN should be unavailable")
        }
        try assert(MonitorMetric.memory.loadLevel(for: 64.9) == .normal, "MEM 64.9% should be normal")
        try assert(MonitorMetric.memory.loadLevel(for: 65) == .moderate, "MEM 65% should be moderate")
        try assert(MonitorMetric.memory.loadLevel(for: 79.9) == .moderate, "MEM 79.9% should be moderate")
        try assert(MonitorMetric.memory.loadLevel(for: 80) == .high, "MEM 80% should be high")
        try assert(MonitorMetric.memory.loadLevel(for: 89.9) == .high, "MEM 89.9% should be high")
        try assert(MonitorMetric.memory.loadLevel(for: 90) == .critical, "MEM 90% should be critical")

        // Non-percentage metrics must stay neutral
        for metric in [MonitorMetric.swap, .disk, .network, .io] {
            try assert(metric.loadLevel(for: 99) == nil, "\(metric) should not have percentage load level")
            try assert(metric.valueColor(for: 1024, colorize: true) == .labelColor, "\(metric) color should remain labelColor")
        }

        // Colorization toggle and dark/light appearance adaptation
        try assert(MonitorMetric.cpu.valueColor(for: 95, colorize: false) == .labelColor, "Disabled colorize should return labelColor")
        try assert(MonitorMetric.cpu.valueColor(for: .nan, colorize: true) == .secondaryLabelColor, "Unavailable value should return secondaryLabelColor")
        let light = NSAppearance(named: .aqua)
        let dark = NSAppearance(named: .darkAqua)
        let lightNormal = MonitorMetric.cpu.valueColor(for: 10, colorize: true, appearance: light)
        let darkNormal = MonitorMetric.cpu.valueColor(for: 10, colorize: true, appearance: dark)
        let darkCritical = MonitorMetric.cpu.valueColor(for: 95, colorize: true, appearance: dark)
        try assert(lightNormal != darkNormal, "Normal green should adapt to light vs dark appearance")
        try assert(darkNormal != darkCritical, "Normal and critical colors must be distinct")

        // Hysteresis anti-flicker transitions (3% buffer on de-escalation, immediate on escalation)
        var cpuState = MonitorMetric.cpu.loadLevel(for: 39.5, previous: nil)
        try assert(cpuState == .normal, "Initial 39.5% CPU should be normal")
        cpuState = MonitorMetric.cpu.loadLevel(for: 40.0, previous: cpuState)
        try assert(cpuState == .moderate, "CPU crossing 40% should immediately escalate to moderate")
        cpuState = MonitorMetric.cpu.loadLevel(for: 38.0, previous: cpuState)
        try assert(cpuState == .moderate, "CPU dipping to 38% should stay moderate within 3% hysteresis band")
        cpuState = MonitorMetric.cpu.loadLevel(for: 37.0, previous: cpuState)
        try assert(cpuState == .moderate, "CPU at exact 37% lower band should stay moderate")
        cpuState = MonitorMetric.cpu.loadLevel(for: 36.9, previous: cpuState)
        try assert(cpuState == .normal, "CPU dropping to 36.9% should de-escalate to normal")
    }

    private static func verifyBatterySemanticsAndHysteresis() throws {
        // Inverted polarity: high charge = normal, low charge = critical
        try assert(MonitorMetric.battery.loadLevel(for: 100) == .normal, "Battery 100% should be normal")
        try assert(MonitorMetric.battery.loadLevel(for: 50) == .normal, "Battery 50% should be normal")
        try assert(MonitorMetric.battery.loadLevel(for: 49.9) == .moderate, "Battery 49.9% should be moderate")
        try assert(MonitorMetric.battery.loadLevel(for: 25) == .moderate, "Battery 25% should be moderate")
        try assert(MonitorMetric.battery.loadLevel(for: 24.9) == .high, "Battery 24.9% should be high")
        try assert(MonitorMetric.battery.loadLevel(for: 15) == .high, "Battery 15% should be high")
        try assert(MonitorMetric.battery.loadLevel(for: 14.9) == .critical, "Battery 14.9% should be critical")

        // Upward recovery hysteresis (+3%) prevents flicker while charging/oscillating
        var batState = MonitorMetric.battery.loadLevel(for: 14.0, previous: .high)
        try assert(batState == .critical, "Battery dropping below 15% must escalate immediately to critical")
        batState = MonitorMetric.battery.loadLevel(for: 17.5, previous: batState)
        try assert(batState == .critical, "Battery rising to 17.5% must hold critical (< 18%)")
        batState = MonitorMetric.battery.loadLevel(for: 18.0, previous: batState)
        try assert(batState == .high, "Battery reaching 18.0% must recover to high")
        batState = MonitorMetric.battery.loadLevel(for: 27.5, previous: batState)
        try assert(batState == .high, "Battery rising to 27.5% must hold high (< 28%)")
        batState = MonitorMetric.battery.loadLevel(for: 53.5, previous: batState)
        try assert(batState == .normal, "Battery jumping to 53.5% must recover directly to normal")

        let chargingInfo = BatteryInfo(
            isPresent: true,
            chargePercent: 78,
            powerState: .charging,
            timeRemainingMinutes: 42,
            cycleCount: 55,
            healthPercent: 98,
            batteryWatts: 28.5,
            adapterWatts: 60
        )
        try assert(chargingInfo.powerState.isPluggedIn, "charging must report plugged in")
        try assert(chargingInfo.powerState.isChargingActive, "charging must report active charging")
        try assert(chargingInfo.formattedTimeRemaining == "42m to full", "charging time remaining mismatch")
        try assert(
            MonitorMetric.battery.readout(78, batteryInfo: chargingInfo).contains("Charging"),
            "Battery readout must include Charging state"
        )
        try assert(
            MonitorMetric.battery.panelTitle(batteryInfo: chargingInfo) == "Battery · Charging",
            "Battery dynamic panelTitle mismatch"
        )

        let holdInfo = BatteryInfo(isPresent: true, chargePercent: 80, powerState: .pluggedNotCharging)
        try assert(holdInfo.powerState.isPluggedIn && !holdInfo.powerState.isChargingActive, "AC hold state mismatch")

        let dischargingInfo = BatteryInfo(
            isPresent: true,
            chargePercent: 64,
            powerState: .discharging,
            timeRemainingMinutes: 195,
            batteryWatts: 7.4
        )
        try assert(!dischargingInfo.powerState.isPluggedIn, "discharging must not report plugged in")
        try assert(dischargingInfo.formattedTimeRemaining == "3h 15m remaining", "discharging time remaining mismatch")
    }

    private static func verifyProcessRateAndRanking() throws {
        let p1 = ProcessID(pid: 101, startTime: 1000)
        let p2 = ProcessID(pid: 202, startTime: 1000)
        let p3 = ProcessID(pid: 303, startTime: 1000)

        let snap1 = ProcessSnapshot(
            timestamp: Date(timeIntervalSince1970: 100),
            interval: 1.0,
            processes: [
                p1: ProcessRecord(
                    id: p1,
                    name: "Compiler",
                    cpuPercent: 145.2,
                    cpuTime: 9_000_000,
                    residentSize: 400_000_000,
                    physFootprint: 512_000_000,
                    pageIns: 120,
                    diskBytesRead: 1_000_000,
                    diskBytesWritten: 2_000_000,
                    energyNanojoules: 1_000_000_000
                ),
                p2: ProcessRecord(
                    id: p2,
                    name: "Browser",
                    cpuPercent: 32.5,
                    cpuTime: 50_000_000,
                    residentSize: 1_900_000_000,
                    physFootprint: 2_400_000_000,
                    diskBytesRead: 90_000_000,
                    diskBytesWritten: 10_000_000,
                    energyNanojoules: 5_000_000_000
                ),
                p3: ProcessRecord(
                    id: p3,
                    name: "Downloader",
                    cpuPercent: 8.0,
                    cpuTime: 1_000_000,
                    residentSize: 80_000_000,
                    physFootprint: 90_000_000,
                    diskBytesRead: 5_000_000,
                    diskBytesWritten: 5_000_000,
                    energyNanojoules: 500_000_000
                ),
            ],
            roots: [p1, p2, p3],
            children: [:],
            system: SystemStats(memoryTotal: 16 * 1024 * 1024 * 1024)
        )

        var snap2Processes = snap1.processes
        // Downloader wrote 20 MB in 2 seconds -> 10 MB/s (beats Browser's 0 B/s despite Browser's larger 100 MB cumulative!)
        snap2Processes[p3]?.diskBytesWritten = 25_000_000
        // Compiler consumed 7e9 nJ in 2 seconds -> 3.50 W; Browser consumed 1e9 nJ -> 0.50 W (500 mW)
        snap2Processes[p1]?.energyNanojoules = 8_000_000_000
        snap2Processes[p2]?.energyNanojoules = 6_000_000_000

        let snap2 = ProcessSnapshot(
            timestamp: Date(timeIntervalSince1970: 102),
            interval: 2.0,
            processes: snap2Processes,
            roots: [p1, p2, p3],
            children: [:],
            system: snap1.system
        )

        var tracker = ProcessRateTracker()
        tracker.update(with: snap1, uptime: 10.0)
        try assert(!tracker.hasBaseline, "First sample should only establish baseline")
        tracker.update(with: snap2, uptime: 12.0)
        try assert(tracker.hasBaseline, "Second sample should compute rates")
        try assert(abs((tracker.diskBytesPerSec[p3] ?? 0) - 10_000_000) < 1, "Downloader disk rate should be 10 MB/s")
        try assert(abs((tracker.powerWatts[p1] ?? 0) - 3.5) < 0.01, "Compiler power draw should be 3.5 W")

        let cpuRank = ProcessRanker.rank(kind: .cpu, snapshot: snap2)
        try assert(cpuRank.items.map(\.id) == [p1, p2, p3], "CPU ranking order mismatch")
        try assert(cpuRank.items.first?.formattedValue == "145.2%", "Top CPU formattedValue mismatch")

        let memRank = ProcessRanker.rank(kind: .memory, snapshot: snap2)
        try assert(memRank.items.map(\.id) == [p2, p1, p3], "Memory ranking order mismatch")

        let diskRank = ProcessRanker.rank(kind: .disk, snapshot: snap2, diskRates: tracker.diskBytesPerSec)
        try assert(diskRank.items.first?.id == p3, "Live disk writer must outrank idle high-cumulative process")
        try assert(diskRank.items[1].id == p2, "Cumulative I/O should tie-break idle processes")

        let batRank = ProcessRanker.rank(kind: .battery, snapshot: snap2, powerWatts: tracker.powerWatts)
        try assert(batRank.items.map(\.id) == [p1, p2, p3], "Battery energy ranking order mismatch")
        try assert(batRank.items[0].formattedValue == "3.50 W", "Top power watts formatting mismatch")
        try assert(batRank.items[1].formattedValue == "500 mW", "Sub-watt mW formatting mismatch")

        let netRank = ProcessRanker.rank(
            kind: .network,
            snapshot: snap2,
            socketCounts: [
                p2: ProcessSocketSummary(activeCount: 6, totalCount: 10),
                p3: ProcessSocketSummary(activeCount: 9, totalCount: 9),
            ]
        )
        try assert(netRank.items.map(\.id) == [p3, p2], "Network active socket ranking mismatch")

        let gpuEmpty = ProcessRanker.rank(kind: .gpu, snapshot: snap2)
        try assert(gpuEmpty.items.isEmpty && gpuEmpty.emptyReason != nil, "GPU should state platform limitation when nil")
    }

    @MainActor
    private static func verifyMonitorModel() async throws {
        let stubBattery = StubBatteryProvider(
            hasInternalBattery: true,
            snapshot: BatteryInfo(isPresent: true, chargePercent: 88, powerState: .charging, batteryWatts: 22.0)
        )
        let model = MonitorModel(settingsEnabled: false, batteryStats: stubBattery)
        try assert(
            model.metrics == MonitorMetric.defaultEnabledMetrics,
            "settingsEnabled: false should preserve deterministic base defaultEnabledMetrics"
        )

        let normalized = MonitorModel.normalizedMetrics([.gpu, .cpu, .gpu, .swap, .cpu])
        try assert(normalized == [.gpu, .cpu, .swap], "Normalization should preserve order and deduplicate")
        try assert(MonitorModel.normalizedMetrics([]) == [.cpu], "Empty normalization should fall back to [.cpu]")

        model.toggleMetric(.network)
        try assert(model.metrics == [.cpu, .memory, .network], "toggleMetric should append new metric")

        model.toggleMetric(.cpu)
        try assert(model.metrics == [.memory, .network], "toggleMetric should remove existing metric")

        model.toggleMetric(.memory)
        try assert(model.metrics == [.network], "should leave last metric")

        model.toggleMetric(.network)
        try assert(model.metrics == [.network], "must refuse to remove sole enabled metric")

        model.setMetricOrder([.cpu, .memory, .battery])
        model.moveMetrics(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        try assert(model.metrics == [.battery, .cpu, .memory], "moveMetrics reorder mismatch")

        model.toggleRankingMetric(.cpu)
        try assert(model.activeRankingMetric == .cpu, "Clicking CPU chart should select CPU ranking")
        model.toggleRankingMetric(.memory)
        try assert(model.activeRankingMetric == .memory, "Clicking Memory chart should switch to Memory ranking")
        model.toggleRankingMetric(.memory)
        try assert(model.activeRankingMetric == nil, "Clicking active Memory chart again should collapse ranking")

        model.swapSummaryMetrics(.gpu, .swap)
        try assert(
            model.summaryMetrics == [.cpu, .memory, .swap, .disk, .network, .gpu],
            "swapSummaryMetrics should swap GPU and Swap"
        )

        await model.sampleOnce(includeProcesses: false)
        try assert(model.systemHistoryTimestamps.values.count == 1, "sampleOnce should append timestamp")
        try assert(model.batteryInfo.isPresent && model.batteryInfo.powerState == .charging, "batteryInfo should update")
        try assert(model.batteryHistory.latest == 88, "batteryHistory should record chargePercent")
        try assert(model.loadLevels[.battery] == .normal, "88% battery loadLevel should be normal")
        try assert(!model.busiestProcess.isValid, "sampleOnce(includeProcesses: false) should skip process scan")

        await model.sampleOnce(includeProcesses: true)
        try assert(model.systemHistoryTimestamps.values.count == 2, "second sampleOnce should append timestamp")
        try assert(model.cpuTopHistory.values.count == 2, "top history should stay index-aligned")
        try assert(model.batteryTopHistory.values.count == 2, "batteryTopHistory should stay index-aligned")
        try assert(!model.latestProcessSnapshot.processes.isEmpty, "latestProcessSnapshot should be populated")
        let liveCPURanking = model.rankingResult(for: .cpu)
        try assert(!liveCPURanking.items.isEmpty, "Live CPU ranking should list processes")

        model.beginPopoverSession()
        model.busiestProcess = MonitorTopConsumer(name: "TestWorker", value: 82.5)
        model.endPopoverSession()
        try assert(!model.isPopoverOpen, "endPopoverSession should mark popover closed")
        try assert(!model.busiestProcess.isValid, "endPopoverSession must clear stale busiestProcess")
        try assert(model.latestProcessSnapshot.processes.isEmpty, "endPopoverSession must release cached process snapshot")
        try assert(model.processDiskRates.isEmpty && model.processPowerWatts.isEmpty, "endPopoverSession must clear derived process rates")
    }

    @MainActor
    private static func verifySettingsPersistenceAndMigration() throws {
        let suiteName = "com.menubarapp.monitor-regression.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw RegressionFailure.failed("Failed to create isolated UserDefaults suite")
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            let plistURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(suiteName).plist")
            try? FileManager.default.removeItem(at: plistURL)
        }

        let batteryMac = StubBatteryProvider(
            hasInternalBattery: true,
            snapshot: BatteryInfo(isPresent: true, chargePercent: 100, powerState: .charged)
        )
        let desktopMac = StubBatteryProvider(hasInternalBattery: false, snapshot: .unavailable)

        let writer = MonitorModel(settingsEnabled: false, batteryStats: batteryMac)
        writer.refreshInterval = 2.0
        writer.metrics = [.gpu, .network, .swap]
        writer.summaryMetrics = [.swap, .gpu, .cpu, .memory]
        writer.displayStyle = .graphAndValue
        writer.colorizePercentageValues = false
        MonitorSettingsStore.save(from: writer, defaults: defaults)

        // Schema v2 round-trip must NOT re-add battery if user explicitly removed it.
        let reader = MonitorModel(settingsEnabled: false, batteryStats: batteryMac)
        let migratedV2 = MonitorSettingsStore.load(into: reader, defaults: defaults)
        try assert(!migratedV2, "Schema v2 load should not report v1 migration")
        try assert(reader.refreshInterval == 2.0, "refreshInterval did not round-trip")
        try assert(reader.metrics == [.gpu, .network, .swap], "v2 metrics should respect user disabling battery")
        try assert(reader.summaryMetrics == [.swap, .gpu, .cpu, .memory], "summaryMetrics did not round-trip")
        try assert(reader.displayStyle == .graphAndValue, "displayStyle did not round-trip")
        try assert(reader.colorizePercentageValues == false, "colorizePercentageValues did not round-trip")

        // Schema v1 -> v2 migration on a MacBook must append .battery once while preserving order.
        defaults.set(1, forKey: "monitor.schemaVersion")
        let v1LaptopReader = MonitorModel(settingsEnabled: false, batteryStats: batteryMac)
        let didMigrateLaptop = MonitorSettingsStore.load(into: v1LaptopReader, defaults: defaults)
        try assert(didMigrateLaptop, "Schema v1 should trigger migration")
        try assert(
            v1LaptopReader.metrics == [.gpu, .network, .swap, .battery],
            "Schema v1 migration on MacBook should append .battery"
        )

        // Schema v1 -> v2 migration on a desktop Mac without battery must NOT append .battery.
        let v1DesktopReader = MonitorModel(settingsEnabled: false, batteryStats: desktopMac)
        _ = MonitorSettingsStore.load(into: v1DesktopReader, defaults: defaults)
        try assert(
            v1DesktopReader.metrics == [.gpu, .network, .swap],
            "Schema v1 migration on desktop Mac without battery must not append .battery"
        )
    }

    private static func verifyLaunchAgentPlist() throws {
        let xml = MonitorLaunchAgent.renderPlist(executablePath: "/Applications/MenuBarApp.app/Contents/MacOS/MenuBarApp")
        guard let data = xml.data(using: .utf8) else {
            throw RegressionFailure.failed("LaunchAgent plist is not UTF-8")
        }
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = parsed as? [String: Any] else {
            throw RegressionFailure.failed("LaunchAgent plist root is not a dictionary")
        }
        try assert(dict["Label"] as? String == MonitorLaunchAgent.label, "Label mismatch")
        try assert(dict["Label"] as? String == "com.menubarapp.monitor", "Expected MenuBarApp LaunchAgent label")
        try assert(dict["RunAtLoad"] as? Bool == true, "RunAtLoad must be true")
        let keepAlive = dict["KeepAlive"] as? [String: Any]
        try assert(
            keepAlive?["SuccessfulExit"] as? Bool == false,
            "KeepAlive must set SuccessfulExit=false so crash restarts work without blocking intentional Quit"
        )
        try assert(
            (dict["ProgramArguments"] as? [String])?.first == "/Applications/MenuBarApp.app/Contents/MacOS/MenuBarApp",
            "ProgramArguments mismatch"
        )
        try assert(
            dict["ProcessType"] as? String == "Standard",
            "ProcessType should be Standard to allow energy-friendly scheduling"
        )
    }

    private static func verifyHistoryRingCircularBuffer() throws {
        var ring = HistoryRing<Int>(capacity: 3)
        try assert(ring.isEmpty && ring.latest == nil && ring.values.isEmpty, "Empty ring mismatch")
        try assert(ring.suffix(2).isEmpty, "Empty suffix mismatch")

        ring.append(10)
        ring.append(20)
        try assert(ring.values == [10, 20] && ring.latest == 20, "Partial ring mismatch")
        try assert(ring.suffix(1) == [20] && ring.suffix(5) == [10, 20], "Partial ring suffix mismatch")

        ring.append(30)
        try assert(ring.values == [10, 20, 30] && ring.latest == 30, "Exact-capacity ring mismatch")

        ring.append(40)
        ring.append(50)
        try assert(ring.count == 3, "Wrapped ring count must stay capped at capacity")
        try assert(ring.values == [30, 40, 50], "Wrapped ring ordering mismatch: \(ring.values)")
        try assert(ring.latest == 50, "Wrapped ring latest mismatch")
        try assert(ring.suffix(2) == [40, 50], "Wrapped ring suffix(2) mismatch: \(ring.suffix(2))")
        try assert(ring.suffix(3) == [30, 40, 50], "Wrapped ring suffix(3) mismatch")

        ring.removeAll()
        try assert(ring.isEmpty && ring.latest == nil && ring.values.isEmpty, "removeAll did not reset ring")
    }

    private static func verifyNetworkLoopbackFilterAndSocketSummary() throws {
        try assert(
            !SystemStatsProvider.shouldCountNetworkInterface(flags: Int32(IFF_UP | IFF_LOOPBACK | IFF_RUNNING)),
            "Loopback interface lo0 must be excluded from external network throughput"
        )
        try assert(
            SystemStatsProvider.shouldCountNetworkInterface(flags: Int32(IFF_UP | IFF_RUNNING)),
            "Non-loopback active interface must be counted"
        )
    }

    private static func verifySamplingCoalescingAndCaching() async throws {
        let provider = LibprocDataProvider()
        async let first = provider.snapshot()
        async let concurrentSecond = provider.snapshot()
        let (snapA, snapB) = await (first, concurrentSecond)
        try assert(snapA.processes.count > 10, "Expected live processes from coalesced snapshot")
        try assert(snapA.timestamp == snapB.timestamp, "Concurrent snapshots should coalesce onto in-flight scan")

        let myPID = ProcessInfo.processInfo.processIdentifier
        if let me = snapA.processes.values.first(where: { $0.id.pid == myPID }) {
            try assert(me.userName != nil && !(me.userName?.isEmpty ?? true), "Current process userName should resolve via getpwuid_r cache")
            try assert(me.fileDescriptorCount == nil, "Default sampling should skip per-PID FD table walks")
            try assert(me.version == nil && me.companyName == nil, "Default fast sampling should skip Mach-O/plist metadata parsing")
        }
        let appProcesses = snapA.processes.values.filter { ($0.executablePath ?? "").contains(".app/Contents/MacOS/") }
        if let sampleApp = appProcesses.first {
            try assert(
                sampleApp.iconPath?.hasSuffix(".app") == true,
                "Fast lexical bundle path extraction should still populate .app iconPath"
            )
        }

        // Second pass exercises the live-PID executable path cache and >5ms CPU delta window.
        try? await Task.sleep(for: .milliseconds(30))
        let snapC = await provider.snapshot()
        try assert(snapC.processes.count > 10, "Cached second snapshot must remain populated")

        let net = NetworkProvider()
        let myID = ProcessID(pid: myPID, startTime: 0)
        let fullSockets = (try? await net.sockets(of: myID)) ?? []
        let summary = await net.socketSummary(of: myID)
        try assert((summary?.totalCount ?? 0) == fullSockets.count, "Fast socketSummary totalCount must match full sockets()")
    }

    @MainActor
    private static func verifyBackgroundBatteryThrottlingAndUnusedMetrics() async throws {
        let battery = CountingBatteryProvider(
            hasInternalBattery: true,
            snapshot: BatteryInfo(isPresent: true, chargePercent: 75, powerState: .discharging, batteryWatts: 9.5)
        )
        let sys = RecordingSystemStatsProvider()
        let model = MonitorModel(
            settingsEnabled: false,
            systemStats: sys,
            batteryStats: battery
        )
        // Only enable CPU & Memory across both Menu Bar and Popover to verify unused metrics are skipped.
        model.metrics = [.cpu, .memory]
        model.summaryMetrics = [.cpu, .memory]

        await model.sampleOnce(includeProcesses: false)
        try assert(battery.pollCount == 1, "First closed sample must poll battery once")
        try assert(sys.lastOptions == [.cpu, .memory], "Unused disk/network/swap must be skipped in SystemStatsOptions")

        // Second immediate closed sample should reuse cached battery without hitting powerd/IOKit.
        await model.sampleOnce(includeProcesses: false)
        try assert(battery.pollCount == 1, "Background battery poll must be throttled within 20s window")
        try assert(model.batteryHistory.values == [75, 75], "Throttled battery ticks must keep history ring aligned")

        // Event-driven RunLoop notification must bypass throttling immediately.
        battery.setSnapshot(BatteryInfo(isPresent: true, chargePercent: 76, powerState: .charging, batteryWatts: 32.0))
        await model.refreshBatteryImmediately()
        try assert(battery.pollCount == 2, "refreshBatteryImmediately must bypass throttle")
        try assert(model.batteryInfo.powerState == .charging, "Battery state must update immediately on power event")

        // Open Popover must poll battery live for real-time watt telemetry.
        model.isPopoverOpen = true
        await model.sampleOnce(includeProcesses: false)
        try assert(battery.pollCount == 3, "Open Popover must poll live battery telemetry on every tick")
        model.isPopoverOpen = false

        // Popover-only metric (disk in summaryMetrics, absent from menu bar metrics)
        // must poll on tick 1 and reuse cached value on immediate tick 2 while closed.
        model.metrics = [.cpu, .memory]
        model.summaryMetrics = [.cpu, .memory, .disk]
        model.isPopoverOpen = false
        model.paused = true
        model.suspendForDisplayOrSleep()
        try assert(model.isDisplayOrSystemSuspended, "suspendForDisplayOrSleep must mark suspended")
        model.resumeFromDisplayOrSleep()
        try assert(!model.isDisplayOrSystemSuspended, "resumeFromDisplayOrSleep must clear suspended state")
        model.paused = false
        await model.sampleOnce(includeProcesses: false)
        try assert(
            sys.lastOptions?.contains(.disk) == true,
            "First closed tick should sample Popover-only disk metric"
        )
        await model.sampleOnce(includeProcesses: false)
        try assert(
            sys.lastOptions?.contains(.disk) == false,
            "Immediate second closed tick must throttle Popover-only disk metric within 4s window"
        )

        // Low Power Mode adaptive interval & timer coalescing tolerance.
        model.refreshInterval = 1.0
        model.isLowPowerModeActive = false
        try assert(abs(model.effectiveSamplingInterval - 1.0) < 0.001, "Normal mode should keep 1s interval")
        try assert(model.effectiveTimerTolerance >= 0.2, "Idle timer tolerance should allow coalescing")

        model.isLowPowerModeActive = true
        try assert(abs(model.effectiveSamplingInterval - 2.0) < 0.001, "Low Power Mode should relax 1s interval to 2s while idle")
        model.isPopoverOpen = true
        try assert(abs(model.effectiveSamplingInterval - 1.0) < 0.001, "Open Popover must restore full 1s responsiveness even in Low Power Mode")
        try assert(model.effectiveTimerTolerance <= 0.1, "Open Popover should use tight timer tolerance")
        model.isPopoverOpen = false
        model.isLowPowerModeActive = false
    }

    @MainActor
    private static func verifyHistoryGraphRedrawDeduplication() throws {
        let frame = NSRect(x: 0, y: 0, width: 120, height: 60)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let graph = HistoryGraphView(frame: frame)
        window.contentView = graph
        graph.layoutSubtreeIfNeeded()

        graph.series = [[10.0, .nan, 25.0]]
        graph.maxValue = .nan
        graph.displayIfNeeded()
        graph.layer?.displayIfNeeded()
        try assert(
            !graph.needsDisplay && (graph.layer?.needsDisplay() != true),
            "displayIfNeeded should clear initial dirty flag"
        )

        // Re-assigning identical data containing NaNs must not dirty the view/layer during hover updates.
        graph.series = [[10.0, .nan, 25.0]]
        graph.maxValue = .nan
        graph.showGrid = true
        try assert(
            !graph.needsDisplay && (graph.layer?.needsDisplay() != true),
            "Identical NaN-containing series should not mark HistoryGraphView dirty"
        )

        graph.series = [[10.0, .nan, 26.0]]
        try assert(
            graph.needsDisplay || (graph.layer?.needsDisplay() == true),
            "Changed series sample must mark HistoryGraphView dirty"
        )
    }

    @MainActor
    private static func verifyActivityMonitorResolution() throws {
        let activityURL = MonitorAppDelegate.resolveActivityMonitorURL()
        try assert(activityURL != nil, "System Activity Monitor.app should be resolvable on macOS")
        if let activityURL {
            try assert(
                FileManager.default.fileExists(atPath: activityURL.path),
                "Resolved Activity Monitor path must exist: \(activityURL.path)"
            )
            try assert(
                !activityURL.path.contains("ProcExp"),
                "Standalone MenuBarApp must never resolve or call ProcExp"
            )
        }
    }

    @MainActor
    private static func verifyCompositeImageRendering() throws {
        let sampleValues: [MonitorMetric: [Double]] = [
            .cpu: [12, 25, 48, 35],
            .memory: [60, 62, 64, 65],
            .swap: [0, 1024 * 1024, 2 * 1024 * 1024],
            .disk: [500, 120_000, .nan, .infinity],
            .network: [],
            .gpu: [5, 10, 15],
            .battery: [90, 89, 88, 88],
        ]
        let latestValues: [MonitorMetric: Double?] = [
            .cpu: 35,
            .memory: 65,
            .swap: 2 * 1024 * 1024,
            .disk: .nan,
            .network: nil,
            .gpu: 15,
            .battery: 88,
        ]

        let metricSets: [[MonitorMetric]] = [
            [.cpu],
            [.cpu, .memory],
            [.cpu, .memory, .battery],
            MonitorMetric.summaryMetrics + [.battery],
        ]

        let batteryStates: [BatteryInfo] = [
            BatteryInfo(isPresent: true, chargePercent: 88, powerState: .charging),
            BatteryInfo(isPresent: true, chargePercent: 100, powerState: .charged),
            BatteryInfo(isPresent: true, chargePercent: 80, powerState: .pluggedNotCharging),
            BatteryInfo(isPresent: true, chargePercent: 42, powerState: .discharging),
            .unavailable,
        ]

        for style in MonitorDisplayStyle.allCases {
            var previousWidth: CGFloat = 0
            for metrics in metricSets {
                let image = MenuBarMonitorController.makeCompositeImage(
                    metrics: metrics,
                    style: style,
                    valuesByMetric: sampleValues,
                    latestByMetric: latestValues,
                    batteryInfo: batteryStates[0]
                )
                try assert(image.size.width > 0 && image.size.height == 18, "Invalid image size for \(style)")
                try assert(
                    image.size.width > previousWidth,
                    "Width should grow monotonically for \(style) (\(image.size.width) <= \(previousWidth))"
                )
                previousWidth = image.size.width
                try renderOffscreen(image)
            }

            // Exercise every battery charging/unplugged state in both light & dark appearances.
            for state in batteryStates {
                for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                    let img = MenuBarMonitorController.makeCompositeImage(
                        metrics: [.cpu, .battery],
                        style: style,
                        valuesByMetric: sampleValues,
                        latestByMetric: [.cpu: 22, .battery: state.isPresent ? state.chargePercent : nil],
                        batteryInfo: state,
                        appearance: NSAppearance(named: appearanceName)
                    )
                    try renderOffscreen(img)
                }
            }
        }

        let compactThree = MenuBarMonitorController.makeCompositeImage(
            metrics: [.cpu, .memory, .battery],
            style: .valueOnly,
            valuesByMetric: sampleValues,
            latestByMetric: latestValues,
            batteryInfo: batteryStates[0]
        )
        let graphThree = MenuBarMonitorController.makeCompositeImage(
            metrics: [.cpu, .memory, .battery],
            style: .graphAndValue,
            valuesByMetric: sampleValues,
            latestByMetric: latestValues,
            batteryInfo: batteryStates[0]
        )
        try assert(
            compactThree.size.width < graphThree.size.width * 0.65,
            "valueOnly should be significantly narrower than graphAndValue (\(compactThree.size.width) vs \(graphThree.size.width))"
        )
    }

    private static func renderOffscreen(_ image: NSImage) throws {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(image.size.width * 2)),
            pixelsHigh: Int(ceil(image.size.height * 2)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw RegressionFailure.failed("Failed to create offscreen bitmap context")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
    }
}
