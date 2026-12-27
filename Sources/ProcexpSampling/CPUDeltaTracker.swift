//
//  CPUDeltaTracker.swift
//  ProcexpSampling — W1
//
//  Keeps the previous sample's cumulative CPU time per process so we can turn
//  monotonically-increasing CPU-time counters into an instantaneous percentage.
//  An `actor` guarantees the mutable state is accessed serially and stays
//  `Sendable`-safe across the async sampling loop.
//

import Foundation
import ProcexpModel

actor CPUDeltaTracker {
    /// Minimum interval (5 ms) required to compute a stable CPU delta; prevents
    /// back-to-back overlapping ticks from wiping the baseline with quantized noise.
    private static let minValidWallDeltaNanos: UInt64 = 5_000_000
    /// Maximum interval (30 s) before a baseline is considered stale (e.g. after
    /// the Popover was closed or sampling was paused), matching `ProcessRateTracker`.
    private static let maxValidWallDeltaNanos: UInt64 = 30_000_000_000

    /// Cumulative CPU time (user+system, nanoseconds) at the previous sample.
    private var previousCPU: [ProcessID: UInt64] = [:]
    /// Monotonic wall-clock (nanoseconds) at the previous sample.
    private var previousWallNanos: UInt64?
    /// Last computed percentages reused if a duplicate sample lands within `minValidWallDeltaNanos`.
    private var previousPercentages: [ProcessID: Double] = [:]

    /// Given the current cumulative CPU times and the current wall clock,
    /// return the per-process CPU percentage where `100.0 == one busy core`.
    /// The first call (or first call after a stale `>30s` gap) yields all-zero percentages.
    func percentages(
        current: [ProcessID: UInt64],
        wallNanos: UInt64
    ) -> [ProcessID: Double] {
        var result: [ProcessID: Double] = [:]
        result.reserveCapacity(current.count)

        if let prevWall = previousWallNanos, wallNanos >= prevWall {
            let wallDelta = wallNanos - prevWall
            if wallDelta < Self.minValidWallDeltaNanos {
                for id in current.keys {
                    result[id] = previousPercentages[id] ?? 0
                }
                return result
            }
            if wallDelta <= Self.maxValidWallDeltaNanos {
                let denom = Double(wallDelta)
                for (id, cpu) in current {
                    if let prev = previousCPU[id], cpu >= prev {
                        result[id] = Double(cpu - prev) / denom * 100.0
                    } else {
                        result[id] = 0
                    }
                }
                previousCPU = current
                previousWallNanos = wallNanos
                previousPercentages = result
                return result
            }
        }

        for id in current.keys {
            result[id] = 0
        }
        previousCPU = current
        previousWallNanos = wallNanos
        previousPercentages = [:]
        return result
    }

    /// Forget all accumulated state (e.g. when a fresh stream starts).
    func reset() {
        previousCPU.removeAll(keepingCapacity: true)
        previousPercentages.removeAll(keepingCapacity: true)
        previousWallNanos = nil
    }
}
