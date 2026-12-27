//
//  RGBA.swift
//  ProcexpModel — UI-framework-neutral color representation.
//

import Foundation

public struct RGBA: Sendable, Codable, Hashable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(_ r: Int, _ g: Int, _ b: Int, _ a: Double = 1) {
        self.init(r: Double(r) / 255, g: Double(g) / 255, b: Double(b) / 255, a: a)
    }
}
