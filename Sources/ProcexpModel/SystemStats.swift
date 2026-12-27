//
//  SystemStats.swift
//  ProcexpModel — W0 shared contracts
//
//  System-wide statistics and a fixed-capacity history ring for graphs.
//

import Foundation

public struct SystemStats: Sendable, Hashable {
    public enum Metric: String, Codable, Sendable, Hashable, CaseIterable {
        case cpu, memory, swap, disk, network, gpu
    }
    public var unavailableMetrics: Set<Metric>
    public var cpuTotalPercent: Double        // 0...100 (averaged across cores)
    public var perCoreCPUPercent: [Double]    // each 0...100
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var memoryWired: UInt64
    public var memoryCompressed: UInt64
    public var swapUsed: UInt64
    public var diskBytesPerSec: UInt64
    public var networkBytesPerSec: UInt64
    public var gpuPercent: Double?
    public var processCount: Int
    public var threadCount: Int
    public var handleCount: Int               // total open file descriptors

    public init(
        cpuTotalPercent: Double = 0,
        perCoreCPUPercent: [Double] = [],
        memoryUsed: UInt64 = 0,
        memoryTotal: UInt64 = 0,
        memoryWired: UInt64 = 0,
        memoryCompressed: UInt64 = 0,
        swapUsed: UInt64 = 0,
        diskBytesPerSec: UInt64 = 0,
        networkBytesPerSec: UInt64 = 0,
        gpuPercent: Double? = nil,
        processCount: Int = 0,
        threadCount: Int = 0,
        handleCount: Int = 0,
        unavailableMetrics: Set<Metric> = []
    ) {
        self.unavailableMetrics = unavailableMetrics
        self.cpuTotalPercent = cpuTotalPercent
        self.perCoreCPUPercent = perCoreCPUPercent
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.memoryWired = memoryWired
        self.memoryCompressed = memoryCompressed
        self.swapUsed = swapUsed
        self.diskBytesPerSec = diskBytesPerSec
        self.networkBytesPerSec = networkBytesPerSec
        self.gpuPercent = gpuPercent
        self.processCount = processCount
        self.threadCount = threadCount
        self.handleCount = handleCount
    }

    public static let zero = SystemStats(unavailableMetrics: Set(Metric.allCases))
}

/// Fixed-capacity ring buffer used to back the history graphs. Appending past
/// capacity overwrites the oldest slot in O(1) without shifting elements.
/// `values` returns oldest → newest.
public struct HistoryRing<Element: Sendable>: Sendable {
    private var storage: [Element] = []
    private var head: Int = 0
    public let capacity: Int

    public init(capacity: Int) {
        precondition(capacity > 0, "HistoryRing capacity must be positive")
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    public mutating func append(_ value: Element) {
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[head] = value
            head = (head + 1) % capacity
        }
    }

    /// Samples ordered oldest → newest.
    public var values: [Element] {
        guard head != 0, storage.count == capacity else { return storage }
        var ordered: [Element] = []
        ordered.reserveCapacity(capacity)
        ordered.append(contentsOf: storage[head..<capacity])
        ordered.append(contentsOf: storage[0..<head])
        return ordered
    }

    /// Returns up to the newest `maxCount` samples ordered oldest → newest
    /// without materializing the full ring.
    public func suffix(_ maxCount: Int) -> [Element] {
        let n = Swift.min(Swift.max(0, maxCount), storage.count)
        guard n > 0 else { return [] }
        if head == 0 || storage.count < capacity {
            return Array(storage.suffix(n))
        }
        var result: [Element] = []
        result.reserveCapacity(n)
        let start = (head + capacity - n) % capacity
        if start + n <= capacity {
            result.append(contentsOf: storage[start..<(start + n)])
        } else {
            let firstPart = capacity - start
            result.append(contentsOf: storage[start..<capacity])
            result.append(contentsOf: storage[0..<(n - firstPart)])
        }
        return result
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public var latest: Element? {
        guard !storage.isEmpty else { return nil }
        if storage.count < capacity {
            return storage.last
        }
        let lastIndex = (head + capacity - 1) % capacity
        return storage[lastIndex]
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }
}
