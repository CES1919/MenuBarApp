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
    func socketSummary(of id: ProcessID) async -> ProcessSocketSummary?
    func networkRates() async -> [ProcessID: UInt64]
}

extension NetworkProviding {
    public func socketSummary(of id: ProcessID) async -> ProcessSocketSummary? {
        guard let sockets = try? await sockets(of: id), !sockets.isEmpty else { return nil }
        let active = sockets.reduce(0) { acc, sock in
            let isActive = sock.state == "ESTABLISHED"
                || ((sock.proto == .udp4 || sock.proto == .udp6) && sock.remotePort != 0)
            return acc + (isActive ? 1 : 0)
        }
        return ProcessSocketSummary(activeCount: active, totalCount: sockets.count)
    }
}

public struct SystemStatsOptions: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let cpu     = SystemStatsOptions(rawValue: 1 << 0)
    public static let memory  = SystemStatsOptions(rawValue: 1 << 1)
    public static let swap    = SystemStatsOptions(rawValue: 1 << 2)
    public static let disk    = SystemStatsOptions(rawValue: 1 << 3)
    public static let network = SystemStatsOptions(rawValue: 1 << 4)
    public static let all: SystemStatsOptions = [.cpu, .memory, .swap, .disk, .network]
}

public protocol SystemStatsProviding: Sendable {
    func stats() async -> SystemStats
    func stats(options: SystemStatsOptions) async -> SystemStats
}

extension SystemStatsProviding {
    public func stats(options: SystemStatsOptions) async -> SystemStats {
        await stats()
    }
}
