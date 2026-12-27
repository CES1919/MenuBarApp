//
//  LibprocDataProvider.swift
//  ProcexpSampling — Unprivileged process enumeration and delta CPU/rusage
//  sampling backed by macOS `libproc` and `sysctl`.
//

import Darwin
import Foundation
import ProcexpModel

public final class LibprocDataProvider: ProcessDataProviding, Sendable {
    private let cpuTracker = CPUDeltaTracker()
    private let coordinator = SnapshotCoordinator()
    private let memoryTotal: UInt64
    private let includeFileDescriptorCounts: Bool
    private let resolveBundleMetadata: Bool

    public init(
        includeFileDescriptorCounts: Bool = false,
        resolveBundleMetadata: Bool = false
    ) {
        self.memoryTotal = Libproc.physicalMemory()
        self.includeFileDescriptorCounts = includeFileDescriptorCounts
        self.resolveBundleMetadata = resolveBundleMetadata
    }

    public var capabilities: ProviderCapabilities {
        [.accurateCPU]
    }

    public func snapshots(interval: TimeInterval) -> AsyncStream<ProcessSnapshot> {
        let tracker = cpuTracker
        let coordinator = self.coordinator
        let memoryTotal = self.memoryTotal
        let includeFDs = self.includeFileDescriptorCounts
        let resolveMeta = self.resolveBundleMetadata
        return AsyncStream { continuation in
            let task = Task {
                await tracker.reset()
                continuation.yield(
                    await coordinator.snapshot(
                        interval: interval,
                        tracker: tracker,
                        memoryTotal: memoryTotal,
                        includeFileDescriptorCounts: includeFDs,
                        resolveBundleMetadata: resolveMeta
                    )
                )
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    if Task.isCancelled { break }
                    continuation.yield(
                        await coordinator.snapshot(
                            interval: interval,
                            tracker: tracker,
                            memoryTotal: memoryTotal,
                            includeFileDescriptorCounts: includeFDs,
                            resolveBundleMetadata: resolveMeta
                        )
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func snapshot() async -> ProcessSnapshot {
        await coordinator.snapshot(
            interval: 0,
            tracker: cpuTracker,
            memoryTotal: memoryTotal,
            includeFileDescriptorCounts: includeFileDescriptorCounts,
            resolveBundleMetadata: resolveBundleMetadata
        )
    }

    fileprivate struct PathCacheEntry: Sendable {
        var name: String
        var comm: String
        var path: String
    }

    private struct BuiltRecord {
        var record: ProcessRecord
        var ppid: pid_t
        var pathCacheEntry: PathCacheEntry?
    }

    fileprivate static func sample(
        interval: TimeInterval,
        tracker: CPUDeltaTracker,
        memoryTotal: UInt64,
        includeFileDescriptorCounts: Bool,
        resolveBundleMetadata: Bool,
        previousPaths: [ProcessID: PathCacheEntry]
    ) async -> (snapshot: ProcessSnapshot, nextPaths: [ProcessID: PathCacheEntry]) {
        let myUID = getuid()
        let pids = Libproc.allPIDs()

        var records: [ProcessID: ProcessRecord] = [:]
        var pidToID: [pid_t: ProcessID] = [:]
        var ppids: [ProcessID: pid_t] = [:]
        var cpuTimes: [ProcessID: UInt64] = [:]
        var nextPaths: [ProcessID: PathCacheEntry] = [:]

        records.reserveCapacity(pids.count)
        pidToID.reserveCapacity(pids.count)
        nextPaths.reserveCapacity(pids.count)

        var totalThreads = 0
        var totalFDs = 0

        for pid in pids {
            guard let built = buildRecord(
                pid: pid,
                myUID: myUID,
                includeFileDescriptorCounts: includeFileDescriptorCounts,
                resolveBundleMetadata: resolveBundleMetadata,
                previousPaths: previousPaths
            ) else { continue }
            let id = built.record.id
            records[id] = built.record
            pidToID[pid] = id
            ppids[id] = built.ppid
            cpuTimes[id] = built.record.cpuTime
            if let entry = built.pathCacheEntry {
                nextPaths[id] = entry
            }
            totalThreads += built.record.threadCount
            totalFDs += built.record.fileDescriptorCount ?? 0
        }

        for (id, ppid) in ppids {
            if ppid != 0, let parentID = pidToID[ppid], parentID != id {
                records[id]?.parent = parentID
            }
        }

        let percentages = await tracker.percentages(
            current: cpuTimes,
            wallNanos: Libproc.nowNanos()
        )
        for (id, pct) in percentages {
            records[id]?.cpuPercent = pct
        }

        let (roots, children) = ProcessTreeBuilder.build(from: records)

        let system = SystemStats(
            cpuTotalPercent: 0,
            perCoreCPUPercent: [],
            memoryUsed: 0,
            memoryTotal: memoryTotal,
            memoryWired: 0,
            memoryCompressed: 0,
            swapUsed: 0,
            diskBytesPerSec: 0,
            networkBytesPerSec: 0,
            gpuPercent: nil,
            processCount: records.count,
            threadCount: totalThreads,
            handleCount: totalFDs
        )

        let snapshot = ProcessSnapshot(
            timestamp: Date(),
            interval: interval,
            processes: records,
            roots: roots,
            children: children,
            system: system
        )
        return (snapshot, nextPaths)
    }

    private static func buildRecord(
        pid: pid_t,
        myUID: uid_t,
        includeFileDescriptorCounts: Bool,
        resolveBundleMetadata: Bool,
        previousPaths: [ProcessID: PathCacheEntry]
    ) -> BuiltRecord? {
        guard let bsd = Libproc.bsdInfo(pid) else {
            return buildShortRecord(
                pid: pid,
                myUID: myUID,
                includeFileDescriptorCounts: includeFileDescriptorCounts,
                resolveBundleMetadata: resolveBundleMetadata
            )
        }

        let startSeconds = bsd.pbi_start_tvsec
        let procID = ProcessID(pid: pid, startTime: startSeconds)
        let startDate = Date(
            timeIntervalSince1970: Double(startSeconds) + Double(bsd.pbi_start_tvusec) / 1_000_000
        )

        let uid = bsd.pbi_uid
        let ppid = pid_t(bitPattern: bsd.pbi_ppid)

        let bsdName = Libproc.fixedChars(bsd.pbi_name)
        let bsdComm = Libproc.fixedChars(bsd.pbi_comm)

        let path: String?
        if startSeconds > 0,
           let cached = previousPaths[procID],
           cached.name == bsdName,
           cached.comm == bsdComm {
            path = cached.path
        } else {
            path = Libproc.path(pid)
        }

        // `proc_name(pid)` in Darwin's libproc re-issues `PROC_PIDTBSDINFO` just to read
        // `pbi_name` / `pbi_comm`, which we already hold in `bsd`.
        var name = bsdName
        if name.isEmpty { name = bsdComm }
        if name.isEmpty, let path { name = (path as NSString).lastPathComponent }
        if name.isEmpty { name = Libproc.name(pid) }
        if name.isEmpty { name = "pid \(pid)" }

        var task = Libproc.TaskInfoDetails()
        var hasTaskInfo = false
        if let ti = Libproc.taskInfo(pid), let details = Libproc.taskDetails(ti) {
            hasTaskInfo = true
            task = details
        }

        let fdCount = includeFileDescriptorCounts ? Libproc.fdCount(pid) : nil

        var diskRead: UInt64? = nil
        var diskWritten: UInt64? = nil
        var physFootprint: UInt64? = nil
        var energyNanojoules: UInt64? = nil
        if let usage = Libproc.rusage(pid) {
            diskRead = usage.diskRead
            diskWritten = usage.diskWritten
            physFootprint = usage.physFootprint
            energyNanojoules = usage.energyNanojoules
        }

        var flags: ProcessFlags = []
        if uid == myUID { flags.insert(.ownProcess) }
        if isSystemDaemon(ppid: ppid, uid: uid) { flags.insert(.service) }
        if !hasTaskInfo { flags.insert(.limitedTaskInfo) }

        let meta: BundleMetadataCache.Metadata? = resolveBundleMetadata
            ? path.map { BundleMetadataCache.shared.metadata(forExecutablePath: $0) }
            : nil
        let iconPath = resolveBundleMetadata
            ? meta?.bundlePath
            : path.flatMap { BundleMetadataCache.fastBundlePath(forExecutablePath: $0) }
        let cacheEntry: PathCacheEntry? = if startSeconds > 0, let path {
            PathCacheEntry(name: bsdName, comm: bsdComm, path: path)
        } else {
            nil
        }

        let record = ProcessRecord(
            id: procID,
            parent: nil,
            name: name,
            executablePath: path,
            bundleIdentifier: meta?.bundleIdentifier,
            iconPath: iconPath,
            imageType: imageType(path: path, ppid: ppid, uid: uid),
            uid: uid,
            userName: Libproc.userName(for: uid),
            displayDescription: meta?.displayDescription,
            companyName: meta?.companyName,
            version: meta?.version,
            cpuPercent: 0,
            cpuTime: task.cpuTime,
            threadCount: task.threadCount,
            residentSize: task.residentSize,
            virtualSize: task.virtualSize,
            physFootprint: physFootprint,
            pageIns: task.pageIns,
            diskBytesRead: diskRead,
            diskBytesWritten: diskWritten,
            energyNanojoules: energyNanojoules,
            fileDescriptorCount: fdCount,
            nice: bsd.pbi_nice,
            priority: task.priority,
            flags: flags,
            startTimeDate: startDate
        )
        return BuiltRecord(record: record, ppid: ppid, pathCacheEntry: cacheEntry)
    }

    private static func buildShortRecord(
        pid: pid_t,
        myUID: uid_t,
        includeFileDescriptorCounts: Bool,
        resolveBundleMetadata: Bool
    ) -> BuiltRecord? {
        guard let sbsd = Libproc.shortBsdInfo(pid) else { return nil }

        let procID = ProcessID(pid: pid, startTime: 0)
        let uid = sbsd.pbsi_uid
        let ppid = pid_t(bitPattern: sbsd.pbsi_ppid)

        let path = Libproc.path(pid)
        var name = Libproc.fixedChars(sbsd.pbsi_comm)
        if name.isEmpty, let path { name = (path as NSString).lastPathComponent }
        if name.isEmpty { name = Libproc.name(pid) }
        if name.isEmpty { name = "pid \(pid)" }

        var task = Libproc.TaskInfoDetails()
        var hasTaskInfo = false
        if let ti = Libproc.taskInfo(pid), let details = Libproc.taskDetails(ti) {
            hasTaskInfo = true
            task = details
        }

        var physFootprint: UInt64? = nil
        var energyNanojoules: UInt64? = nil
        if let usage = Libproc.rusage(pid) {
            physFootprint = usage.physFootprint
            energyNanojoules = usage.energyNanojoules
        }

        var flags: ProcessFlags = []
        if uid == myUID { flags.insert(.ownProcess) }
        if isSystemDaemon(ppid: ppid, uid: uid) { flags.insert(.service) }
        if !hasTaskInfo { flags.insert(.limitedTaskInfo) }

        let meta: BundleMetadataCache.Metadata? = resolveBundleMetadata
            ? path.map { BundleMetadataCache.shared.metadata(forExecutablePath: $0) }
            : nil
        let iconPath = resolveBundleMetadata
            ? meta?.bundlePath
            : path.flatMap { BundleMetadataCache.fastBundlePath(forExecutablePath: $0) }

        let record = ProcessRecord(
            id: procID,
            parent: nil,
            name: name,
            executablePath: path,
            bundleIdentifier: meta?.bundleIdentifier,
            iconPath: iconPath,
            imageType: imageType(path: path, ppid: ppid, uid: uid),
            uid: uid,
            userName: Libproc.userName(for: uid),
            displayDescription: meta?.displayDescription,
            companyName: meta?.companyName,
            version: meta?.version,
            cpuPercent: 0,
            cpuTime: task.cpuTime,
            threadCount: task.threadCount,
            residentSize: task.residentSize,
            virtualSize: task.virtualSize,
            physFootprint: physFootprint,
            pageIns: task.pageIns,
            energyNanojoules: energyNanojoules,
            fileDescriptorCount: includeFileDescriptorCounts ? Libproc.fdCount(pid) : nil,
            nice: 0,
            priority: task.priority,
            flags: flags,
            startTimeDate: .distantPast
        )
        return BuiltRecord(record: record, ppid: ppid, pathCacheEntry: nil)
    }

    private static func imageType(path: String?, ppid: pid_t, uid: uid_t) -> ImageType {
        guard let path else {
            return isSystemDaemon(ppid: ppid, uid: uid) ? .daemon : .unknown
        }
        if path.contains(".app/Contents/MacOS/") { return .appBundle }
        if path.hasSuffix(".xpc") || path.contains(".xpc/Contents/MacOS/") { return .xpc }
        if isSystemDaemon(ppid: ppid, uid: uid) { return .daemon }
        return .cli
    }

    private static func isSystemDaemon(ppid: pid_t, uid: uid_t) -> Bool {
        ppid == 1 && uid < 500
    }
}

/// Serializes and coalesces concurrent `snapshot()` requests while maintaining
/// a live-PID pruned executable-path cache across consecutive samples.
private actor SnapshotCoordinator {
    private var inFlight: Task<ProcessSnapshot, Never>?
    private var pathCache: [ProcessID: LibprocDataProvider.PathCacheEntry] = [:]

    func snapshot(
        interval: TimeInterval,
        tracker: CPUDeltaTracker,
        memoryTotal: UInt64,
        includeFileDescriptorCounts: Bool,
        resolveBundleMetadata: Bool
    ) async -> ProcessSnapshot {
        if let existing = inFlight {
            return await existing.value
        }

        let cachedPaths = pathCache
        let task = Task.detached(priority: .userInitiated) {
            await LibprocDataProvider.sample(
                interval: interval,
                tracker: tracker,
                memoryTotal: memoryTotal,
                includeFileDescriptorCounts: includeFileDescriptorCounts,
                resolveBundleMetadata: resolveBundleMetadata,
                previousPaths: cachedPaths
            )
        }
        let wrapper = Task {
            let result = await task.value
            self.finish(nextPaths: result.nextPaths)
            return result.snapshot
        }
        inFlight = wrapper
        return await wrapper.value
    }

    private func finish(nextPaths: [ProcessID: LibprocDataProvider.PathCacheEntry]) {
        pathCache = nextPaths
        inFlight = nil
    }
}
