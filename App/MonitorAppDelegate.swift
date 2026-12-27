//
//  MonitorAppDelegate.swift
//  Entry point, AppKit status item + popover controller, and settings window
//  for the standalone MenuBarApp menu-bar agent.
//

import AppKit
import Observation
import ProcexpModel
import SwiftUI

@main
enum MenuBarAppEntry {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = MonitorAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

// MARK: - App Delegate

@MainActor
final class MonitorAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = MonitorModel()
    let controller = MenuBarMonitorController()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.onOpenActivityMonitor = { [weak self] in
            self?.openActivityMonitor()
        }
        controller.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        controller.attach(model: model)
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    static func resolveActivityMonitorURL() -> URL? {
        let systemPath = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        if FileManager.default.fileExists(atPath: systemPath.path) {
            return systemPath
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor")
    }

    func openActivityMonitor() {
        guard let url = Self.resolveActivityMonitorURL() else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    func openSettingsWindow() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: MonitorSettingsView().environment(model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "MenuBarApp Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 500, height: 495))
            window.center()
            settingsWindow = window
        }

        guard let window = settingsWindow else { return }
        model.refreshLaunchAtLoginStatus()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow {
            settingsWindow = nil
        }
    }
}

// MARK: - Menu Bar Controller

@MainActor
final class MenuBarMonitorController: NSObject, NSMenuDelegate, NSPopoverDelegate, NSViewToolTipOwner {
    private static let widgetHeight: CGFloat = 18
    private static let graphTileWidth: CGFloat = 24
    private static let batteryIconTileWidth: CGFloat = 24
    private static let graphTileHeight: CGFloat = 16
    private static let outerHorizontalPadding: CGFloat = 4
    private static let popoverWidth: CGFloat = 540
    private static let intervals: [TimeInterval] = [0.5, 1, 2, 5, 10]

    private weak var model: MonitorModel?
    private(set) var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private let popover = NSPopover()
    private var lastVisualSignature: MenuBarVisualSignature?
    private var lastImageSize: NSSize = .zero
    private var lastAccessibilityLabel: String?

    private struct MetricVisualToken: Equatable {
        var metric: MonitorMetric
        var text: String
        var loadLevel: MonitorLoadLevel?
        var batteryFillSteps: Int
        var batteryPowerState: BatteryPowerState?
        var graphBars: [Int]
    }

    private struct MenuBarVisualSignature: Equatable {
        var style: MonitorDisplayStyle
        var colorize: Bool
        var tiles: [MetricVisualToken]
    }

    private static let stackedLabelFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)
    private static let stackedValueFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    private static let stackedLabelSizes: [String: NSSize] = {
        let attrs: [NSAttributedString.Key: Any] = [.font: stackedLabelFont]
        var sizes: [String: NSSize] = [:]
        for metric in MonitorMetric.allCases {
            sizes[metric.shortLabel] = (metric.shortLabel as NSString).size(withAttributes: attrs)
        }
        return sizes
    }()
    private static let batteryFontSmall = makeRoundedBoldFont(6.6)
    private static let batteryFontMedium = makeRoundedBoldFont(7.0)
    private static let batteryFontLarge = makeRoundedBoldFont(7.3)

    private enum BatteryGlyphTone: Hashable {
        case darkInk
        case lightInk
        case unfilledDark
        case unfilledLight
    }

    private struct BatterySymbolCacheKey: Hashable {
        var name: String
        var sizeDeciPt: Int
        var tone: BatteryGlyphTone
    }

    private static var batterySymbolCache: [BatterySymbolCacheKey: NSImage] = [:]
    private static let batterySymbolCacheLock = NSLock()

    private static func cachedBatterySymbol(
        name: String,
        pointSize: CGFloat,
        tone: BatteryGlyphTone,
        color: NSColor
    ) -> NSImage? {
        let key = BatterySymbolCacheKey(
            name: name,
            sizeDeciPt: Int((pointSize * 10).rounded()),
            tone: tone
        )
        batterySymbolCacheLock.lock()
        if let cached = batterySymbolCache[key] {
            batterySymbolCacheLock.unlock()
            return cached
        }
        batterySymbolCacheLock.unlock()

        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .black)
            .applying(.init(hierarchicalColor: color))
        let configured = base.withSymbolConfiguration(config) ?? base

