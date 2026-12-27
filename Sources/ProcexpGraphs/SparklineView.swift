//
//  SparklineView.swift
//  ProcexpGraphs — W4
//
//  A compact filled line graph suitable for embedding in a table cell.
//  Draws a single `[Double]` history scaled to `0...maxValue`, oldest → newest
//  (left → right). Redraws whenever any public property changes.
//

import AppKit
import ProcexpModel

@MainActor
public final class SparklineView: NSView {

    /// Sample history, oldest → newest. Redraws on change.
    public var values: [Double] = [] {
        didSet {
            if !Self.samplesEqual(values, oldValue) {
                needsDisplay = true
            }
        }
    }

    /// Upper bound used to scale samples. Values above are clamped.
    public var maxValue: Double = 100 {
        didSet {
            if !(maxValue == oldValue || (maxValue.isNaN && oldValue.isNaN)) {
                needsDisplay = true
            }
        }
    }

    /// Stroke color of the line.
    public var lineColor: RGBA = RGBA(0, 200, 0) {
        didSet {
            if lineColor != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Fill color under the line.
    public var fillColor: RGBA = RGBA(0, 200, 0, 0.25) {
        didSet {
            if fillColor != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Background fill.
    public var graphBackgroundColor: RGBA = RGBA(0, 0, 0) {
        didSet {
            if graphBackgroundColor != oldValue {
                needsDisplay = true
            }
        }
    }

    private static func samplesEqual(_ lhs: [Double], _ rhs: [Double]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices {
            let a = lhs[index]
            let b = rhs[index]
            if !(a == b || (a.isNaN && b.isNaN)) {
                return false
            }
        }
        return true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    public override var isFlipped: Bool { false }

    public override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds

        // Background.
        NSColor(graphBackgroundColor).setFill()
        bounds.fill()

        guard values.count > 1, bounds.width > 0, bounds.height > 0 else { return }

        let denom = maxValue.isFinite && maxValue > 0 ? maxValue : 1
        let stepX = bounds.width / CGFloat(values.count - 1)

        func point(at index: Int) -> NSPoint {
            let clamped = min(max(values[index], 0), denom)
            let y = bounds.minY + CGFloat(clamped / denom) * bounds.height
            let x = bounds.minX + CGFloat(index) * stepX
            return NSPoint(x: x, y: y)
        }

        for segment in values.indices.split(whereSeparator: { !values[$0].isFinite }) {
            guard let first = segment.first, let last = segment.last, first != last else { continue }
            let fill = NSBezierPath()
            fill.move(to: NSPoint(x: point(at: first).x, y: bounds.minY))
            for index in segment { fill.line(to: point(at: index)) }
            fill.line(to: NSPoint(x: point(at: last).x, y: bounds.minY))
            fill.close()
            NSColor(fillColor).setFill()
            fill.fill()

            let line = NSBezierPath()
            line.lineWidth = 1
            line.move(to: point(at: first))
            for index in segment.dropFirst() { line.line(to: point(at: index)) }
            NSColor(lineColor).setStroke()
            line.stroke()
        }
    }
}
