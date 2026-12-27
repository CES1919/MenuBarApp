//
//  NetworkTypes.swift
//  ProcexpModel — Per-process IPv4/IPv6 TCP & UDP socket models.
//

import Foundation

public enum SocketProto: String, Sendable, Codable {
    case tcp4
    case tcp6
    case udp4
    case udp6
}

public struct SocketInfo: Identifiable, Sendable, Codable, Hashable {
    public static func endpoint(address: String, port: UInt16) -> String {
        guard port != 0 else { return address }
        return address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }

    public var id: Int32
    public var proto: SocketProto
    public var localAddress: String
    public var localPort: UInt16
    public var remoteAddress: String
    public var remotePort: UInt16
    public var state: String
    public var addressFamily: Int32?
    public var socketType: Int32?
    public var protocolNumber: Int32?
    public var socketKind: Int32?
    public var socketOptions: UInt16?
    public var socketStateFlags: UInt16?
    public var linger: Int16?
    public var socketTimeout: Int16?
    public var socketError: UInt16?
    public var outOfBandMark: UInt32?
    public var queueLength: Int16?
    public var incompleteQueueLength: Int16?
    public var queueLimit: Int16?
    public var receiveBuffer: SocketBufferInfo?
    public var sendBuffer: SocketBufferInfo?
    public var tcpStateRaw: Int32?
    public var tcpMaximumSegmentSize: Int32?
    public var tcpFlags: UInt32?
    public var tcpTimers: TCPTimerInfo?

    public init(
        id: Int32,
        proto: SocketProto,
        localAddress: String,
        localPort: UInt16,
        remoteAddress: String,
        remotePort: UInt16,
        state: String,
        addressFamily: Int32? = nil,
        socketType: Int32? = nil,
        protocolNumber: Int32? = nil,
        socketKind: Int32? = nil,
        socketOptions: UInt16? = nil,
        socketStateFlags: UInt16? = nil,
        linger: Int16? = nil,
        socketTimeout: Int16? = nil,
        socketError: UInt16? = nil,
        outOfBandMark: UInt32? = nil,
        queueLength: Int16? = nil,
        incompleteQueueLength: Int16? = nil,
        queueLimit: Int16? = nil,
        receiveBuffer: SocketBufferInfo? = nil,
        sendBuffer: SocketBufferInfo? = nil,
        tcpStateRaw: Int32? = nil,
        tcpMaximumSegmentSize: Int32? = nil,
        tcpFlags: UInt32? = nil,
        tcpTimers: TCPTimerInfo? = nil
    ) {
        self.id = id
        self.proto = proto
        self.localAddress = localAddress
        self.localPort = localPort
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.state = state
        self.addressFamily = addressFamily
        self.socketType = socketType
        self.protocolNumber = protocolNumber
        self.socketKind = socketKind
        self.socketOptions = socketOptions
        self.socketStateFlags = socketStateFlags
        self.linger = linger
        self.socketTimeout = socketTimeout
        self.socketError = socketError
        self.outOfBandMark = outOfBandMark
        self.queueLength = queueLength
        self.incompleteQueueLength = incompleteQueueLength
        self.queueLimit = queueLimit
        self.receiveBuffer = receiveBuffer
        self.sendBuffer = sendBuffer
        self.tcpStateRaw = tcpStateRaw
        self.tcpMaximumSegmentSize = tcpMaximumSegmentSize
        self.tcpFlags = tcpFlags
        self.tcpTimers = tcpTimers
    }
}

public struct SocketBufferInfo: Sendable, Codable, Hashable {
    public var currentBytes: UInt32
    public var highWaterMark: UInt32
    public var mbufBytes: UInt32
    public var mbufLimit: UInt32
    public var lowWaterMark: UInt32
    public var flags: Int16
    public var timeout: Int16

    public init(
        currentBytes: UInt32,
        highWaterMark: UInt32,
        mbufBytes: UInt32,
        mbufLimit: UInt32,
        lowWaterMark: UInt32,
        flags: Int16,
        timeout: Int16
    ) {
        self.currentBytes = currentBytes
        self.highWaterMark = highWaterMark
        self.mbufBytes = mbufBytes
        self.mbufLimit = mbufLimit
        self.lowWaterMark = lowWaterMark
        self.flags = flags
        self.timeout = timeout
    }
}

public struct TCPTimerInfo: Sendable, Codable, Hashable {
    public var retransmit: Int32
    public var persist: Int32
    public var keepAlive: Int32
    public var twoMSL: Int32

    public init(retransmit: Int32, persist: Int32, keepAlive: Int32, twoMSL: Int32) {
        self.retransmit = retransmit
        self.persist = persist
        self.keepAlive = keepAlive
        self.twoMSL = twoMSL
    }
}
