//
//  BatteryInfo.swift
//  ProcexpModel — Shared battery and power-source telemetry contracts.
//

import Foundation

/// Detailed power and charging state for an internal Mac battery.
public enum BatteryPowerState: String, Codable, Sendable, Hashable, CaseIterable {
    /// Connected to external AC power and actively charging the battery.
    case charging
    /// Connected to external AC power and fully charged.
    case charged
    /// Connected to external AC power, not charging, and below full charge
    /// (e.g. macOS Optimized Battery Charging 80% hold or thermal pause).
    case pluggedNotCharging
    /// Running on battery power (unplugged / discharging).
    case discharging
    /// No internal battery present (e.g. Mac mini, Mac Studio, iMac, Mac Pro).
    case unavailable

    public var isPluggedIn: Bool {
        switch self {
        case .charging, .charged, .pluggedNotCharging:
            return true
        case .discharging, .unavailable:
            return false
        }
    }

    public var isChargingActive: Bool {
        self == .charging
    }

    public var shortStatusLabel: String {
        switch self {
        case .charging:
            return "Charging"
        case .charged:
            return "Charged (AC)"
        case .pluggedNotCharging:
            return "AC · Not Charging"
        case .discharging:
            return "On Battery"
        case .unavailable:
            return "No Battery"
        }
    }

    public var compactBadgeText: String {
        switch self {
        case .charging:
            return "Charging"
        case .charged:
            return "AC · Full"
        case .pluggedNotCharging:
            return "AC · Hold"
        case .discharging:
            return "Discharging"
        case .unavailable:
            return "No Battery"
        }
    }
}

/// Snapshot of system battery state, capacity health, and power telemetry.
public struct BatteryInfo: Sendable, Hashable, Equatable {
    public var isPresent: Bool
    /// Normalized charge percentage in `0...100`, or `.nan` when unavailable.
    public var chargePercent: Double
    public var powerState: BatteryPowerState
    public var isLowPowerMode: Bool
    /// Minutes until full (when `.charging`) or until empty (when `.discharging`).
    public var timeRemainingMinutes: Int?
    public var cycleCount: Int?
    /// Battery health percentage (`maxCapacityMAh / designCapacityMAh * 100`).
    public var healthPercent: Double?
    public var currentCapacityMAh: Int?
    public var maxCapacityMAh: Int?
    public var designCapacityMAh: Int?
    public var voltageMV: Int?
    /// Signed battery current in mA (positive = charging, negative = discharging).
    public var amperageMA: Int?
    /// Instantaneous battery charge/discharge power in Watts (`|V * I|`).
    public var batteryWatts: Double?
    /// Instantaneous total system load in Watts from `PowerTelemetryData` when available.
    public var systemLoadWatts: Double?
    /// Negotiated external AC power adapter rating in Watts when plugged in.
    public var adapterWatts: Int?
    public var temperatureCelsius: Double?

    public init(
        isPresent: Bool,
        chargePercent: Double,
        powerState: BatteryPowerState,
        isLowPowerMode: Bool = false,
        timeRemainingMinutes: Int? = nil,
        cycleCount: Int? = nil,
        healthPercent: Double? = nil,
        currentCapacityMAh: Int? = nil,
        maxCapacityMAh: Int? = nil,
        designCapacityMAh: Int? = nil,
        voltageMV: Int? = nil,
        amperageMA: Int? = nil,
        batteryWatts: Double? = nil,
        systemLoadWatts: Double? = nil,
        adapterWatts: Int? = nil,
        temperatureCelsius: Double? = nil
    ) {
        self.isPresent = isPresent
        self.chargePercent = chargePercent
        self.powerState = powerState
        self.isLowPowerMode = isLowPowerMode
        self.timeRemainingMinutes = timeRemainingMinutes
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.currentCapacityMAh = currentCapacityMAh
        self.maxCapacityMAh = maxCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.voltageMV = voltageMV
        self.amperageMA = amperageMA
        self.batteryWatts = batteryWatts
        self.systemLoadWatts = systemLoadWatts
        self.adapterWatts = adapterWatts
        self.temperatureCelsius = temperatureCelsius
    }

    public static let unavailable = BatteryInfo(
        isPresent: false,
        chargePercent: .nan,
        powerState: .unavailable
    )

    public var formattedTimeRemaining: String? {
        guard let minutes = timeRemainingMinutes, minutes > 0, minutes < 65_535 else {
            return nil
        }
        let hours = minutes / 60
        let mins = minutes % 60
        let duration = hours > 0
            ? String(format: "%dh %02dm", hours, mins)
            : "\(mins)m"
        switch powerState {
        case .charging:
            return "\(duration) to full"
        case .discharging:
            return "\(duration) remaining"
        default:
            return duration
        }
    }

    public var formattedPowerDetail: String? {
        switch powerState {
        case .charging:
            if let watts = batteryWatts, watts >= 0.1 {
                if let adapterWatts, adapterWatts > 0 {
                    return String(format: "+%.1f W (%dW AC)", watts, adapterWatts)
                }
                return String(format: "+%.1f W", watts)
            }
            if let adapterWatts, adapterWatts > 0 {
                return "\(adapterWatts)W Adapter"
            }
            return nil
        case .charged, .pluggedNotCharging:
            var parts: [String] = []
            if let load = systemLoadWatts, load >= 0.1 {
                parts.append(String(format: "%.1f W load", load))
            }
            if let adapterWatts, adapterWatts > 0 {
                parts.append("\(adapterWatts)W AC")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .discharging:
            if let watts = batteryWatts, watts >= 0.1 {
                return String(format: "%.1f W", watts)
            }
            if let load = systemLoadWatts, load >= 0.1 {
                return String(format: "%.1f W", load)
            }
            return nil
        case .unavailable:
            return nil
        }
    }

    public var statusSummary: String {
        guard isPresent, chargePercent.isFinite else { return "Battery: Unavailable" }
        var parts = [powerState.shortStatusLabel]
        if isLowPowerMode {
            parts.append("Low Power Mode")
        }
        if let time = formattedTimeRemaining {
            parts.append(time)
        }
        if let power = formattedPowerDetail {
            parts.append(power)
        }
        return String(format: "Battery: %.0f%% (%@)", chargePercent, parts.joined(separator: " · "))
    }
}

public protocol BatteryStatsProviding: Sendable {
    var hasInternalBattery: Bool { get }
    func batteryInfo() async -> BatteryInfo
}
