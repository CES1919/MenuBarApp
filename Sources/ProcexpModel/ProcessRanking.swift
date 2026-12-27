//
//  ProcessRanking.swift
//  ProcexpModel — Per-metric ranked top-process computation and rate tracking.
//

import Foundation

public enum ProcessRankingKind: String, Sendable, CaseIterable, Hashable {
    case cpu
    case memory
    case gpu
    case disk
    case io
    case network
    case swap
    case battery
}

public struct ProcessSocketSummary: Sendable, Equatable, Hashable {
    public var activeCount: Int
    public var totalCount: Int

    public init(activeCount: Int, totalCount: Int) {
        self.activeCount = activeCount
        self.totalCount = totalCount
    }
}

public struct RankedProcessItem: Identifiable, Sendable, Equatable {
    public var id: ProcessID
    public var pid: Int32 { id.pid }
    public var name: String
    public var iconPath: String?
    public var executablePath: String?
    /// Numeric value used to compute relative bar fill (`0...1` against #1).
    public var primaryValue: Double
    public var formattedValue: String
    public var secondaryText: String?

    public init(
        id: ProcessID,
        name: String,
        iconPath: String? = nil,
        executablePath: String? = nil,
        primaryValue: Double,
        formattedValue: String,
        secondaryText: String? = nil
    ) {
        self.id = id
        self.name = name
        self.iconPath = iconPath
        self.executablePath = executablePath
        self.primaryValue = primaryValue
        self.formattedValue = formattedValue
        self.secondaryText = secondaryText
    }
}

public struct ProcessRankingResult: Sendable, Equatable {
    public var kind: ProcessRankingKind
    public var title: String
    public var subtitle: String?
    public var items: [RankedProcessItem]
    public var emptyReason: String?

    public init(
        kind: ProcessRankingKind,
        title: String,
        subtitle: String? = nil,
        items: [RankedProcessItem],
        emptyReason: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.items = items
        self.emptyReason = emptyReason
    }
}

/// Tracks per-process cumulative counter deltas (disk I/O bytes and XNU energy
/// nanojoules) across consecutive snapshots to derive instantaneous rates.
public struct ProcessRateTracker: Sendable {
    private var previousUptime: TimeInterval?
    private var previousDiskBytes: [ProcessID: UInt64] = [:]
    private var previousEnergyNJ: [ProcessID: UInt64] = [:]

    public private(set) var diskBytesPerSec: [ProcessID: Double] = [:]
    public private(set) var powerWatts: [ProcessID: Double] = [:]
    public private(set) var hasBaseline: Bool = false

    public init() {}

    public mutating func reset() {
        previousUptime = nil
        previousDiskBytes.removeAll(keepingCapacity: true)
        previousEnergyNJ.removeAll(keepingCapacity: true)
        diskBytesPerSec.removeAll(keepingCapacity: true)
        powerWatts.removeAll(keepingCapacity: true)
        hasBaseline = false
    }

    /// Update derived per-process rates from a fresh `ProcessSnapshot`.
    /// `uptime` defaults to monotonic `ProcessInfo.processInfo.systemUptime`.
    public mutating func update(
        with snapshot: ProcessSnapshot,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        var curDisk: [ProcessID: UInt64] = [:]
        var curEnergy: [ProcessID: UInt64] = [:]
        curDisk.reserveCapacity(snapshot.processes.count)
        curEnergy.reserveCapacity(snapshot.processes.count)

        for (id, record) in snapshot.processes {
            if let r = record.diskBytesRead, let w = record.diskBytesWritten {
                curDisk[id] = r &+ w
            } else if let r = record.diskBytesRead {
                curDisk[id] = r
            } else if let w = record.diskBytesWritten {
                curDisk[id] = w
            }
            if let nj = record.energyNanojoules {
                curEnergy[id] = nj
            }
        }

        if let prevTime = previousUptime {
            let dt = uptime - prevTime
            // Ignore nonsensical or overly stale intervals (e.g. after sleep/pause).
            if dt >= 0.05 && dt <= 30.0 {
                var nextDiskRates: [ProcessID: Double] = [:]
                var nextPowerWatts: [ProcessID: Double] = [:]
                nextDiskRates.reserveCapacity(curDisk.count)
                nextPowerWatts.reserveCapacity(curEnergy.count)

                for (id, bytes) in curDisk {
                    if let prev = previousDiskBytes[id], bytes >= prev {
                        let rate = Double(bytes - prev) / dt
                        if rate > 0 {
                            nextDiskRates[id] = rate
                        }
                    }
                }
                for (id, nj) in curEnergy {
                    if let prev = previousEnergyNJ[id], nj >= prev {
                        let watts = Double(nj - prev) / (dt * 1_000_000_000.0)
                        if watts > 0 {
                            nextPowerWatts[id] = watts
                        }
                    }
                }
                diskBytesPerSec = nextDiskRates
                powerWatts = nextPowerWatts
                hasBaseline = true
            } else if dt > 30.0 {
                diskBytesPerSec = [:]
                powerWatts = [:]
                hasBaseline = false
            }
        }

        previousUptime = uptime
        previousDiskBytes = curDisk
        previousEnergyNJ = curEnergy
    }
}

