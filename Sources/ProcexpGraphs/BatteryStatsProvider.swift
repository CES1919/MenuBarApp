//
//  BatteryStatsProvider.swift
//  ProcexpGraphs — System battery state, health, and power telemetry via
//  IOPowerSources and IORegistry (AppleSmartBattery), plus zero-latency RunLoop
//  power-source change notifications.
//

import Foundation
import IOKit
import IOKit.ps
import ProcexpModel

public final class BatteryStatsProvider: BatteryStatsProviding, Sendable {
    public init() {}

    public var hasInternalBattery: Bool {
        Self.checkHasInternalBattery()
    }

    public func batteryInfo() async -> BatteryInfo {
        Self.readCurrentBatteryInfo()
    }

    public static func checkHasInternalBattery() -> Bool {
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = desc[kIOPSTypeKey as String] as? String
                let present = (desc[kIOPSIsPresentKey as String] as? Bool)
                    ?? ((desc[kIOPSIsPresentKey as String] as? NSNumber)?.boolValue ?? true)
                if present && (type == nil || type == (kIOPSInternalBatteryType as String)) {
                    return true
                }
            }
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            IOObjectRelease(service)
            return true
        }
        return false
    }

    public static func readCurrentBatteryInfo() -> BatteryInfo {
        let iops = readPowerSourceSnapshot()
        let smart = readSmartBatteryRegistry()

        let isPresent = iops?.isPresent ?? smart?.isInstalled ?? false
        guard isPresent else { return .unavailable }

        let chargePercent: Double
        if let pct = iops?.chargePercent, pct.isFinite {
            chargePercent = min(max(pct, 0), 100)
        } else if let pct = smart?.chargePercent, pct.isFinite {
            chargePercent = min(max(pct, 0), 100)
        } else {
            return .unavailable
        }

        let isACPowered = iops?.isACPowered ?? smart?.externalConnected ?? false
        let isCharging = iops?.isCharging ?? smart?.isCharging ?? false
        let isCharged = iops?.isCharged ?? smart?.fullyCharged ?? (isACPowered && !isCharging && chargePercent >= 99.5)

        let powerState: BatteryPowerState
        if isACPowered {
            if isCharging {
                powerState = .charging
            } else if isCharged || chargePercent >= 99.5 {
                powerState = .charged
            } else {
                powerState = .pluggedNotCharging
            }
        } else {
            powerState = .discharging
        }

        let timeMinutes: Int?
        switch powerState {
        case .charging:
            timeMinutes = validTimeMinutes(iops?.timeToFullMinutes ?? smart?.avgTimeToFullMinutes)
        case .discharging:
            timeMinutes = validTimeMinutes(iops?.timeToEmptyMinutes ?? smart?.avgTimeToEmptyMinutes)
        default:
            timeMinutes = nil
        }

        let lowPowerMode = iops?.lowPowerMode ?? ProcessInfo.processInfo.isLowPowerModeEnabled

        let healthPercent: Double?
        if let maxMAh = smart?.maxCapacityMAh, let designMAh = smart?.designCapacityMAh,
           maxMAh > 0, designMAh > 0 {
            healthPercent = min(100.0, Double(maxMAh) / Double(designMAh) * 100.0)
        } else {
            healthPercent = nil
        }

        let batteryWatts: Double?
        if let mv = smart?.voltageMV, let ma = smart?.amperageMA, mv > 0, ma != 0 {
            batteryWatts = abs(Double(mv) * Double(ma)) / 1_000_000.0
        } else {
            batteryWatts = nil
        }

        let adapterWatts = isACPowered ? smart?.adapterWatts : nil

        return BatteryInfo(
            isPresent: true,
            chargePercent: chargePercent,
            powerState: powerState,
            isLowPowerMode: lowPowerMode,
            timeRemainingMinutes: timeMinutes,
            cycleCount: smart?.cycleCount,
            healthPercent: healthPercent,
            currentCapacityMAh: smart?.currentCapacityMAh,
            maxCapacityMAh: smart?.maxCapacityMAh,
            designCapacityMAh: smart?.designCapacityMAh,
            voltageMV: smart?.voltageMV,
            amperageMA: smart?.amperageMA,
            batteryWatts: batteryWatts,
            systemLoadWatts: smart?.systemLoadWatts,
            adapterWatts: adapterWatts,
            temperatureCelsius: smart?.temperatureCelsius
        )
    }

    // MARK: - IOPowerSources

    private struct PowerSourceSnapshot {
        var isPresent: Bool
        var chargePercent: Double?
        var isACPowered: Bool
        var isCharging: Bool
        var isCharged: Bool
        var lowPowerMode: Bool?
        var timeToEmptyMinutes: Int?
        var timeToFullMinutes: Int?
    }

    private static func readPowerSourceSnapshot() -> PowerSourceSnapshot? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let type = desc[kIOPSTypeKey as String] as? String
            if let type, type != (kIOPSInternalBatteryType as String) {
                continue
            }
            let isPresent = boolValue(desc[kIOPSIsPresentKey as String]) ?? true
            guard isPresent else {
                return PowerSourceSnapshot(
                    isPresent: false,
                    chargePercent: nil,
                    isACPowered: false,
                    isCharging: false,
                    isCharged: false
                )
            }

            let cur = intValue(desc[kIOPSCurrentCapacityKey as String])
            let max = intValue(desc[kIOPSMaxCapacityKey as String])
            let percent: Double?
            if let cur, let max, max > 0 {
                percent = Double(cur) / Double(max) * 100.0
            } else {
                percent = nil
            }

            let stateStr = desc[kIOPSPowerSourceStateKey as String] as? String
            let isAC = stateStr == (kIOPSACPowerValue as String)
            let isCharging = boolValue(desc[kIOPSIsChargingKey as String]) ?? false
            let isCharged = boolValue(desc[kIOPSIsChargedKey as String]) ?? false
            let lpm = boolValue(desc["LPM Active"])
            let toEmpty = intValue(desc[kIOPSTimeToEmptyKey as String])
            let toFull = intValue(desc[kIOPSTimeToFullChargeKey as String])

            return PowerSourceSnapshot(
                isPresent: true,
                chargePercent: percent,
                isACPowered: isAC,
                isCharging: isCharging,
                isCharged: isCharged,
                lowPowerMode: lpm,
                timeToEmptyMinutes: toEmpty,
                timeToFullMinutes: toFull
            )
        }
        return nil
    }

    // MARK: - AppleSmartBattery IORegistry

    private struct SmartBatterySnapshot {
        var isInstalled: Bool
        var chargePercent: Double?
        var externalConnected: Bool?
        var isCharging: Bool?
        var fullyCharged: Bool?
        var avgTimeToEmptyMinutes: Int?
        var avgTimeToFullMinutes: Int?
        var cycleCount: Int?
        var currentCapacityMAh: Int?
        var maxCapacityMAh: Int?
        var designCapacityMAh: Int?
        var voltageMV: Int?
        var amperageMA: Int?
        var adapterWatts: Int?
        var systemLoadWatts: Double?
        var temperatureCelsius: Double?
    }

    private static func readSmartBatteryRegistry() -> SmartBatterySnapshot? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let installed = boolValue(dict["BatteryInstalled"]) ?? true
        guard installed else {
            return SmartBatterySnapshot(isInstalled: false)
        }

        let batteryData = dict["BatteryData"] as? [String: Any]
        let adapterDetails = dict["AdapterDetails"] as? [String: Any]
        let powerTelemetry = dict["PowerTelemetryData"] as? [String: Any]

        let curCap = intValue(dict["CurrentCapacity"])
        let maxCap = intValue(dict["MaxCapacity"])
        let percent: Double?
        if let curCap, let maxCap, maxCap > 0 {
            percent = Double(curCap) / Double(maxCap) * 100.0
        } else {
            percent = nil
        }

        let rawCurrent = intValue(dict["AppleRawCurrentCapacity"])
            ?? intValue(batteryData?["AppleRawCurrentCapacity"])
            ?? intValue(batteryData?["RemainingCapacity"])
        let rawMax = intValue(dict["AppleRawMaxCapacity"])
            ?? intValue(batteryData?["AppleRawMaxCapacity"])
            ?? intValue(batteryData?["FullChargeCapacity"])
            ?? intValue(dict["NominalChargeCapacity"])
            ?? intValue(batteryData?["NominalChargeCapacity"])
        let design = intValue(dict["DesignCapacity"])
            ?? intValue(batteryData?["DesignCapacity"])

        let systemLoadWatts: Double?
        if let mw = signedInt64Value(powerTelemetry?["SystemLoad"]), mw > 0, mw < 500_000 {
            systemLoadWatts = Double(mw) / 1000.0
        } else {
            systemLoadWatts = nil
        }

        let amperage: Int?
        if let signed = signedInt64Value(dict["Amperage"]) ?? signedInt64Value(dict["InstantAmperage"]),
           abs(signed) < 50_000 {
            amperage = Int(signed)
        } else {
            amperage = nil
        }

        let tempC: Double?
        if let rawTemp = intValue(dict["Temperature"]), rawTemp >= 2500, rawTemp <= 3731 {
            // Smart Battery Data Spec reports temperature in 0.1 Kelvin.
            tempC = (Double(rawTemp) - 2731.5) / 10.0
        } else {
            tempC = nil
        }

        return SmartBatterySnapshot(
            isInstalled: true,
            chargePercent: percent,
            externalConnected: boolValue(dict["ExternalConnected"]),
            isCharging: boolValue(dict["IsCharging"]),
            fullyCharged: boolValue(dict["FullyCharged"]),
            avgTimeToEmptyMinutes: intValue(dict["AvgTimeToEmpty"]) ?? intValue(dict["TimeRemaining"]),
            avgTimeToFullMinutes: intValue(dict["AvgTimeToFull"]),
            cycleCount: intValue(dict["CycleCount"]),
            currentCapacityMAh: rawCurrent,
            maxCapacityMAh: rawMax,
            designCapacityMAh: design,
            voltageMV: intValue(dict["Voltage"]) ?? intValue(dict["AppleRawBatteryVoltage"]),
            amperageMA: amperage,
            adapterWatts: intValue(adapterDetails?["Watts"]),
            systemLoadWatts: systemLoadWatts,
            temperatureCelsius: tempC
        )
    }

    private static func validTimeMinutes(_ value: Int?) -> Int? {
        guard let value, value > 0, value < 65_535 else { return nil }
        return value
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    /// Safely decodes negative IORegistry 64-bit numbers stored as unsigned UInt64 CFNumbers.
    private static func signedInt64Value(_ raw: Any?) -> Int64? {
        guard let num = raw as? NSNumber else { return nil }
        if CFNumberIsFloatType(num) {
            return Int64(num.doubleValue)
        }
        // Check if value overflowed into unsigned 64-bit two's-complement space.
        let objCType = String(cString: num.objCType)
        if objCType == "Q" {
            return Int64(bitPattern: num.uint64Value)
        }
        return num.int64Value
    }
}

