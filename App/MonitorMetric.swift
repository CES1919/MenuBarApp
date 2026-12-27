//
//  MonitorMetric.swift
//  Metric definitions, formatting, and display styles for the standalone
//  MenuBarApp menu-bar agent.
//

import AppKit
import Foundation
import ProcexpModel

enum MonitorGraphUnit: Sendable, Equatable {
    case percent
    case bytes
    case bytesPerSecond
    case watts

    func format(_ value: Double) -> String {
        guard value.isFinite else { return "Unavailable" }
        switch self {
        case .percent:
            return String(format: "%.1f%%", value)
        case .bytes, .bytesPerSecond:
            let bytes = UInt64(Swift.max(value, 0))
            let formatted = bytes == 0 ? "0 B" : ByteFormat.bytes(bytes)
            return self == .bytesPerSecond ? formatted + "/s" : formatted
        case .watts:
            return ProcessRanker.formatPowerWatts(Swift.max(value, 0))
        }
    }
}

struct MonitorTopConsumer: Sendable, Equatable {
    var name: String
    var value: Double

    static let none = MonitorTopConsumer(name: "—", value: 0)

    var isValid: Bool { value > 0 && name != "—" }
}

enum MonitorMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, swap, io, disk, network, gpu, battery

    static let summaryMetrics: [MonitorMetric] = [.cpu, .memory, .gpu, .disk, .network, .swap]
    static let defaultEnabledMetrics: [MonitorMetric] = [.cpu, .memory]

    static func defaultMetrics(hasBattery: Bool) -> [MonitorMetric] {
        hasBattery ? [.cpu, .memory, .battery] : defaultEnabledMetrics
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "Physical Memory"
        case .swap: return "Swap"
        case .io: return "I/O"
        case .disk: return "Disk"
        case .network: return "Network"
        case .gpu: return "GPU"
        case .battery: return "Battery"
        }
    }

    var panelTitle: String {
        switch self {
        case .cpu: return "CPU Usage (Total)"
        case .memory: return "Physical Memory Used (%)"
        case .swap: return "Swap Used"
        case .io: return "Combined I/O Rate"
        case .disk: return "Disk I/O Rate"
        case .network: return "Network"
        case .gpu: return "GPU Usage"
        case .battery: return "Battery Level"
        }
    }

    func panelTitle(batteryInfo: BatteryInfo) -> String {
        guard self == .battery, batteryInfo.isPresent else { return panelTitle }
        return "Battery · \(batteryInfo.powerState.shortStatusLabel)"
    }

    var shortLabel: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "MEM"
        case .swap: return "SWP"
        case .io: return "I/O"
        case .disk: return "DSK"
        case .network: return "NET"
        case .gpu: return "GPU"
        case .battery: return "BAT"
        }
    }

    var rankingKind: ProcessRankingKind {
        switch self {
        case .cpu: return .cpu
        case .memory: return .memory
        case .swap: return .swap
        case .io: return .io
        case .disk: return .disk
        case .network: return .network
        case .gpu: return .gpu
        case .battery: return .battery
        }
    }

    var unit: MonitorGraphUnit {
        switch self {
        case .cpu, .memory, .gpu, .battery: return .percent
        case .swap: return .bytes
        case .io, .disk, .network: return .bytesPerSecond
        }
    }

    var consumerUnit: MonitorGraphUnit {
        switch self {
        case .memory: return .bytes
        case .disk, .io, .network: return .bytesPerSecond
        case .battery: return .watts
        case .cpu, .swap, .gpu: return .percent
        }
    }

    var consumerLabel: String {
        switch self {
        case .memory: return "Largest Physical Footprint"
        case .disk, .io: return "Top Disk I/O"
        case .battery: return "Top Power"
        default: return "Top"
        }
    }

    var isPercentage: Bool { unit == .percent }

    var color: RGBA {
        switch self {
        case .cpu: return RGBA(0, 200, 0)
        case .memory: return RGBA(230, 90, 90)
        case .swap: return RGBA(255, 180, 0)
        case .io: return RGBA(0, 180, 220)
        case .disk: return RGBA(0, 160, 255)
        case .network: return RGBA(255, 100, 200)
        case .gpu: return RGBA(150, 110, 255)
        case .battery: return RGBA(50, 215, 135)
        }
    }

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(color.r),
            green: CGFloat(color.g),
            blue: CGFloat(color.b),
            alpha: CGFloat(color.a)
        )
    }

    @MainActor func values(in model: MonitorModel) -> [Double] {
        switch self {
        case .cpu: return model.cpuHistory.values
        case .memory: return model.memoryHistory.values
        case .swap: return model.swapHistory.values
        case .io: return model.ioHistory.values
        case .disk: return model.diskHistory.values
        case .network: return model.networkHistory.values
        case .gpu: return model.gpuHistory.values
        case .battery: return model.batteryHistory.values
        }
    }

    @MainActor func recentValues(in model: MonitorModel, limit: Int) -> [Double] {
        switch self {
        case .cpu: return model.cpuHistory.suffix(limit)
        case .memory: return model.memoryHistory.suffix(limit)
        case .swap: return model.swapHistory.suffix(limit)
        case .io: return model.ioHistory.suffix(limit)
        case .disk: return model.diskHistory.suffix(limit)
        case .network: return model.networkHistory.suffix(limit)
        case .gpu: return model.gpuHistory.suffix(limit)
        case .battery: return model.batteryHistory.suffix(limit)
        }
    }

    @MainActor func topConsumers(in model: MonitorModel) -> [MonitorTopConsumer] {
        switch self {
        case .cpu: return model.cpuTopHistory.values
        case .memory: return model.memoryTopHistory.values
        case .io, .disk: return model.ioTopHistory.values
        case .network: return model.networkTopHistory.values
        case .gpu: return model.gpuTopHistory.values
        case .battery: return model.batteryTopHistory.values
        case .swap: return []
        }
    }

    @MainActor func latestValue(in model: MonitorModel) -> Double? {
        switch self {
        case .cpu: return model.cpuHistory.latest
        case .memory: return model.memoryHistory.latest
        case .swap: return model.swapHistory.latest
        case .io: return model.ioHistory.latest
        case .disk: return model.diskHistory.latest
        case .network: return model.networkHistory.latest
        case .gpu: return model.gpuHistory.latest
        case .battery:
            if model.batteryInfo.isPresent, model.batteryInfo.chargePercent.isFinite {
                return model.batteryInfo.chargePercent
            }
            return model.batteryHistory.latest
        }
    }

    func maximum(for values: [Double]) -> Double {
        if isPercentage { return 100 }
        let peak = values.filter(\.isFinite).max() ?? 0
        return peak > 0 ? max(1, peak * 1.15) : 1
    }

    func readout(_ value: Double?, batteryInfo: BatteryInfo? = nil) -> String {
        if self == .battery, let batteryInfo, batteryInfo.isPresent, batteryInfo.chargePercent.isFinite {
            return batteryInfo.statusSummary
        }
        guard let value, value.isFinite else { return "\(title): Unavailable" }
        return "\(title): \(unit.format(value))"
    }

    func compactReadout(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        switch unit {
        case .percent:
            return String(format: "%.0f%%", max(0, value))
        case .bytes, .bytesPerSecond:
            let formatted = Self.compactBytes(max(0, value))
            return unit == .bytesPerSecond ? "\(formatted)/s" : formatted
        case .watts:
            return ProcessRanker.formatPowerWatts(max(0, value))
        }
    }

    static let loadLevelHysteresis: Double = 3.0

    /// Returns the status load level for percentage metrics (CPU / Memory / GPU / Battery),
    /// applying hysteresis when `previous` is supplied so values oscillating near
    /// a threshold do not flicker rapidly between colors.
    /// Battery uses inverted polarity (high charge = normal green, low charge = critical red).
    /// Non-percentage metrics return `nil` so they stay neutral.
    func loadLevel(for value: Double?, previous: MonitorLoadLevel? = nil) -> MonitorLoadLevel? {
        guard isPercentage else { return nil }
        guard let value, value.isFinite else { return .unavailable }
        let clamped = max(0, min(100, value))

        if self == .battery {
            return Self.batteryLoadLevel(for: clamped, previous: previous)
        }

        let thresholds: (moderate: Double, high: Double, critical: Double)
        switch self {
        case .memory:
            thresholds = (65, 80, 90)
        case .cpu, .gpu:
            thresholds = (40, 70, 85)
        default:
            return nil
        }

        let raw: MonitorLoadLevel
        if clamped >= thresholds.critical {
            raw = .critical
        } else if clamped >= thresholds.high {
            raw = .high
        } else if clamped >= thresholds.moderate {
            raw = .moderate
        } else {
            raw = .normal
        }

        guard let previous, previous != .unavailable else { return raw }
        // Escalate immediately on threshold crossing.
        if raw.rank >= previous.rank { return raw }

        // De-escalate only once below (threshold - hysteresis), supporting multi-step drops.
        let h = Self.loadLevelHysteresis
        if previous == .critical, clamped >= thresholds.critical - h {
            return .critical
        }
        if previous.rank >= MonitorLoadLevel.high.rank, clamped >= thresholds.high - h {
            return .high
        }
        if previous.rank >= MonitorLoadLevel.moderate.rank, clamped >= thresholds.moderate - h {
            return .moderate
        }
        return .normal
    }

    private static func batteryLoadLevel(
        for clamped: Double,
        previous: MonitorLoadLevel?
    ) -> MonitorLoadLevel {
        // Low charge is critical; high charge is normal.
        let thresholds = (criticalBelow: 15.0, highBelow: 25.0, moderateBelow: 50.0)
        let raw: MonitorLoadLevel
        if clamped < thresholds.criticalBelow {
            raw = .critical
        } else if clamped < thresholds.highBelow {
            raw = .high
        } else if clamped < thresholds.moderateBelow {
            raw = .moderate
        } else {
            raw = .normal
        }

        guard let previous, previous != .unavailable else { return raw }
        // Escalate immediately when charge drops into a worse band.
        if raw.rank >= previous.rank { return raw }

        // Recover toward green only once charge rises past (threshold + hysteresis).
        let h = loadLevelHysteresis
        if previous == .critical, clamped < thresholds.criticalBelow + h {
            return .critical
        }
        if previous.rank >= MonitorLoadLevel.high.rank, clamped < thresholds.highBelow + h {
            return .high
        }
        if previous.rank >= MonitorLoadLevel.moderate.rank, clamped < thresholds.moderateBelow + h {
            return .moderate
        }
        return .normal
    }

    func valueColor(
        for value: Double?,
        loadLevel overrideLevel: MonitorLoadLevel? = nil,
        colorize: Bool = true,
        appearance: NSAppearance? = nil
    ) -> NSColor {
        guard let value, value.isFinite else { return .secondaryLabelColor }
        guard colorize, let level = overrideLevel ?? loadLevel(for: value) else { return .labelColor }
        let resolvedAppearance = appearance ?? NSAppearance.currentDrawing()
        let isDark = resolvedAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        switch level {
        case .unavailable:
            return .secondaryLabelColor
        case .normal:
            return isDark
                ? NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : NSColor(srgbRed: 27 / 255, green: 127 / 255, blue: 55 / 255, alpha: 1)
        case .moderate:
            return isDark
                ? NSColor(srgbRed: 255 / 255, green: 214 / 255, blue: 10 / 255, alpha: 1)
                : NSColor(srgbRed: 181 / 255, green: 110 / 255, blue: 0 / 255, alpha: 1)
        case .high:
            return isDark
                ? NSColor(srgbRed: 255 / 255, green: 159 / 255, blue: 10 / 255, alpha: 1)
                : NSColor(srgbRed: 217 / 255, green: 88 / 255, blue: 0 / 255, alpha: 1)
        case .critical:
            return isDark
                ? NSColor(srgbRed: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)
                : NSColor(srgbRed: 215 / 255, green: 0 / 255, blue: 21 / 255, alpha: 1)
        }
    }

    private static func compactBytes(_ bytes: Double) -> String {
        let units = ["B", "K", "M", "G", "T", "P"]
        var value = bytes
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 {
            return "\(Int(value.rounded()))B"
        }
        if value >= 100 {
            return String(format: "%.0f%@", value, units[index])
        }
        return String(format: "%.1f%@", value, units[index])
    }
}

enum MonitorLoadLevel: Equatable, Sendable {
    case normal
    case moderate
    case high
    case critical
    case unavailable

    var rank: Int {
        switch self {
        case .unavailable: return -1
        case .normal: return 0
        case .moderate: return 1
        case .high: return 2
        case .critical: return 3
        }
    }
}

enum MonitorDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case graphAndValue
    case graphOnly
    case valueOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graphAndValue: return "Graph & Value"
        case .graphOnly: return "Graph Only"
        case .valueOnly: return "Value Only"
        }
    }
}