        batterySymbolCacheLock.lock()
        batterySymbolCache[key] = configured
        batterySymbolCacheLock.unlock()
        return configured
    }

    var onOpenActivityMonitor: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let metricHeaderItem = NSMenuItem(title: "CPU: —", action: nil, keyEquivalent: "")
    private let batteryHeaderItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let topProcessItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let openActivityMonitorItem = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause Sampling", action: #selector(togglePause), keyEquivalent: "")
    private let colorizeValuesItem = NSMenuItem(title: "Colorize Percentage Values", action: #selector(toggleColorizeValues), keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")

    override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        buildMenu()
    }

    func attach(model: MonitorModel) {
        self.model = model
        renderLoop()
    }

    // MARK: - Observation-driven render loop

    private func renderLoop() {
        withObservationTracking { [weak self] in
            self?.render()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.renderLoop() }
        }
    }

    private func render() {
        guard let model else { return }

        let item = ensureStatusItem()
        let metrics = model.metrics
        let style = model.displayStyle
        let colorize = model.colorizePercentageValues
        let loadLevels = model.loadLevels
        let batteryInfo = model.batteryInfo

        let needsGraphHistory = (style != .valueOnly)
        let maxBars = max(1, Int(Self.graphTileWidth - 2))
        var valuesByMetric: [MonitorMetric: [Double]] = [:]
        var latestByMetric: [MonitorMetric: Double?] = [:]
        for metric in metrics {
            latestByMetric[metric] = metric.latestValue(in: model)
            if needsGraphHistory {
                valuesByMetric[metric] = metric.isPercentage
                    ? metric.recentValues(in: model, limit: maxBars)
                    : metric.values(in: model)
            }
        }

        let activeMetrics = metrics.isEmpty ? [.cpu] : metrics
        let tiles: [MetricVisualToken] = activeMetrics.map { metric in
            let latest = latestByMetric[metric] ?? nil
            let resolvedLevel = loadLevels[metric] ?? metric.loadLevel(for: latest)
            let bars: [Int]
            if needsGraphHistory && !(metric == .battery && style != .graphAndValue) {
                let series = valuesByMetric[metric] ?? []
                let denom = metric.maximum(for: series)
                let safeMax = denom.isFinite && denom > 0 ? denom : 1
                bars = series.suffix(maxBars).map { sample in
                    guard sample.isFinite else { return -1 }
                    let clamped = min(max(sample, 0), safeMax) / safeMax
                    return Int((clamped * 1000).rounded())
                }
            } else {
                bars = []
            }

            if metric == .battery {
                let pctText: String
                let fillSteps: Int
                if let latest, latest.isFinite {
                    let clamped = max(0, min(100, latest))
                    pctText = "\(Int(clamped.rounded()))"
                    fillSteps = Int((clamped * 2).rounded())
                } else {
                    pctText = "—"
                    fillSteps = -1
                }
                return MetricVisualToken(
                    metric: metric,
                    text: pctText,
                    loadLevel: resolvedLevel,
                    batteryFillSteps: fillSteps,
                    batteryPowerState: batteryInfo.powerState,
                    graphBars: bars
                )
            }

            return MetricVisualToken(
                metric: metric,
                text: metric.compactReadout(latest),
                loadLevel: resolvedLevel,
                batteryFillSteps: -1,
                batteryPowerState: nil,
                graphBars: bars
            )
        }

        let signature = MenuBarVisualSignature(
            style: style,
            colorize: colorize,
            tiles: tiles
        )

        if let button = item.button {
            if signature != lastVisualSignature || button.image == nil {
                // Leave `appearance` nil so the NSImage drawing handler resolves
                // `NSAppearance.currentDrawing()` dynamically per display & theme.
                let image = Self.makeCompositeImage(
                    metrics: metrics,
                    style: style,
                    valuesByMetric: valuesByMetric,
                    latestByMetric: latestByMetric,
                    loadLevelsByMetric: loadLevels,
                    batteryInfo: batteryInfo,
                    colorizePercentageValues: colorize,
                    appearance: nil
                )
                button.image = image
                lastVisualSignature = signature

                if image.size != lastImageSize {
                    button.removeAllToolTips()
                    let tipRect = NSRect(
                        x: 0,
                        y: 0,
                        width: image.size.width,
                        height: max(button.bounds.height, 22)
                    )
                    button.addToolTip(tipRect, owner: self, userData: nil)
                    lastImageSize = image.size
                }

                let axLabel = accessibilityLabel(for: metrics, batteryInfo: batteryInfo)
                if axLabel != lastAccessibilityLabel {
                    button.setAccessibilityLabel(axLabel)
                    lastAccessibilityLabel = axLabel
                }
            }
        }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let model else { return "" }
        let metrics = model.metrics
        var latestByMetric: [MonitorMetric: Double?] = [:]
        for metric in metrics {
            latestByMetric[metric] = metric.latestValue(in: model)
        }
        return multiTooltip(
            metrics: metrics,
            latestByMetric: latestByMetric,
            batteryInfo: model.batteryInfo,
            busiest: model.busiestProcess,
            paused: model.paused
        )
    }

    private func ensureStatusItem() -> NSStatusItem {
        if let statusItem { return statusItem }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = nil
        if let button = item.button {
            button.setAccessibilityIdentifier("menubarapp-status-item")
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        return item
    }

    // MARK: - Composite icon drawing

    static func makeCompositeImage(
        metrics: [MonitorMetric],
        style: MonitorDisplayStyle,
        valuesByMetric: [MonitorMetric: [Double]],
        latestByMetric: [MonitorMetric: Double?],
        loadLevelsByMetric: [MonitorMetric: MonitorLoadLevel] = [:],
        batteryInfo: BatteryInfo? = nil,
        colorizePercentageValues: Bool = true,
        appearance: NSAppearance? = nil
    ) -> NSImage {
        let activeMetrics = metrics.isEmpty ? [.cpu] : metrics
        let horizontalPadding: CGFloat = style == .valueOnly ? 3 : outerHorizontalPadding
        let spacing: CGFloat = switch style {
        case .graphOnly: 4
        case .valueOnly: 5
        case .graphAndValue: 7
        }
        let tileWidths = activeMetrics.map { tileWidth(for: $0, style: style) }
        let totalTileWidth = tileWidths.reduce(0, +)
        let totalSpacing = CGFloat(max(activeMetrics.count - 1, 0)) * spacing
        let width = max(1, horizontalPadding * 2 + totalTileWidth + totalSpacing)
        let size = NSSize(width: width, height: widgetHeight)

        let image = NSImage(size: size, flipped: false) { rect in
            let resolvedAppearance = appearance ?? NSAppearance.currentDrawing() as NSAppearance?
            let drawBody = {
                var x = horizontalPadding
                for (index, metric) in activeMetrics.enumerated() {
                    let tileWidth = tileWidths[index]
                    let values = valuesByMetric[metric] ?? []
                    let latest: Double?
                    if let entry = latestByMetric[metric] {
                        latest = entry
                    } else if metric == .battery, let batteryInfo, batteryInfo.isPresent, batteryInfo.chargePercent.isFinite {
                        latest = batteryInfo.chargePercent
                    } else {
                        latest = values.last
                    }
                    let tileRect = NSRect(x: x, y: 0, width: tileWidth, height: rect.height)
                    drawMetricTile(
                        metric,
                        in: tileRect,
                        style: style,
                        values: values,
                        latest: latest,
                        loadLevel: loadLevelsByMetric[metric],
                        batteryInfo: metric == .battery ? batteryInfo : nil,
                        colorizePercentageValues: colorizePercentageValues,
                        appearance: resolvedAppearance
                    )
                    x += tileWidth + spacing
                }
            }

            if let resolvedAppearance {
                resolvedAppearance.performAsCurrentDrawingAppearance(drawBody)
            } else {
                drawBody()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func tileWidth(for metric: MonitorMetric, style: MonitorDisplayStyle) -> CGFloat {
        if metric == .battery {
            switch style {
            case .valueOnly, .graphOnly:
                return batteryIconTileWidth
            case .graphAndValue:
                return batteryIconTileWidth + 3 + graphTileWidth
            }
        }
        switch style {
        case .graphOnly:
            return graphTileWidth
        case .graphAndValue:
            return valueColumnWidth(for: metric) + 2 + graphTileWidth
        case .valueOnly:
            return valueColumnWidth(for: metric)
        }
    }

    private static func valueColumnWidth(for metric: MonitorMetric) -> CGFloat {
        if metric == .battery {
            return batteryIconTileWidth
        }
        switch metric.unit {
        case .percent:
            return 27
        case .bytes, .watts:
            return 29
        case .bytesPerSecond:
            return 37
        }
    }

    private static func drawMetricTile(
        _ metric: MonitorMetric,
        in rect: NSRect,
        style: MonitorDisplayStyle,
        values: [Double],
        latest: Double?,
        loadLevel: MonitorLoadLevel?,
        batteryInfo: BatteryInfo?,
        colorizePercentageValues: Bool,
        appearance: NSAppearance?
    ) {
        let valueColor = metric.valueColor(
            for: latest,
            loadLevel: loadLevel,
            colorize: colorizePercentageValues,
            appearance: appearance
        )

        if metric == .battery {
            drawBatteryTile(
                metric,
                in: rect,
                style: style,
                values: values,
                latest: latest,
                loadLevel: loadLevel,
                batteryInfo: batteryInfo,
                colorizePercentageValues: colorizePercentageValues,
                appearance: appearance
            )
            return
        }

        switch style {
        case .graphOnly:
            let graphRect = NSRect(
                x: rect.minX,
                y: (rect.height - graphTileHeight) / 2,
                width: graphTileWidth,
                height: graphTileHeight
            )
            drawMiniGraph(values: values, maximum: metric.maximum(for: values), color: metric.nsColor, in: graphRect)

        case .graphAndValue:
            let colWidth = valueColumnWidth(for: metric)
            let textRect = NSRect(x: rect.minX, y: rect.minY, width: colWidth, height: rect.height)
            drawStackedText(
                label: metric.shortLabel,
                value: metric.compactReadout(latest),
                valueColor: valueColor,
                in: textRect,
                centered: false
            )

            let graphRect = NSRect(
                x: textRect.maxX + 2,
                y: (rect.height - graphTileHeight) / 2,
                width: graphTileWidth,
                height: graphTileHeight
            )
            drawMiniGraph(values: values, maximum: metric.maximum(for: values), color: metric.nsColor, in: graphRect)

        case .valueOnly:
            drawStackedText(
                label: metric.shortLabel,
                value: metric.compactReadout(latest),
                valueColor: valueColor,
                in: rect,
                centered: true
            )
        }
    }

    private static func drawBatteryTile(
        _ metric: MonitorMetric,
        in rect: NSRect,
        style: MonitorDisplayStyle,
        values: [Double],
        latest: Double?,
        loadLevel: MonitorLoadLevel?,
        batteryInfo: BatteryInfo?,
        colorizePercentageValues: Bool,
        appearance: NSAppearance?
    ) {
        let state: BatteryPowerState
        if let batteryInfo {
            state = batteryInfo.powerState
        } else if let latest, latest.isFinite {
            state = .discharging
        } else {
            state = .unavailable
        }

        let resolvedLevel = loadLevel ?? metric.loadLevel(for: latest)

        switch style {
        case .valueOnly, .graphOnly:
            drawBatteryIconWithPercentage(
                percent: latest,
                powerState: state,
                loadLevel: resolvedLevel,
                colorize: colorizePercentageValues,
                appearance: appearance,
                in: rect
            )

        case .graphAndValue:
            let iconRect = NSRect(
                x: rect.minX,
                y: rect.minY,
                width: batteryIconTileWidth,
                height: rect.height
            )
            drawBatteryIconWithPercentage(
                percent: latest,
                powerState: state,
                loadLevel: resolvedLevel,
                colorize: colorizePercentageValues,
                appearance: appearance,
                in: iconRect
            )

            let graphRect = NSRect(
                x: iconRect.maxX + 3,
                y: (rect.height - graphTileHeight) / 2,
                width: graphTileWidth,
                height: graphTileHeight
            )
            drawMiniGraph(values: values, maximum: metric.maximum(for: values), color: metric.nsColor, in: graphRect)
        }
    }

    private static func makeRoundedBoldFont(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        if let descriptor = base.fontDescriptor.withDesign(.rounded),
           let rounded = NSFont(descriptor: descriptor, size: size) {
            return rounded
        }
        return base
    }

    private static func roundedBoldFont(_ size: CGFloat) -> NSFont {
        switch size {
        case 6.6: return batteryFontSmall
        case 7.0: return batteryFontMedium
        case 7.3: return batteryFontLarge
        default: return makeRoundedBoldFont(size)
        }
    }

    /// Draws a 1:1 macOS ControlCenter native-sized battery icon (`22.5 × 10.6 pt`
    /// outer bounds including D-shaped terminal cap) with live proportional fill,
    /// charging/AC glyph, and dual-clipped high-contrast percentage digits inside.
    private static func drawBatteryIconWithPercentage(
        percent: Double?,
        powerState: BatteryPowerState,
        loadLevel: MonitorLoadLevel?,
        colorize: Bool,
        appearance: NSAppearance?,
        in bounds: NSRect
    ) {
        let resolved = appearance ?? NSAppearance.currentDrawing()
        let isDark = resolved.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let outerBodyWidth: CGFloat = 20.5
        let outerBodyHeight: CGFloat = 10.6
        let strokeWidth: CGFloat = 0.9
        let capGap: CGFloat = 0.65
        let capWidth: CGFloat = 1.35
        let capHeight: CGFloat = 3.8
        let totalOuterWidth = outerBodyWidth + capGap + capWidth

        let startX = bounds.midX - totalOuterWidth / 2.0
        let outerBodyRect = NSRect(
            x: startX,
            y: bounds.midY - outerBodyHeight / 2.0,
            width: outerBodyWidth,
            height: outerBodyHeight
        )
        let strokeBodyRect = outerBodyRect.insetBy(dx: strokeWidth / 2.0, dy: strokeWidth / 2.0)

        let borderColor = isDark
            ? NSColor(white: 1.0, alpha: 0.55)
            : NSColor(white: 0.0, alpha: 0.50)
        let trackColor = isDark
            ? NSColor(white: 1.0, alpha: 0.16)
            : NSColor(white: 0.0, alpha: 0.11)
        let unfilledTextColor = isDark
            ? NSColor(white: 1.0, alpha: 0.97)
            : NSColor(white: 0.0, alpha: 0.90)

        let bodyPath = NSBezierPath(roundedRect: strokeBodyRect, xRadius: 2.7, yRadius: 2.7)
        trackColor.setFill()
        bodyPath.fill()
        bodyPath.lineWidth = strokeWidth
        borderColor.setStroke()
        bodyPath.stroke()

        // Native macOS D-shaped positive terminal nub (flat left, semicircular right).
        let capRect = NSRect(
            x: outerBodyRect.maxX + capGap,
            y: bounds.midY - capHeight / 2.0,
            width: capWidth,
            height: capHeight
        )
        let capPath = NSBezierPath()
        let capRadius = min(capWidth, capHeight / 2.0)
        capPath.move(to: NSPoint(x: capRect.minX, y: capRect.minY))
        capPath.line(to: NSPoint(x: capRect.maxX - capRadius, y: capRect.minY))
        capPath.appendArc(
            withCenter: NSPoint(x: capRect.maxX - capRadius, y: capRect.minY + capRadius),
            radius: capRadius,
            startAngle: 270,
            endAngle: 360
        )
        capPath.line(to: NSPoint(x: capRect.maxX, y: capRect.maxY - capRadius))
        capPath.appendArc(
            withCenter: NSPoint(x: capRect.maxX - capRadius, y: capRect.maxY - capRadius),
            radius: capRadius,
            startAngle: 0,
            endAngle: 90
        )
        capPath.line(to: NSPoint(x: capRect.minX, y: capRect.maxY))
        capPath.close()
        borderColor.setFill()
        capPath.fill()

        let (fillColor, filledTextColor, filledTone) = batteryFillAndTextColors(
            powerState: powerState,
            loadLevel: loadLevel,
            colorize: colorize,
            isDark: isDark
        )
        let unfilledTone: BatteryGlyphTone = isDark ? .unfilledDark : .unfilledLight

        let inner = outerBodyRect.insetBy(dx: 1.5, dy: 1.5)
        let innerPath = NSBezierPath(roundedRect: inner, xRadius: 1.5, yRadius: 1.5)

        var fillWidth: CGFloat = 0
        if let percent, percent.isFinite {
            let clamped = CGFloat(min(max(percent, 0), 100) / 100.0)
            fillWidth = clamped > 0 ? max(1.6, inner.width * clamped) : 0
        }

        if fillWidth > 0 {
            let fillClip = NSRect(x: inner.minX, y: inner.minY, width: fillWidth, height: inner.height)
            NSGraphicsContext.saveGraphicsState()
            innerPath.addClip()
            NSBezierPath(rect: fillClip).addClip()
            fillColor.setFill()
            innerPath.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        let text: String
        if let percent, percent.isFinite {
            text = "\(Int(max(0, min(100, percent)).rounded()))"
        } else {
            text = "—"
        }

        let symbolName: String? = switch powerState {
        case .charging: "bolt.fill"
        case .charged: "powerplug.fill"
        case .pluggedNotCharging: "powerplug"
        case .discharging, .unavailable: nil
        }

        let fontSize: CGFloat = (text.count >= 3 && symbolName != nil) ? 6.6 : (text.count >= 3 ? 7.0 : 7.3)
        let font = roundedBoldFont(fontSize)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let iconSide: CGFloat = symbolName != nil ? (text.count >= 3 ? 5.0 : 5.5) : 0
        let spacing: CGFloat = symbolName != nil ? 0.4 : 0
        let totalWidth = iconSide + spacing + textSize.width
        let contentX = outerBodyRect.midX - totalWidth / 2.0
        let iconRect = NSRect(
            x: contentX,
            y: outerBodyRect.midY - iconSide / 2.0,
            width: iconSide,
            height: iconSide
        )
        let textPoint = NSPoint(
            x: contentX + iconSide + spacing,
            y: outerBodyRect.midY - textSize.height / 2.0
        )

        let drawInteriorContent: (NSColor, BatteryGlyphTone) -> Void = { contentColor, tone in
            if let symbolName,
               let configured = cachedBatterySymbol(
                   name: symbolName,
                   pointSize: iconSide,
                   tone: tone,
                   color: contentColor
               ) {
                configured.draw(in: iconRect)
            }

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: contentColor,
            ]
            (text as NSString).draw(at: textPoint, withAttributes: attrs)
        }

        // Pass 1: Unfilled region on the right uses appearance label color.
        let splitX = inner.minX + fillWidth
        let unfilledClip = NSRect(
            x: splitX,
            y: outerBodyRect.minY,
            width: max(0, outerBodyRect.maxX - splitX),
            height: outerBodyRect.height
        )
        if unfilledClip.width > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: unfilledClip).addClip()
            drawInteriorContent(unfilledTextColor, unfilledTone)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Pass 2: Filled region on the left uses high-contrast ink against fillColor.
        if fillWidth > 0 {
            let filledClip = NSRect(
                x: outerBodyRect.minX,
                y: outerBodyRect.minY,
                width: splitX - outerBodyRect.minX,
                height: outerBodyRect.height
            )
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: filledClip).addClip()
            drawInteriorContent(filledTextColor, filledTone)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func batteryFillAndTextColors(
        powerState: BatteryPowerState,
        loadLevel: MonitorLoadLevel?,
        colorize: Bool,
        isDark: Bool
    ) -> (fill: NSColor, text: NSColor, tone: BatteryGlyphTone) {
        let darkInk = NSColor(white: 0.06, alpha: 0.96)
        let lightInk = NSColor(white: 1.0, alpha: 0.98)

        guard colorize else {
            if isDark {
                return (NSColor(white: 0.90, alpha: 0.94), darkInk, .darkInk)
            } else {
                return (NSColor(white: 0.18, alpha: 0.88), lightInk, .lightInk)
            }
        }

        if powerState == .charging {
            let green = isDark
                ? NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : NSColor(srgbRed: 44 / 255, green: 194 / 255, blue: 83 / 255, alpha: 1)
            return (green, darkInk, .darkInk)
        }

        if powerState == .pluggedNotCharging {
            let amber = isDark
                ? NSColor(srgbRed: 255 / 255, green: 196 / 255, blue: 18 / 255, alpha: 1)
                : NSColor(srgbRed: 240 / 255, green: 178 / 255, blue: 12 / 255, alpha: 1)
            return (amber, darkInk, .darkInk)
        }

        switch loadLevel ?? .normal {
        case .critical:
            let red = isDark
                ? NSColor(srgbRed: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)
                : NSColor(srgbRed: 220 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1)
            return (red, lightInk, .lightInk)
        case .high:
            let orange = isDark
                ? NSColor(srgbRed: 255 / 255, green: 159 / 255, blue: 10 / 255, alpha: 1)
                : NSColor(srgbRed: 242 / 255, green: 138 / 255, blue: 8 / 255, alpha: 1)
            return (orange, darkInk, .darkInk)
        case .moderate:
            let yellow = isDark
                ? NSColor(srgbRed: 255 / 255, green: 214 / 255, blue: 10 / 255, alpha: 1)
                : NSColor(srgbRed: 240 / 255, green: 192 / 255, blue: 8 / 255, alpha: 1)
            return (yellow, darkInk, .darkInk)
        case .normal, .unavailable:
            let green = isDark
                ? NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : NSColor(srgbRed: 44 / 255, green: 194 / 255, blue: 83 / 255, alpha: 1)
            return (green, darkInk, .darkInk)
        }
    }

    private static func drawStackedText(
        label: String,
        value: String,
        valueColor: NSColor,
        in rect: NSRect,
        centered: Bool = false
    ) {
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: stackedLabelFont,
            .foregroundColor: NSColor.labelColor,
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: stackedValueFont,
            .foregroundColor: valueColor,
        ]

        let labelSize = stackedLabelSizes[label] ?? (label as NSString).size(withAttributes: labelAttrs)
        let labelWidth = min(labelSize.width, rect.width)
        let labelX = centered
            ? rect.minX + (rect.width - labelWidth) / 2
            : rect.maxX - labelWidth
        let labelPoint = NSPoint(
            x: labelX,
            y: rect.height - labelSize.height
        )
        (label as NSString).draw(at: labelPoint, withAttributes: labelAttrs)

        let valueSize = (value as NSString).size(withAttributes: valueAttrs)
        let valueWidth = min(valueSize.width, rect.width)
        let valueX = centered
            ? rect.minX + (rect.width - valueWidth) / 2
            : rect.maxX - valueWidth
        let valuePoint = NSPoint(
            x: valueX,
            y: 0
        )
        (value as NSString).draw(at: valuePoint, withAttributes: valueAttrs)
    }

    private static func drawMiniGraph(
        values: [Double],
        maximum: Double,
        color: NSColor,
        in bounds: NSRect
    ) {
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 2.5, yRadius: 2.5)
        NSColor(white: 0.08, alpha: 0.92).setFill()
        bgPath.fill()

        NSColor(white: 0.35, alpha: 0.9).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 2.5, yRadius: 2.5)
        border.lineWidth = 0.5
        border.stroke()

        guard !values.isEmpty else { return }

        NSGraphicsContext.saveGraphicsState()
        bgPath.addClip()

        let inset: CGFloat = 1
        let plot = bounds.insetBy(dx: inset, dy: inset)
        let maxBars = max(1, Int(plot.width))
        let samples = Array(values.suffix(maxBars))
        let barWidth = plot.width / CGFloat(max(samples.count, 1))
        let safeMaximum = maximum.isFinite && maximum > 0 ? maximum : 1

        color.setFill()
        for (index, value) in samples.enumerated() {
            guard value.isFinite else { continue }
            let clamped = min(max(value, 0), safeMaximum) / safeMaximum
            let barHeight = CGFloat(clamped) * plot.height
            guard barHeight > 0 else { continue }
            let barRect = NSRect(
                x: plot.minX + CGFloat(index) * barWidth,
                y: plot.minY,
                width: max(barWidth, 1),
                height: barHeight
            )
            NSBezierPath(rect: barRect).fill()
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Click & Popover handling

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            if popover.isShown {
                popover.performClose(nil)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        } else {
            togglePopover(relativeTo: sender)
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover(relativeTo: button)
        }
    }

    private func showPopover(relativeTo button: NSStatusBarButton) {
        guard let model else { return }
        model.beginPopoverSession()
        if model.systemHistoryTimestamps.isEmpty {
            Task { await model.sampleOnce(includeProcesses: false) }
        }

        let rootView = MonitorSummaryPopoverView(
            onOpenActivityMonitor: { [weak self] in
                self?.onOpenActivityMonitor?()
            },
            onOpenSettings: { [weak self] in
                self?.onOpenSettings?()
            },
            onClose: { [weak self] in
                self?.popover.performClose(nil)
            },
            onLayoutChange: { [weak self] in
                DispatchQueue.main.async {
                    self?.syncPopoverSize()
                }
            }
        )
        .environment(model)

        let rowCount = max(1, (model.summaryMetrics.count + 1) / 2)
        let minHeight = CGFloat(130 + rowCount * 118)
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        hosting.view.layoutSubtreeIfNeeded()
        let fitting = hosting.view.fittingSize
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: Self.popoverWidth, height: max(fitting.height, minHeight))
        let anchorRect = NSRect(x: 0, y: 2, width: button.bounds.width, height: button.bounds.height)
        popover.show(relativeTo: anchorRect, of: button, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func syncPopoverSize() {
        guard popover.isShown, let hosting = popover.contentViewController, let model else { return }
        hosting.view.invalidateIntrinsicContentSize()
        hosting.view.layoutSubtreeIfNeeded()
        let fitting = hosting.view.fittingSize
        let rowCount = max(1, (model.summaryMetrics.count + 1) / 2)
        let minHeight = CGFloat(130 + rowCount * 118)
        let maxAllowed: CGFloat
        if let screen = statusItem?.button?.window?.screen ?? NSScreen.main {
            maxAllowed = max(440, screen.visibleFrame.height - 28)
        } else {
            maxAllowed = 780
        }
        let targetHeight = min(max(fitting.height, minHeight), maxAllowed)
        if abs(popover.contentSize.height - targetHeight) > 1 {
            popover.contentSize = NSSize(width: Self.popoverWidth, height: targetHeight)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        model?.endPopoverSession()
    }

    // MARK: - Context Menu

    private func buildMenu() {
        menu.delegate = self
        metricHeaderItem.isEnabled = false
        batteryHeaderItem.isEnabled = false
        topProcessItem.isEnabled = false

        menu.addItem(metricHeaderItem)
        menu.addItem(batteryHeaderItem)
        menu.addItem(topProcessItem)
        menu.addItem(.separator())

        let showPopoverItem = NSMenuItem(
            title: "Show Summary Dashboard",
            action: #selector(openSummaryPopover),
            keyEquivalent: ""
        )
        showPopoverItem.target = self
        menu.addItem(showPopoverItem)

        openActivityMonitorItem.target = self
        menu.addItem(openActivityMonitorItem)

        menu.addItem(.separator())

        let metricsItem = NSMenuItem(title: "Metrics", action: nil, keyEquivalent: "")
        let metricsMenu = NSMenu(title: "Metrics")
        metricsMenu.autoenablesItems = false
        for metric in MonitorMetric.allCases {
            let item = NSMenuItem(title: metric.title, action: #selector(toggleMetric(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = metric.rawValue
            metricsMenu.addItem(item)
        }
        metricsMenu.addItem(.separator())
        let allSummaryItem = NSMenuItem(
            title: "All Summary Metrics (6)",
            action: #selector(selectAllSummaryMetrics),
            keyEquivalent: ""
        )
        allSummaryItem.target = self
        metricsMenu.addItem(allSummaryItem)
        metricsItem.submenu = metricsMenu
        menu.addItem(metricsItem)

        let styleItem = NSMenuItem(title: "Display Style", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu(title: "Display Style")
        for style in MonitorDisplayStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(selectDisplayStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            styleMenu.addItem(item)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        colorizeValuesItem.target = self
        menu.addItem(colorizeValuesItem)

        let intervalItem = NSMenuItem(title: "Update Interval", action: nil, keyEquivalent: "")
        let intervalMenu = NSMenu(title: "Update Interval")
        for interval in Self.intervals {
            let label = interval < 1
                ? String(format: "%.1f seconds", interval)
                : "\(Int(interval)) second\(interval == 1 ? "" : "s")"
            let item = NSMenuItem(title: label, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = interval
            intervalMenu.addItem(item)
        }
        intervalItem.submenu = intervalMenu
        menu.addItem(intervalItem)

        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit MenuBarApp", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model else { return }

        let nonBatteryMetrics = model.metrics.filter { $0 != .battery }
        let summaryParts = nonBatteryMetrics.map { metric in
            metric.readout(metric.latestValue(in: model))
        }
        if !summaryParts.isEmpty {
            metricHeaderItem.title = summaryParts.joined(separator: "  ·  ")
            metricHeaderItem.isHidden = false
        } else if !model.batteryInfo.isPresent {
            metricHeaderItem.title = "System Summary"
            metricHeaderItem.isHidden = false
        } else {
            metricHeaderItem.isHidden = true
        }

        if model.batteryInfo.isPresent {
            batteryHeaderItem.title = model.batteryInfo.statusSummary
            batteryHeaderItem.isHidden = false
        } else {
            batteryHeaderItem.isHidden = true
        }

        if model.busiestProcess.isValid {
            topProcessItem.title = String(format: "Busiest: %@ (%.1f%%)", model.busiestProcess.name, model.busiestProcess.value)
            topProcessItem.isHidden = false
        } else {
            topProcessItem.isHidden = true
        }

        openActivityMonitorItem.isHidden = (MonitorAppDelegate.resolveActivityMonitorURL() == nil)

        let enabledSet = Set(model.metrics)
        for item in menu.item(withTitle: "Metrics")?.submenu?.items ?? [] {
            guard let raw = item.representedObject as? String,
                  let metric = MonitorMetric(rawValue: raw) else { continue }
            let isSelected = enabledSet.contains(metric)
            item.state = isSelected ? .on : .off
            if metric == .battery && !model.hasBattery && !isSelected {
                item.title = "Battery (Not Present)"
                item.isEnabled = false
            } else {
                item.title = metric.title
                item.isEnabled = !(isSelected && enabledSet.count <= 1)
            }
        }

        for item in menu.item(withTitle: "Display Style")?.submenu?.items ?? [] {
            item.state = (item.representedObject as? String) == model.displayStyle.rawValue ? .on : .off
        }

        colorizeValuesItem.state = model.colorizePercentageValues ? .on : .off

        for item in menu.item(withTitle: "Update Interval")?.submenu?.items ?? [] {
            if let value = item.representedObject as? TimeInterval {
                item.state = abs(value - model.refreshInterval) < 0.01 ? .on : .off
            }
        }

        pauseItem.title = model.paused ? "Resume Sampling" : "Pause Sampling"

        model.refreshLaunchAtLoginStatus()
        launchAtLoginItem.state = model.launchAtLoginEnabled ? .on : .off
    }

    // MARK: - Actions

    @objc private func openSummaryPopover() {
        guard let button = statusItem?.button else { return }
        showPopover(relativeTo: button)
    }

    @objc private func openActivityMonitor() {
        onOpenActivityMonitor?()
    }

    @objc private func toggleMetric(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let metric = MonitorMetric(rawValue: raw) else { return }
        model?.toggleMetric(metric)
    }

    @objc private func selectAllSummaryMetrics() {
        guard let model else { return }
        let order = model.hasBattery
            ? MonitorMetric.summaryMetrics + [.battery]
            : MonitorMetric.summaryMetrics
        model.setMetricOrder(order)
    }

    @objc private func selectDisplayStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = MonitorDisplayStyle(rawValue: raw) else { return }
        model?.displayStyle = style
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        guard let interval = sender.representedObject as? TimeInterval, let model else { return }
        model.refreshInterval = interval
        if !model.paused {
            model.start()
        }
    }

    @objc private func togglePause() {
        model?.togglePause()
    }

    @objc private func toggleColorizeValues() {
        model?.colorizePercentageValues.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        guard let model else { return }
        let target = !model.launchAtLoginEnabled
        let result = model.setLaunchAtLogin(target)
        if !result.ok {
            let alert = NSAlert()
            alert.messageText = "Could Not Update Launch at Login"
            alert.informativeText = result.message
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openSettings() {
        onOpenSettings?()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func multiTooltip(
        metrics: [MonitorMetric],
        latestByMetric: [MonitorMetric: Double?],
        batteryInfo: BatteryInfo,
        busiest: MonitorTopConsumer,
        paused: Bool
    ) -> String {
        var lines = metrics.map { metric in
            let latest = latestByMetric[metric] ?? nil
            var line = metric.readout(latest, batteryInfo: metric == .battery ? batteryInfo : nil)
            if metric == .cpu, busiest.isValid {
                line += String(format: " — busiest: %@ (%.1f%%)", busiest.name, busiest.value)
            }
            return line
        }
        if paused {
            lines.append("Sampling Paused")
        }
        return lines.joined(separator: "\n")
    }

    private func accessibilityLabel(for metrics: [MonitorMetric], batteryInfo: BatteryInfo) -> String {
        let names = metrics.map { metric -> String in
            if metric == .battery, batteryInfo.isPresent {
                return "\(metric.title) \(Int(batteryInfo.chargePercent.rounded()))% \(batteryInfo.powerState.shortStatusLabel)"
            }
            return metric.title
        }.joined(separator: ", ")
        return "MenuBarApp menu bar widget (\(names))"
    }
}