public enum ProcessRanker {
    public static let defaultLimit = 10

    public static func rank(
        kind: ProcessRankingKind,
        snapshot: ProcessSnapshot,
        diskRates: [ProcessID: Double] = [:],
        powerWatts: [ProcessID: Double] = [:],
        socketCounts: [ProcessID: ProcessSocketSummary]? = nil,
        limit: Int = defaultLimit
    ) -> ProcessRankingResult {
        let cap = max(1, limit)
        let records = Array(snapshot.processes.values)

        if records.isEmpty {
            return ProcessRankingResult(
                kind: kind,
                title: title(for: kind),
                subtitle: subtitle(for: kind, usingFallback: false),
                items: [],
                emptyReason: "Sampling processes…"
            )
        }

        switch kind {
        case .cpu:
            return rankCPU(records: records, limit: cap)
        case .memory:
            return rankMemory(
                records: records,
                memoryTotal: snapshot.system.memoryTotal,
                kind: .memory,
                title: "Top Memory Processes",
                subtitle: "Physical footprint",
                limit: cap
            )
        case .swap:
            return rankMemory(
                records: records,
                memoryTotal: snapshot.system.memoryTotal,
                kind: .swap,
                title: "Top Footprint Processes",
                subtitle: "Physical footprint · macOS manages swap globally",
                includePageIns: true,
                limit: cap
            )
        case .disk:
            return rankDisk(
                records: records,
                diskRates: diskRates,
                kind: .disk,
                title: "Top Disk I/O Processes",
                limit: cap
            )
        case .io:
            return rankDisk(
                records: records,
                diskRates: diskRates,
                kind: .io,
                title: "Top I/O Processes",
                limit: cap
            )
        case .network:
            return rankNetwork(records: records, socketCounts: socketCounts, limit: cap)
        case .gpu:
            return rankGPU(records: records, limit: cap)
        case .battery:
            return rankBattery(records: records, powerWatts: powerWatts, limit: cap)
        }
    }

    public static func title(for kind: ProcessRankingKind) -> String {
        switch kind {
        case .cpu: return "Top CPU Processes"
        case .memory: return "Top Memory Processes"
        case .gpu: return "Top GPU Processes"
        case .disk: return "Top Disk I/O Processes"
        case .io: return "Top I/O Processes"
        case .network: return "Active Network Processes"
        case .swap: return "Top Footprint Processes"
        case .battery: return "Top Energy Processes"
        }
    }

    private static func subtitle(for kind: ProcessRankingKind, usingFallback: Bool) -> String? {
        switch kind {
        case .cpu:
            return "100% = 1 core"
        case .memory:
            return "Physical footprint"
        case .swap:
            return "Physical footprint · macOS manages swap globally"
        case .disk, .io:
            return usingFallback ? "Cumulative bytes (currently 0 B/s)" : "Live I/O rate & cumulative bytes"
        case .network:
            return usingFallback
                ? "Active IP sockets · byte rate unavailable via public API"
                : "Network throughput"
        case .gpu:
            return nil
        case .battery:
            return usingFallback ? "Cumulative SoC energy" : "Real-time SoC power draw"
        }
    }

    private static func rankCPU(records: [ProcessRecord], limit: Int) -> ProcessRankingResult {
        let sorted = records
            .filter { $0.cpuPercent > 0 || $0.cpuTime > 0 }
            .sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                if lhs.cpuTime != rhs.cpuTime { return lhs.cpuTime > rhs.cpuTime }
                return lhs.id.pid < rhs.id.pid
            }
            .prefix(limit)