/// Observes `IOPSNotificationCreateRunLoopSource` on the main RunLoop so power
/// adapter plug/unplug and charging state changes update immediately without
/// waiting for the next polling interval.
@MainActor
public final class BatteryPowerNotificationObserver {
    private var runLoopSource: CFRunLoopSource?
    private let onChange: @MainActor () -> Void
    private var contextBox: UnsafeMutableRawPointer?

    private final class CallbackBox {
        let handler: @MainActor () -> Void
        init(handler: @escaping @MainActor () -> Void) {
            self.handler = handler
        }
    }

    public init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        start()
    }

    private func start() {
        let box = CallbackBox(handler: onChange)
        let retained = Unmanaged.passRetained(box).toOpaque()
        self.contextBox = retained

        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                box.handler()
            }
        }

        if let source = IOPSNotificationCreateRunLoopSource(callback, retained)?.takeRetainedValue() {
            self.runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else {
            Unmanaged<CallbackBox>.fromOpaque(retained).release()
            self.contextBox = nil
        }
    }

    public func invalidate() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let retained = contextBox {
            Unmanaged<CallbackBox>.fromOpaque(retained).release()
            contextBox = nil
        }
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let retained = contextBox {
            Unmanaged<CallbackBox>.fromOpaque(retained).release()
        }
    }
}
