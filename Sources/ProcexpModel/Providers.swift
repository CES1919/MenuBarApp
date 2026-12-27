//
//  Providers.swift
//  ProcexpModel — Provider protocol seams for system, battery, process, and
//  network sampling.
//

import Foundation

public struct ProviderCapabilities: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let accurateCPU = ProviderCapabilities(rawValue: 1 << 1)
}

public protocol ProcessDataProviding: Sendable {
    func snapshots(interval: TimeInterval) -> AsyncStream<ProcessSnapshot>
    func snapshot() async -> ProcessSnapshot
    var capabilities: ProviderCapabilities { get }
}

public enum ProviderError: LocalizedError, Sendable {
    case notPermitted
    case processGone
    case unsupported
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .notPermitted:
            return "Operation not permitted."
        case .processGone:
            return "The process has exited."
        case .unsupported:
            return "This operation is not supported on this system."
        case .underlying(let message):
            return message
        }
    }
}

public protocol NetworkProviding: Sendable {
    func sockets(of id: ProcessID) async throws -> [SocketInfo]
    func networkRates() async -> [ProcessID: UInt64]
}

public protocol SystemStatsProviding: Sendable {
    func stats() async -> SystemStats
}