        let maxPercent = sorted.first?.cpuPercent ?? 0
        let items = sorted.map { rec -> RankedProcessItem in
            let primary = maxPercent > 0 ? rec.cpuPercent : Double(rec.cpuTime)
            return RankedProcessItem(
                id: rec.id,
                name: rec.name,
                iconPath: rec.iconPath,
                executablePath: rec.executablePath,
                primaryValue: max(0, primary),
                formattedValue: String(format: "%.1f%%", max(0, rec.cpuPercent)),
                secondaryText: "PID \(rec.id.pid)"
            )
        }

        return ProcessRankingResult(
            kind: .cpu,
            title: title(for: .cpu),
            subtitle: "100% = 1 core",
            items: items,
            emptyReason: items.isEmpty ? "No active CPU usage recorded yet." : nil
        )
    }

    private static func rankMemory(
        records: [ProcessRecord],
        memoryTotal: UInt64,
        kind: ProcessRankingKind,
        title: String,
        subtitle: String,
        includePageIns: Bool = false,
        limit: Int
    ) -> ProcessRankingResult {
        func footprint(_ r: ProcessRecord) -> UInt64 {
            if let fp = r.physFootprint, fp > 0 { return fp }
            return r.residentSize
        }

        let sorted = records
            .filter { footprint($0) > 0 }
            .sorted { lhs, rhs in
                let lf = footprint(lhs)
                let rf = footprint(rhs)
                if lf != rf { return lf > rf }
                return lhs.id.pid < rhs.id.pid
            }
            .prefix(limit)

        let items = sorted.map { rec -> RankedProcessItem in
            let bytes = footprint(rec)
            var detailParts: [String] = []
            if includePageIns, let pageIns = rec.pageIns, pageIns > 0 {
                detailParts.append("\(compactCount(pageIns)) page-ins")
            } else if memoryTotal > 0 {
                let pct = Double(bytes) / Double(memoryTotal) * 100.0
                if pct >= 0.1 {
                    detailParts.append(String(format: "%.1f%%", pct))
                }
            }
            detailParts.append("PID \(rec.id.pid)")

            return RankedProcessItem(
                id: rec.id,
                name: rec.name,
                iconPath: rec.iconPath,
                executablePath: rec.executablePath,
                primaryValue: Double(bytes),
                formattedValue: ByteFormat.bytes(bytes),
                secondaryText: detailParts.joined(separator: " · ")
            )
        }

        return ProcessRankingResult(
            kind: kind,
            title: title,
            subtitle: subtitle,
            items: items,
            emptyReason: items.isEmpty ? "No process memory footprint data available." : nil
        )
    }

    private static func rankDisk(
        records: [ProcessRecord],
        diskRates: [ProcessID: Double],
        kind: ProcessRankingKind,
        title: String,
        limit: Int
    ) -> ProcessRankingResult {
        struct Entry {
            var record: ProcessRecord
            var rate: Double
            var totalBytes: UInt64
        }

        let entries: [Entry] = records.compactMap { rec in
            let total = (rec.diskBytesRead ?? 0) &+ (rec.diskBytesWritten ?? 0)
            let rate = diskRates[rec.id] ?? 0
            guard rate > 0 || total > 0 else { return nil }
            return Entry(record: rec, rate: rate, totalBytes: total)
        }

        let sorted = entries.sorted { lhs, rhs in
            if lhs.rate != rhs.rate { return lhs.rate > rhs.rate }
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.record.id.pid < rhs.record.id.pid
        }.prefix(limit)

        let anyLiveRate = sorted.contains { $0.rate >= 1 }
        let items = sorted.map { entry -> RankedProcessItem in
            let formattedRate: String
            if entry.rate >= 1 {
                formattedRate = "\(ByteFormat.bytes(UInt64(entry.rate.rounded())))/s"
            } else if anyLiveRate {
                formattedRate = "0 B/s"
            } else {
                formattedRate = ByteFormat.bytes(entry.totalBytes)
            }

            let secondary: String
            if entry.rate >= 1 || anyLiveRate {
                secondary = "\(ByteFormat.bytes(entry.totalBytes)) total · PID \(entry.record.id.pid)"
            } else {
                secondary = "Cumulative · PID \(entry.record.id.pid)"
            }

            return RankedProcessItem(
                id: entry.record.id,
                name: entry.record.name,
                iconPath: entry.record.iconPath,
                executablePath: entry.record.executablePath,
                primaryValue: anyLiveRate ? entry.rate : Double(entry.totalBytes),
                formattedValue: formattedRate,
                secondaryText: secondary
            )
        }

        return ProcessRankingResult(
            kind: kind,
            title: title,
            subtitle: subtitle(for: kind, usingFallback: !anyLiveRate),
            items: items,
            emptyReason: items.isEmpty ? "No process disk I/O recorded." : nil
        )
    }

    private static func rankNetwork(
        records: [ProcessRecord],
        socketCounts: [ProcessID: ProcessSocketSummary]?,
        limit: Int
    ) -> ProcessRankingResult {
        // Prefer real per-process network byte rates whenever provided.
        let withRates = records.filter { ($0.networkBytesPerSec ?? 0) > 0 }
        if !withRates.isEmpty {
            let sorted = withRates.sorted {
                let l = $0.networkBytesPerSec ?? 0
                let r = $1.networkBytesPerSec ?? 0
                return l != r ? l > r : $0.id.pid < $1.id.pid
            }.prefix(limit)

            let items = sorted.map { rec in
                let rate = rec.networkBytesPerSec ?? 0
                return RankedProcessItem(
                    id: rec.id,
                    name: rec.name,
                    iconPath: rec.iconPath,
                    executablePath: rec.executablePath,
                    primaryValue: Double(rate),
                    formattedValue: "\(ByteFormat.bytes(rate))/s",
                    secondaryText: "PID \(rec.id.pid)"
                )
            }
            return ProcessRankingResult(
                kind: .network,
                title: "Top Network Processes",
                subtitle: "Throughput",
                items: items
            )
        }

        guard let socketCounts else {
            return ProcessRankingResult(
                kind: .network,
                title: title(for: .network),
                subtitle: subtitle(for: .network, usingFallback: true),
                items: [],
                emptyReason: "Inspecting active IP sockets…"
            )
        }

        struct SocketEntry {
            var record: ProcessRecord
            var summary: ProcessSocketSummary
        }

        let entries: [SocketEntry] = records.compactMap { rec in
            guard let summary = socketCounts[rec.id], summary.totalCount > 0 else { return nil }
            return SocketEntry(record: rec, summary: summary)
        }

        let sorted = entries.sorted { lhs, rhs in
            if lhs.summary.activeCount != rhs.summary.activeCount {
                return lhs.summary.activeCount > rhs.summary.activeCount
            }
            if lhs.summary.totalCount != rhs.summary.totalCount {
                return lhs.summary.totalCount > rhs.summary.totalCount
            }
            return lhs.record.id.pid < rhs.record.id.pid
        }.prefix(limit)

        let anyActive = sorted.contains { $0.summary.activeCount > 0 }
        let items = sorted.map { entry -> RankedProcessItem in
            let s = entry.summary
            let formatted: String
            let secondary: String
            if s.activeCount > 0 {
                formatted = "\(s.activeCount) active"
                secondary = "\(s.totalCount) socket\(s.totalCount == 1 ? "" : "s") · PID \(entry.record.id.pid)"
            } else {
                formatted = "\(s.totalCount) open"
                secondary = "Listening / idle · PID \(entry.record.id.pid)"
            }
            return RankedProcessItem(
                id: entry.record.id,
                name: entry.record.name,
                iconPath: entry.record.iconPath,
                executablePath: entry.record.executablePath,
                primaryValue: Double(anyActive ? max(s.activeCount, 1) * 100 + s.totalCount : s.totalCount),
                formattedValue: formatted,
                secondaryText: secondary
            )
        }

        return ProcessRankingResult(
            kind: .network,
            title: title(for: .network),
            subtitle: subtitle(for: .network, usingFallback: true),
            items: items,
            emptyReason: items.isEmpty ? "No open IPv4/IPv6 sockets visible to the current user." : nil
        )
    }

    private static func rankGPU(records: [ProcessRecord], limit: Int) -> ProcessRankingResult {
        let withGPU = records.filter { ($0.gpuPercent ?? 0) > 0 }
        guard !withGPU.isEmpty else {
            return ProcessRankingResult(
                kind: .gpu,
                title: title(for: .gpu),
                subtitle: "Platform limitation",
                items: [],
                emptyReason: "macOS does not expose per-process GPU utilization through public APIs."
            )
        }

        let sorted = withGPU.sorted {
            let l = $0.gpuPercent ?? 0
            let r = $1.gpuPercent ?? 0
            return l != r ? l > r : $0.id.pid < $1.id.pid
        }.prefix(limit)

        let items = sorted.map { rec in
            let pct = rec.gpuPercent ?? 0
            return RankedProcessItem(
                id: rec.id,
                name: rec.name,
                iconPath: rec.iconPath,
                executablePath: rec.executablePath,
                primaryValue: pct,
                formattedValue: String(format: "%.1f%%", pct),
                secondaryText: "PID \(rec.id.pid)"
            )
        }
        return ProcessRankingResult(kind: .gpu, title: title(for: .gpu), items: items)
    }

    private static func rankBattery(
        records: [ProcessRecord],
        powerWatts: [ProcessID: Double],
        limit: Int
    ) -> ProcessRankingResult {
        struct EnergyEntry {
            var record: ProcessRecord
            var watts: Double
            var totalJoules: Double
        }

        let entries: [EnergyEntry] = records.compactMap { rec in
            let watts = powerWatts[rec.id] ?? 0
            let joules = Double(rec.energyNanojoules ?? 0) / 1_000_000_000.0
            guard watts > 0 || joules > 0 || rec.cpuPercent > 0 else { return nil }
            return EnergyEntry(record: rec, watts: watts, totalJoules: joules)
        }

        let anyLiveWatts = entries.contains { $0.watts >= 0.001 }
        let anyCumulativeEnergy = entries.contains { $0.totalJoules >= 0.01 }

        let sorted = entries.sorted { lhs, rhs in
            if anyLiveWatts, lhs.watts != rhs.watts {
                return lhs.watts > rhs.watts
            }
            if anyCumulativeEnergy, lhs.totalJoules != rhs.totalJoules {
                return lhs.totalJoules > rhs.totalJoules
            }
            if lhs.record.cpuPercent != rhs.record.cpuPercent {
                return lhs.record.cpuPercent > rhs.record.cpuPercent
            }
            return lhs.record.id.pid < rhs.record.id.pid
        }.prefix(limit)

        let items = sorted.map { entry -> RankedProcessItem in
            let formatted: String
            let secondary: String
            let primary: Double

            if anyLiveWatts {
                formatted = formatPowerWatts(entry.watts)
                secondary = "\(formatEnergyJoules(entry.totalJoules)) total · PID \(entry.record.id.pid)"
                primary = entry.watts
            } else if anyCumulativeEnergy {
                formatted = formatEnergyJoules(entry.totalJoules)
                secondary = String(format: "CPU %.1f%% · PID %d", entry.record.cpuPercent, entry.record.id.pid)
                primary = entry.totalJoules
            } else {
                formatted = String(format: "%.1f%% CPU", entry.record.cpuPercent)
                secondary = "PID \(entry.record.id.pid)"
                primary = entry.record.cpuPercent
            }

            return RankedProcessItem(
                id: entry.record.id,
                name: entry.record.name,
                iconPath: entry.record.iconPath,
                executablePath: entry.record.executablePath,
                primaryValue: max(0, primary),
                formattedValue: formatted,
                secondaryText: secondary
            )
        }

        return ProcessRankingResult(
            kind: .battery,
            title: title(for: .battery),
            subtitle: subtitle(for: .battery, usingFallback: !anyLiveWatts),
            items: items,
            emptyReason: items.isEmpty ? "No process energy activity recorded yet." : nil
        )
    }

    public static func formatPowerWatts(_ watts: Double) -> String {
        guard watts.isFinite, watts > 0 else { return "0 mW" }
        if watts >= 1.0 {
            return String(format: "%.2f W", watts)
        }
        let mw = watts * 1000.0
        if mw >= 10 {
            return String(format: "%.0f mW", mw)
        }
        if mw >= 1 {
            return String(format: "%.1f mW", mw)
        }
        return "<1 mW"
    }

    public static func formatEnergyJoules(_ joules: Double) -> String {
        guard joules.isFinite, joules > 0 else { return "0 J" }
        let wh = joules / 3600.0
        if wh >= 1.0 {
            return String(format: "%.2f Wh", wh)
        }
        if joules >= 100 {
            return String(format: "%.0f J", joules)
        }
        return String(format: "%.1f J", joules)
    }

    private static func compactCount(_ count: UInt64) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
