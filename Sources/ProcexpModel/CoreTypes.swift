//
//  CoreTypes.swift
//  ProcexpModel — Core process identity and snapshot record types.
//

import Foundation

/// Stable identity for a process across refreshes (`(pid, startTime)`).
public struct ProcessID: Hashable, Sendable, Codable {
    public let pid: Int32
    public let startTime: UInt64

    public init(pid: Int32, startTime: UInt64) {
        self.pid = pid
        self.startTime = startTime
    }
}

extension ProcessID: CustomStringConvertible {
    public var description: String { "pid \(pid)@\(startTime)" }
}

public enum ImageType: String, Sendable, Codable {
    case appBundle
    case cli
    case daemon
    case xpc
    case unknown
}

public struct ProcessFlags: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let ownProcess      = ProcessFlags(rawValue: 1 << 0)
    public static let service         = ProcessFlags(rawValue: 1 << 1)
    public static let suspended       = ProcessFlags(rawValue: 1 << 2)
    public static let sandboxed       = ProcessFlags(rawValue: 1 << 3)
    public static let platformBinary  = ProcessFlags(rawValue: 1 << 4)
    public static let limitedTaskInfo = ProcessFlags(rawValue: 1 << 8)
}

/// One process sampled at one instant. Immutable snapshot element.
public struct ProcessRecord: Identifiable, Sendable, Hashable {
    public var id: ProcessID
    public var parent: ProcessID?
    public var name: String
    public var executablePath: String?
    public var bundleIdentifier: String?
    public var iconPath: String?
    public var imageType: ImageType

    // Ownership
    public var uid: UInt32
    public var userName: String?

    // Descriptive
    public var displayDescription: String?
    public var companyName: String?
    public var version: String?

    // CPU
    /// Instantaneous CPU usage (`100.0 == 1 core`, matching Activity Monitor).
    public var cpuPercent: Double
    /// Cumulative user+system CPU time in nanoseconds.
    public var cpuTime: UInt64
    public var threadCount: Int

    // Memory (bytes)
    public var residentSize: UInt64
    public var virtualSize: UInt64
    public var physFootprint: UInt64?
    public var pageIns: UInt64?

    // Disk I/O (cumulative bytes)
    public var diskBytesRead: UInt64?
    public var diskBytesWritten: UInt64?

    // Energy (cumulative nanojoules from RUSAGE_INFO_V6 when available)
    public var energyNanojoules: UInt64?

    // File descriptors
    public var fileDescriptorCount: Int?

    public var nice: Int32
    public var priority: Int32
    public var flags: ProcessFlags

    // Optional enrichment fields
    public var networkBytesPerSec: UInt64?
    public var gpuPercent: Double?
    public var startTimeDate: Date

    public init(
        id: ProcessID,
        parent: ProcessID? = nil,
        name: String,
        executablePath: String? = nil,
        bundleIdentifier: String? = nil,
        iconPath: String? = nil,
        imageType: ImageType = .unknown,
        uid: UInt32 = 0,
        userName: String? = nil,
        displayDescription: String? = nil,
        companyName: String? = nil,
        version: String? = nil,
        cpuPercent: Double = 0,
        cpuTime: UInt64 = 0,
        threadCount: Int = 0,
        residentSize: UInt64 = 0,
        virtualSize: UInt64 = 0,
        physFootprint: UInt64? = nil,
        pageIns: UInt64? = nil,
        diskBytesRead: UInt64? = nil,
        diskBytesWritten: UInt64? = nil,
        energyNanojoules: UInt64? = nil,
        fileDescriptorCount: Int? = nil,
        nice: Int32 = 0,
        priority: Int32 = 0,
        flags: ProcessFlags = [],
        networkBytesPerSec: UInt64? = nil,
        gpuPercent: Double? = nil,
        startTimeDate: Date = .distantPast
    ) {
        self.id = id
        self.parent = parent
        self.name = name
        self.executablePath = executablePath
        self.bundleIdentifier = bundleIdentifier
        self.iconPath = iconPath
        self.imageType = imageType
        self.uid = uid
        self.userName = userName
        self.displayDescription = displayDescription
        self.companyName = companyName
        self.version = version
        self.cpuPercent = cpuPercent
        self.cpuTime = cpuTime
        self.threadCount = threadCount
        self.residentSize = residentSize
        self.virtualSize = virtualSize
        self.physFootprint = physFootprint
        self.pageIns = pageIns
        self.diskBytesRead = diskBytesRead
        self.diskBytesWritten = diskBytesWritten
        self.energyNanojoules = energyNanojoules
        self.fileDescriptorCount = fileDescriptorCount
        self.nice = nice
        self.priority = priority
        self.flags = flags
        self.networkBytesPerSec = networkBytesPerSec
        self.gpuPercent = gpuPercent
        self.startTimeDate = startTimeDate
    }
}
