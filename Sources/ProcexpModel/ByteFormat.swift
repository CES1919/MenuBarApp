//
//  ByteFormat.swift
//  ProcexpModel — Deterministic byte and duration formatting utilities.
//

import Foundation

public enum ByteFormat {
    public static func bytes(_ value: UInt64) -> String {
        if value == 0 { return "0 B" }
        let units = ["B", "K", "M", "G", "T", "P"]
        var v = Double(value)
        var i = 0
        while v >= 1024 && i < units.count - 1 {
            v /= 1024
            i += 1
        }
        if i == 0 { return "\(value) B" }
        return String(format: "%.1f %@", v, units[i])
    }

    public static func duration(nanos: UInt64) -> String {
        let totalSeconds = Double(nanos) / 1_000_000_000
        let h = Int(totalSeconds) / 3600
        let m = (Int(totalSeconds) % 3600) / 60
        let s = Int(totalSeconds) % 60
        let cs = Int((totalSeconds - Double(Int(totalSeconds))) * 100)
        return String(format: "%d:%02d:%02d.%02d", h, m, s, cs)
    }
}
