//
//  LibprocBridge.swift
//  ProcexpSampling — Thin, self-contained wrappers over macOS C `libproc`,
//  `proc_pid_rusage` (`RUSAGE_INFO_V6`), and `sysctl`.
//

import Darwin
import Foundation
import os
import ProcexpModel

enum Libproc {
    private static let timebase: mach_timebase_info_data_t = {
        var value = mach_timebase_info_data_t()
        precondition(
            mach_timebase_info(&value) == KERN_SUCCESS && value.denom != 0,
            "Mach timebase must be available"
        )
        return value
    }()

    static func cpuNanoseconds(_ absoluteTime: UInt64) -> UInt64? {
        let product = absoluteTime.multipliedFullWidth(by: UInt64(timebase.numer))
        let denominator = UInt64(timebase.denom)
        guard product.high < denominator else {
            Logger(subsystem: "com.menubarapp.monitor", category: "Sampling")
                .error("Invalid kernel CPU duration: \(absoluteTime)")
            return nil
        }
        return denominator.dividingFullWidth(product).quotient
    }

    struct TaskInfoDetails {
        var cpuTime: UInt64 = 0
        var threadCount: Int = 0
        var residentSize: UInt64 = 0
        var virtualSize: UInt64 = 0
        var pageIns: UInt64? = nil
        var priority: Int32 = 0
    }

    @inline(__always)
    static func fixedChars<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    @inline(__always)
    static func unsignedCounter(_ value: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: value))
    }

    @inline(__always)
    static func nowNanos() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bufSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let n = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, bufSize)
        }
        guard n > 0 else { return [] }
        return Array(pids.prefix(Int(n))).filter { $0 > 0 }
    }

    static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, size)
        }
        return rc == size ? info : nil
    }

    static func shortBsdInfo(_ pid: pid_t) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, $0, size)
        }
        return rc == size ? info : nil
    }

    static func taskInfo(_ pid: pid_t) -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, $0, size)
        }
        return rc == size ? info : nil
    }

    static func taskDetails(_ info: proc_taskinfo) -> TaskInfoDetails? {
        guard let total = cpuNanoseconds(info.pti_total_user &+ info.pti_total_system) else {
            return nil
        }
        return TaskInfoDetails(
            cpuTime: total,
            threadCount: Int(info.pti_threadnum),
            residentSize: info.pti_resident_size,
            virtualSize: info.pti_virtual_size,
            pageIns: unsignedCounter(info.pti_pageins),
            priority: info.pti_priority
        )
    }

    struct RUsage {
        var diskRead: UInt64
        var diskWritten: UInt64
        var physFootprint: UInt64
        var energyNanojoules: UInt64?
    }

    static func rusage(_ pid: pid_t) -> RUsage? {
        var usageV6 = rusage_info_v6()
        let rcV6 = withUnsafeMutablePointer(to: &usageV6) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V6, rebound)
            }
        }
        if rcV6 == 0 {
            return RUsage(
                diskRead: usageV6.ri_diskio_bytesread,
                diskWritten: usageV6.ri_diskio_byteswritten,
                physFootprint: usageV6.ri_phys_footprint,
                energyNanojoules: usageV6.ri_energy_nj
            )
        }

        var usage = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &usage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V2, rebound)
            }
        }
        guard rc == 0 else { return nil }
        return RUsage(
            diskRead: usage.ri_diskio_bytesread,
            diskWritten: usage.ri_diskio_byteswritten,
            physFootprint: usage.ri_phys_footprint,
            energyNanojoules: nil
        )
    }

    static func name(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : ""
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * 1024)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    static func fdCount(_ pid: pid_t) -> Int? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        return Int(bytes) / MemoryLayout<proc_fdinfo>.stride
    }

    static func physicalMemory() -> UInt64 {
        var mib: [Int32] = [CTL_HW, HW_MEMSIZE]
        var mem: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctl(&mib, 2, &mem, &size, nil, 0) != 0 { return 0 }
        return mem
    }

    static func userName(for uid: uid_t) -> String? {
        UserNameCache.shared.userName(for: uid)
    }
}

/// Thread-safe `UID -> username` cache backed by reentrant `getpwuid_r`.
private final class UserNameCache: @unchecked Sendable {
    static let shared = UserNameCache()

    private let lock = NSLock()
    private var cache: [uid_t: String?] = [:]

    func userName(for uid: uid_t) -> String? {
        lock.lock()
        if let cached = cache[uid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved = Self.resolve(uid: uid)

        lock.lock()
        if cache.count >= 512 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[uid] = resolved
        lock.unlock()
        return resolved
    }

    private static func resolve(uid: uid_t) -> String? {
        let suggested = Int(sysconf(_SC_GETPW_R_SIZE_MAX))
        let bufLen = suggested > 0 ? suggested : 1024
        var buffer = [CChar](repeating: 0, count: bufLen)
        var pwd = passwd()
        var resultPtr: UnsafeMutablePointer<passwd>?
        let rc = getpwuid_r(uid, &pwd, &buffer, buffer.count, &resultPtr)
        guard rc == 0, let resultPtr, let namePtr = resultPtr.pointee.pw_name else {
            return nil
        }
        return String(cString: namePtr)
    }
}
