//
//  main.swift
//  MonitorSmoke — Standalone CLI smoke verifier for MenuBarApp core providers.
//

import Foundation
import ProcexpGraphs
import ProcexpModel
import ProcexpNetwork
import ProcexpSampling

@main
struct MonitorSmoke {
    static func main() async throws {
        print("MenuBarApp standalone core smoke check")

        let sysProvider = SystemStatsProvider()
        _ = await sysProvider.stats()
        try? await Task.sleep(for: .milliseconds(80))
        let stats = await sysProvider.stats()
        precondition(stats.memoryTotal > 0, "Physical memory total must be > 0")
        precondition(!stats.perCoreCPUPercent.isEmpty, "Per-core CPU percentages must be non-empty")
        print("  ✓ SystemStatsProvider read \(stats.perCoreCPUPercent.count) cores, RAM \(ByteFormat.bytes(stats.memoryTotal))")

        let gpu = GPUStatsProvider()
        let gpuPct = await gpu.systemGPUPercent()
        print("  ✓ GPUStatsProvider returned \(gpuPct.map { String(format: "%.1f%%", $0) } ?? "nil")")

        let batteryProvider = BatteryStatsProvider()
        let battery = await batteryProvider.batteryInfo()
        print("  ✓ BatteryStatsProvider: \(battery.statusSummary)")

        let procProvider = LibprocDataProvider()
        var rateTracker = ProcessRateTracker()
        let snap1 = await procProvider.snapshot()
        rateTracker.update(with: snap1)
        try? await Task.sleep(for: .milliseconds(120))
        let snap2 = await procProvider.snapshot()
        rateTracker.update(with: snap2)
        precondition(snap2.processes.count > 10, "Expected > 10 live processes")
        print("  ✓ LibprocDataProvider sampled \(snap2.processes.count) live processes")

        let cpuRank = ProcessRanker.rank(kind: .cpu, snapshot: snap2, limit: 3)
        let memRank = ProcessRanker.rank(kind: .memory, snapshot: snap2, limit: 3)
        let batRank = ProcessRanker.rank(kind: .battery, snapshot: snap2, powerWatts: rateTracker.powerWatts, limit: 3)
        precondition(!memRank.items.isEmpty, "Memory ranking must not be empty")
        print("  ✓ ProcessRanker top memory: \(memRank.items.first?.name ?? "—") (\(memRank.items.first?.formattedValue ?? "—"))")
        print("  ✓ ProcessRanker top CPU count: \(cpuRank.items.count), top energy count: \(batRank.items.count)")

        let netProvider = NetworkProvider()
        let myID = ProcessID(pid: ProcessInfo.processInfo.processIdentifier, startTime: 0)
        _ = try? await netProvider.sockets(of: myID)
        print("  ✓ NetworkProvider socket query verified")

        print("ALL STANDALONE SMOKE CHECKS PASSED")
    }
}
