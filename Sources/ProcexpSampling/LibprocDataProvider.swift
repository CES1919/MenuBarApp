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
    private let memoryTotal: UInt64

    public init() {
        self.memoryTotal = Libproc.physicalMemory()
    }

    public var capabilities: ProviderCapabilities {
        [.accurateCPU]
    }

    public func snapshots(interval: TimeInterval) -> AsyncStream<ProcessSnapshot> {
        let tracker = cpuTracker
        let memoryTotal = self.memoryTotal
        return AsyncStream { continuation in
            let task = Task {
                await tracker.reset()
                continuation.yield(
                    await Self.sample(interval: interval, tracker: tracker, memoryTotal: memoryTotal)
                )
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    if Task.isCancelled { break }
                    continuation.yield(
                        await Self.sample(interval: interval, tracker: tracker, memoryTotal: memoryTotal)
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func snapshot() async -> ProcessSnapshot {
        await Self.sample(interval: 0, tracker: cpuTracker, memoryTotal: memoryTotal)
    }

    private struct BuiltRecord {
        var record: ProcessRecord
        var ppid: pid_t
    }

    private static func sample(
        interval: TimeInterval,
        tracker: CPUDeltaTracker,
        memoryTotal: UInt64
    ) async -> ProcessSnapshot {
        let myUID = getuid()
        let pids = Libproc.allPIDs()

        var records: [ProcessID: ProcessRecord] = [:]
        var pidToID: [pid_t: ProcessID] = [:]
        var ppids: [ProcessID: pid_t] = [:]
        var cpuTimes: [ProcessID: UInt64] = [:]

        records.reserveCapacity(pids.count)
        pidToID.reserveCapacity(pids.count)

        var totalThreads = 0
        var totalFDs = 0

        for pid in pids {
            guard let built = buildRecord(pid: pid, myUID: myUID) else { continue }
            records[built.record.id] = built.record
            pidToID[pid] = built.record.id
            ppids[built.record.id] = built.ppid
            cpuTimes[built.record.id] = built.record.cpuTime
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

        return ProcessSnapshot(
            timestamp: Date(),
            interval: interval,
            processes: records,
            roots: roots,
            children: children,
            system: system
        )
    }

    private static func buildRecord(pid: pid_t, myUID: uid_t) -> BuiltRecord? {
        guard let bsd = Libproc.bsdInfo(pid) else {
            return buildShortRecord(pid: pid, myUID: myUID)
        }

        let startSeconds = bsd.pbi_start_tvsec
        let procID = ProcessID(pid: pid, startTime: startSeconds)
        let startDate = Date(
            timeIntervalSince1970: Double(startSeconds) + Double(bsd.pbi_start_tvusec) / 1_000_000
        )

        let uid = bsd.pbi_uid
        let ppid = pid_t(bitPattern: bsd.pbi_ppid)

        let path = Libproc.path(pid)
        var name = Libproc.name(pid)
        if name.isEmpty { name = Libproc.fixedChars(bsd.pbi_name) }
        if name.isEmpty { name = Libproc.fixedChars(bsd.pbi_comm) }
        if name.isEmpty, let path { name = (path as NSString).lastPathComponent }
        if name.isEmpty { name = "pid \(pid)" }

        var task = Libproc.TaskInfoDetails()
        var hasTaskInfo = false
        if let ti = Libproc.taskInfo(pid), let details = Libproc.taskDetails(ti) {
            hasTaskInfo = true
            task = details
        }

        let fdCount = Libproc.fdCount(pid)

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

        let meta = path.map { BundleMetadataCache.shared.metadata(forExecutablePath: $0) }

        let record = ProcessRecord(
            id: procID,
            parent: nil,
            name: name,
            executablePath: path,
            bundleIdentifier: meta?.bundleIdentifier,
            iconPath: meta?.bundlePath,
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
        return BuiltRecord(record: record, ppid: ppid)
    }

    private static func buildShortRecord(pid: pid_t, myUID: uid_t) -> BuiltRecord? {
        guard let sbsd = Libproc.shortBsdInfo(pid) else { return nil }

        let procID = ProcessID(pid: pid, startTime: 0)
        let uid = sbsd.pbsi_uid
        let ppid = pid_t(bitPattern: sbsd.pbsi_ppid)

        let path = Libproc.path(pid)
        var name = Libproc.name(pid)
        if name.isEmpty { name = Libproc.fixedChars(sbsd.pbsi_comm) }
        if name.isEmpty, let path { name = (path as NSString).lastPathComponent }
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

        let meta = path.map { BundleMetadataCache.shared.metadata(forExecutablePath: $0) }

        let record = ProcessRecord(
            id: procID,
            parent: nil,
            name: name,
            executablePath: path,
            bundleIdentifier: meta?.bundleIdentifier,
            iconPath: meta?.bundlePath,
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
            fileDescriptorCount: Libproc.fdCount(pid),
            nice: 0,
            priority: task.priority,
            flags: flags,
            startTimeDate: .distantPast
        )
        return BuiltRecord(record: record, ppid: ppid)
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
