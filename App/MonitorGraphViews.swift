//
//  MonitorGraphViews.swift
//  SwiftUI Popover dashboard (Summary graphs + click-to-expand ranked top
//  processes + battery telemetry) and Settings window for MenuBarApp.
//

import AppKit
import ProcexpGraphs
import ProcexpModel
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Process Icon Cache

@MainActor
private final class MonitorProcessIconCache {
    static let shared = MonitorProcessIconCache()

    private var cache: [String: NSImage] = [:]
    private let fallbackIcon: NSImage = {
        let img = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            ?? NSWorkspace.shared.icon(for: .unixExecutable)
        img.size = NSSize(width: 16, height: 16)
        return img
    }()

    func icon(iconPath: String?, executablePath: String?) -> NSImage {
        let key = iconPath ?? executablePath ?? ""
        guard !key.isEmpty else { return fallbackIcon }
        if let cached = cache[key] { return cached }
        if cache.count >= 512 {
            cache.removeAll(keepingCapacity: true)
        }
        let rawImage = NSWorkspace.shared.icon(forFile: key)
        let image = (rawImage.copy() as? NSImage) ?? rawImage
        image.size = NSSize(width: 16, height: 16)
        cache[key] = image
        return image
    }
}

// MARK: - Summary Popover

struct MonitorSummaryPopoverView: View {
    @Environment(MonitorModel.self) private var model

    var onOpenActivityMonitor: () -> Void
    var onOpenSettings: () -> Void
    var onClose: () -> Void
    var onLayoutChange: (() -> Void)? = nil

    @State private var draggingMetric: MonitorMetric?
    @State private var dropTargetMetric: MonitorMetric?

    private var metricRows: [[MonitorMetric]] {
        let items = model.summaryMetrics
        return stride(from: 0, to: items.count, by: 2).map { index in
            Array(items[index..<min(index + 2, items.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            Divider()
            VStack(spacing: 12) {
                ForEach(Array(metricRows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(row) { metric in
                            chartCard(for: metric)
                        }
                        if row.count == 1 {
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
            .padding(.top, 2)

            if let activeMetric = model.activeRankingMetric {
                Divider()
                MonitorRankedProcessesPanel(
                    metric: activeMetric,
                    ranking: model.rankingResult(for: activeMetric),
                    batteryInfo: activeMetric == .battery ? model.batteryInfo : nil,
                    onOpenActivityMonitor: {
                        onClose()
                        onOpenActivityMonitor()
                    },
                    onDismiss: {
                        model.activeRankingMetric = nil
                    }
                )
            }

            Divider()
            footerBar
        }
        .padding(.top, 18)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .frame(width: 540)
        .onChange(of: model.activeRankingMetric) { _, _ in
            onLayoutChange?()
        }
        .onChange(of: model.summaryMetrics.count) { _, _ in
            onLayoutChange?()
        }
    }

    private func chartCard(for metric: MonitorMetric) -> some View {
        let isDragging = draggingMetric == metric
        let isDropTarget = dropTargetMetric == metric && draggingMetric != metric
        let isSelected = model.activeRankingMetric == metric
        let metricColor = Color(.sRGB, red: metric.color.r, green: metric.color.g, blue: metric.color.b, opacity: 1)

        return MonitorGraphPanel(
            metric: metric,
            model: model,
            isSelected: isSelected,
            canvasHeight: 86,
            hoverDisabled: draggingMetric != nil
        )
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(
                    isDropTarget
                        ? Color.accentColor.opacity(0.10)
                        : (isSelected ? metricColor.opacity(0.09) : Color.primary.opacity(0.02))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(
                    isDropTarget
                        ? Color.accentColor
                        : (isSelected ? metricColor.opacity(0.85) : Color.primary.opacity(0.07)),
                    lineWidth: isDropTarget ? 2 : (isSelected ? 1.5 : 1)
                )
        )
        .opacity(isDragging ? 0.45 : 1.0)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .help("Click to list top processes · Drag to swap chart position")
        .onTapGesture {
            model.toggleRankingMetric(metric)
        }
        .onDrag {
            draggingMetric = metric
            return NSItemProvider(object: metric.rawValue as NSString)
        }
        .onDrop(
            of: [UTType.plainText],
            delegate: MonitorChartDropDelegate(
                target: metric,
                draggingMetric: $draggingMetric,
                dropTargetMetric: $dropTargetMetric
            ) { source, target in
                withAnimation(.easeInOut(duration: 0.18)) {
                    model.swapSummaryMetrics(source, target)
                }
            }
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("System Summary")
                .font(.headline)

            statusBadge

            if model.batteryInfo.isPresent {
                batteryHeaderPill
            }

            Spacer(minLength: 4)

            Button {
                model.togglePause()
            } label: {
                Image(systemName: model.paused ? "play.fill" : "pause.fill")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(model.paused ? "Resume Sampling" : "Pause Sampling")

            Button("Activity Monitor") {
                onClose()
                onOpenActivityMonitor()
            }
            .controlSize(.small)

            Button {
                onClose()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Settings…")
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if model.paused {
            Text("Paused")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(Color.orange.opacity(0.14))
                )
        } else {
            let cpuText = MonitorMetric.cpu.compactReadout(MonitorMetric.cpu.latestValue(in: model))
            let memText = MonitorMetric.memory.compactReadout(MonitorMetric.memory.latestValue(in: model))
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text("CPU \(cpuText) · MEM \(memText)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var batteryHeaderPill: some View {
        let info = model.batteryInfo
        let isSelected = model.activeRankingMetric == .battery
        let pctText = info.chargePercent.isFinite ? String(format: "%.0f%%", info.chargePercent) : "—"
        let iconName: String = switch info.powerState {
        case .charging: "bolt.fill"
        case .charged: "powerplug.fill"
        case .pluggedNotCharging: "powerplug"
        case .discharging, .unavailable:
            info.chargePercent >= 75 ? "battery.100percent"
                : (info.chargePercent >= 35 ? "battery.50percent" : "battery.25percent")
        }
        let iconColor: Color = switch info.powerState {
        case .charging: .green
        case .pluggedNotCharging: .orange
        case .charged: .secondary
        case .discharging:
            info.chargePercent < 20 ? .red : .secondary
        case .unavailable: .secondary
        }

        return Button {
            model.toggleRankingMetric(.battery)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(iconColor)
                Text("\(pctText) · \(info.powerState.compactBadgeText)")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.green.opacity(0.18) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.green.opacity(0.75) : Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("\(info.statusSummary)\nClick to inspect battery telemetry & top energy processes")
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if model.busiestProcess.isValid {
                Text(String(format: "Busiest: %@ (%.1f%%)", model.busiestProcess.name, model.busiestProcess.value))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Lightweight background monitor")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("Click chart for top processes · Drag to swap")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Ranked Top Processes & Battery Telemetry Drawer

private struct MonitorRankedProcessesPanel: View {
    let metric: MonitorMetric
    let ranking: ProcessRankingResult
    let batteryInfo: BatteryInfo?
    let onOpenActivityMonitor: () -> Void
    let onDismiss: () -> Void

    private var accentColor: Color {
        Color(.sRGB, red: metric.color.r, green: metric.color.g, blue: metric.color.b, opacity: 1)
    }

    private var maxPrimaryValue: Double {
        max(ranking.items.map(\.primaryValue).max() ?? 1, 0.000_001)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 8, height: 8)
                Text(ranking.title)
                    .font(.subheadline.weight(.semibold))
                if let subtitle = ranking.subtitle {
                    Text("· \(subtitle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Collapse process list")
            }

            if let batteryInfo, batteryInfo.isPresent {
                batteryTelemetryGrid(batteryInfo)
            }

            if ranking.items.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(ranking.emptyReason ?? "No matching process activity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(0.035))
                )
            } else {
                let rowHeight: CGFloat = 25
                let visibleRows = min(ranking.items.count, 6)
                let listHeight = CGFloat(visibleRows) * rowHeight + 8

                ScrollView(.vertical, showsIndicators: ranking.items.count > 6) {
                    VStack(spacing: 0) {
                        ForEach(Array(ranking.items.enumerated()), id: \.element.id) { index, item in
                            MonitorRankedProcessRow(
                                rank: index + 1,
                                item: item,
                                fraction: min(max(item.primaryValue / maxPrimaryValue, 0), 1),
                                accentColor: accentColor,
                                onOpenActivityMonitor: onOpenActivityMonitor
                            )
                            .frame(height: rowHeight)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                }
                .frame(height: listHeight)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.primary.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.primary.opacity(0.07), lineWidth: 1)
                )
            }
        }
    }

    private func batteryTelemetryGrid(_ info: BatteryInfo) -> some View {
        let stateText = info.isLowPowerMode
            ? "\(info.powerState.shortStatusLabel) · LPM"
            : info.powerState.shortStatusLabel

        let powerText: String = {
            if let detail = info.formattedPowerDetail { return detail }
            return info.powerState.isPluggedIn ? "AC Power" : "Battery Power"
        }()

        let healthText: String = {
            var parts: [String] = []
            if let health = info.healthPercent {
                parts.append(String(format: "%.0f%%", health))
            }
            if let maxMAh = info.maxCapacityMAh, let designMAh = info.designCapacityMAh {
                parts.append("\(maxMAh)/\(designMAh) mAh")
            }
            return parts.isEmpty ? "—" : parts.joined(separator: " · ")
        }()

        let fourthLabel = info.formattedTimeRemaining != nil ? "Time" : "Cycles / Voltage"
        let fourthValue: String = {
            if let time = info.formattedTimeRemaining {
                if let cycles = info.cycleCount {
                    return "\(time) · \(cycles) cyc"
                }
                return time
            }
            var parts: [String] = []
            if let cycles = info.cycleCount {
                parts.append("\(cycles) cycles")
            }
            if let mv = info.voltageMV, mv > 0 {
                parts.append(String(format: "%.2f V", Double(mv) / 1000.0))
            }
            return parts.isEmpty ? "—" : parts.joined(separator: " · ")
        }()

        return HStack(spacing: 8) {
            telemetryCell(label: "Power State", value: stateText)
            telemetryCell(label: "Power Draw", value: powerText)
            telemetryCell(label: "Battery Health", value: healthText)
            telemetryCell(label: fourthLabel, value: fourthValue)
        }
    }

    private func telemetryCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

private struct MonitorRankedProcessRow: View {
    let rank: Int
    let item: RankedProcessItem
    let fraction: Double
    let accentColor: Color
    let onOpenActivityMonitor: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            Text("\(rank)")
                .font(.system(size: 11, weight: rank <= 3 ? .bold : .regular).monospacedDigit())
                .foregroundStyle(rank <= 3 ? .primary : .secondary)
                .frame(width: 18, alignment: .trailing)

            Image(nsImage: MonitorProcessIconCache.shared.icon(
                iconPath: item.iconPath,
                executablePath: item.executablePath
            ))
            .resizable()
            .interpolation(.high)
            .frame(width: 15, height: 15)

            Text(item.name)
                .font(.system(size: 12, weight: rank == 1 ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)

            if let secondary = item.secondaryText {
                Text(secondary)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 54, height: 5)
                Capsule()
                    .fill(accentColor.opacity(0.85))
                    .frame(width: max(fraction > 0 ? 3 : 0, 54 * CGFloat(fraction)), height: 5)
            }

            Text(item.formattedValue)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 68, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isHovered ? Color.primary.opacity(0.065) : Color.clear)
        )
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active: isHovered = true
            case .ended: isHovered = false
            }
        }
        .help(rowTooltip)
        .contextMenu {
            Button("Copy Process Name & PID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(item.name) (PID \(item.pid)) — \(item.formattedValue)", forType: .string)
            }
            Button("Copy PID (\(item.pid))") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(item.pid)", forType: .string)
            }
            if let path = item.executablePath, !path.isEmpty {
                Button("Reveal Executable in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            Divider()
            Button("Open Activity Monitor") {
                onOpenActivityMonitor()
            }
        }
    }

    private var rowTooltip: String {
        var lines = ["\(item.name) (PID \(item.pid)) — \(item.formattedValue)"]
        if let path = item.executablePath, !path.isEmpty {
            lines.append(path)
        }
        lines.append("Right-click for actions")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Graph Panel & Hoverable Graph

private struct MonitorChartDropDelegate: DropDelegate {
    let target: MonitorMetric
    @Binding var draggingMetric: MonitorMetric?
    @Binding var dropTargetMetric: MonitorMetric?
    var onSwap: (MonitorMetric, MonitorMetric) -> Void

    func dropEntered(info: DropInfo) {
        if draggingMetric != nil && draggingMetric != target {
            dropTargetMetric = target
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropTargetMetric == target {
            dropTargetMetric = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggingMetric = nil
            dropTargetMetric = nil
        }
        if let source = draggingMetric, source != target {
            onSwap(source, target)
            return true
        }
        guard let provider = info.itemProviders(for: [UTType.plainText]).first else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
            let raw: String?
            if let data = item as? Data {
                raw = String(data: data, encoding: .utf8)
            } else if let str = item as? String {
                raw = str
            } else if let ns = item as? NSString {
                raw = ns as String
            } else {
                raw = nil
            }
            if let raw, let source = MonitorMetric(rawValue: raw), source != target {
                Task { @MainActor in
                    onSwap(source, target)
                }
            }
        }
        return true
    }
}

private struct MonitorGraphPanel: View {
    let metric: MonitorMetric
    let model: MonitorModel
    var isSelected: Bool = false
    var canvasHeight: CGFloat = 86
    var hoverDisabled: Bool = false

    private var values: [Double] { metric.values(in: model) }
    private var current: Double { metric.latestValue(in: model) ?? .nan }
    private var peak: Double { values.filter(\.isFinite).max() ?? .nan }

    private var maxValue: Double {
        switch metric.unit {
        case .percent:
            return 100
        case .bytes, .bytesPerSecond, .watts:
            return peak.isFinite ? Swift.max(peak * 1.15, 1) : 1
        }
    }

    private var swiftColor: Color {
        Color(.sRGB, red: metric.color.r, green: metric.color.g, blue: metric.color.b, opacity: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: isSelected ? "list.number" : "line.3.horizontal")
                    .font(.caption2)
                    .foregroundStyle(isSelected ? swiftColor : Color.secondary.opacity(0.6))
                Text(metric.panelTitle(batteryInfo: model.batteryInfo))
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(metric.unit.format(current))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(swiftColor)
            }
            .fixedSize(horizontal: false, vertical: true)

            MonitorHoverableGraph(
                values: values,
                maxValue: maxValue,
                color: metric.color,
                topConsumers: metric.topConsumers(in: model),
                unit: metric.unit,
                consumerUnit: metric.consumerUnit,
                consumerLabel: metric.consumerLabel,
                timestamps: model.systemHistoryTimestamps.values,
                height: canvasHeight,
                hoverDisabled: hoverDisabled
            )
        }
    }
}

private struct MonitorHoverableGraph: View {
    let values: [Double]
    let maxValue: Double
    let color: RGBA
    var topConsumers: [MonitorTopConsumer] = []
    var unit: MonitorGraphUnit
    var consumerUnit: MonitorGraphUnit
    var consumerLabel: String = "Top"
    var timestamps: [Date] = []
    var height: CGFloat = 86
    var hoverDisabled: Bool = false

    @State private var hoverIndex: Int? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                HistoryGraphRepresentable(
                    series: [values],
                    seriesColors: [color],
                    maxValue: maxValue,
                    gridColor: RGBA(40, 40, 40),
                    backgroundColor: RGBA(12, 12, 12),
                    showGrid: true
                )
                .allowsHitTesting(false)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.black.opacity(0.6), lineWidth: 1)
                )

                if !hoverDisabled, let index = hoverIndex, values.indices.contains(index) {
                    let x = xPosition(for: index, width: geo.size.width)

                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 1, height: geo.size.height)
                        .position(x: x, y: geo.size.height / 2)
                        .allowsHitTesting(false)

                    tooltip(for: index)
                        .fixedSize()
                        .position(tooltipCenter(x: x, size: geo.size))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard !hoverDisabled else {
                    hoverIndex = nil
                    return
                }
                switch phase {
                case .active(let point):
                    let next = index(forX: point.x, width: geo.size.width)
                    if hoverIndex != next {
                        hoverIndex = next
                    }
                case .ended:
                    if hoverIndex != nil {
                        hoverIndex = nil
                    }
                }
            }
            .onChange(of: hoverDisabled) { _, disabled in
                if disabled { hoverIndex = nil }
            }
        }
        .frame(height: height)
    }

    private func index(forX x: CGFloat, width: CGFloat) -> Int {
        guard values.count > 1, width > 0 else { return values.isEmpty ? 0 : values.count - 1 }
        let fraction = Swift.min(Swift.max(x / width, 0), 1)
        return Int((fraction * CGFloat(values.count - 1)).rounded())
    }

    private func xPosition(for index: Int, width: CGFloat) -> CGFloat {
        guard values.count > 1 else { return width }
        return width * CGFloat(index) / CGFloat(values.count - 1)
    }

    private var tooltipWidth: CGFloat {
        (consumerLabel == "Top" || consumerLabel == "Top Power" || consumerLabel == "Top Disk I/O") ? 164 : 230
    }

    private func tooltipCenter(x: CGFloat, size: CGSize) -> CGPoint {
        let halfWidth = tooltipWidth / 2 + 4
        let offset: CGFloat = x < size.width / 2 ? halfWidth + 8 : -(halfWidth + 8)
        let px = Swift.min(Swift.max(x + offset, halfWidth), size.width - halfWidth)
        return CGPoint(x: px, y: 36)
    }

    @ViewBuilder
    private func tooltip(for index: Int) -> some View {
        let value = values[index]
        let consumer = topConsumers.indices.contains(index) ? topConsumers[index] : nil

        VStack(alignment: .leading, spacing: 2) {
            Text(timestampText(for: index))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(unit.format(value))
                .font(.caption)
                .monospacedDigit()
            if let consumer, consumer.isValid {
                Divider()
                Text("\(consumerLabel): \(consumer.name)")
                    .font(.caption2)
                    .lineLimit(1)
                Text(consumerUnit.format(consumer.value))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .frame(width: tooltipWidth, alignment: .leading)
        .foregroundStyle(.primary)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
    }

    private func timestampText(for index: Int) -> String {
        guard let date = timestamp(for: index) else { return "—" }
        return Self.timeFormatter.string(from: date)
    }

    private func timestamp(for index: Int) -> Date? {
        guard !values.isEmpty, !timestamps.isEmpty else { return nil }
        let offsetFromNewest = values.count - 1 - index
        let timestampIndex = timestamps.count - 1 - offsetFromNewest
        return timestamps.indices.contains(timestampIndex) ? timestamps[timestampIndex] : nil
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()
}

// MARK: - Settings Window View

struct MonitorSettingsView: View {
    private enum OrderTarget: String, CaseIterable, Identifiable {
        case menuBar = "Menu Bar"
        case popover = "Popover Charts"
        var id: String { rawValue }
    }

    @Environment(MonitorModel.self) private var model
    @State private var launchFeedback: String?
    @State private var orderTarget: OrderTarget = .menuBar

    private static let intervals: [TimeInterval] = [0.5, 1, 2, 5, 10]

    private var activeMetrics: [MonitorMetric] {
        orderTarget == .menuBar ? model.metrics : model.summaryMetrics
    }

    private var availableMetrics: [MonitorMetric] {
        let enabled = Set(activeMetrics)
        return MonitorMetric.allCases.filter { metric in
            guard !enabled.contains(metric) else { return false }
            if metric == .battery && !model.hasBattery { return false }
            return true
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Form {
                Section {
                    Picker("Update interval:", selection: $model.refreshInterval) {
                        ForEach(Self.intervals, id: \.self) { value in
                            Text(Self.intervalLabel(for: value)).tag(value)
                        }
                    }
                    .onChange(of: model.refreshInterval) {
                        if !model.paused { model.start() }
                    }

                    Picker("Display style:", selection: $model.displayStyle) {
                        ForEach(MonitorDisplayStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }

                    Toggle("Colorize percentage values by status", isOn: $model.colorizePercentageValues)

                    Toggle(
                        "Launch at Login (LaunchAgent)",
                        isOn: Binding(
                            get: { model.launchAtLoginEnabled },
                            set: { enabled in
                                let result = model.setLaunchAtLogin(enabled)
                                launchFeedback = result.message
                            }
                        )
                    )
                    if let launchFeedback {
                        Text(launchFeedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("", selection: $orderTarget) {
                        ForEach(OrderTarget.allCases) { target in
                            Text(target.rawValue).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)

                    Spacer()
                }

                Text(orderTarget == .menuBar
                     ? "Choose which metrics appear in the menu bar. Drag or use arrows to reorder enabled items."
                     : "Choose which charts appear in the Popover and drag or use arrows to reorder them (you can also drag cards directly inside the Popover).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                List {
                    Section("Enabled") {
                        ForEach(Array(activeMetrics.enumerated()), id: \.element) { idx, metric in
                            HStack(spacing: 10) {
                                Toggle(isOn: Binding(
                                    get: { true },
                                    set: { _ in toggleActiveMetric(metric) }
                                )) {
                                    metricLabel(metric)
                                }
                                .toggleStyle(.checkbox)
                                .disabled(activeMetrics.count <= 1)

                                Spacer()

                                Button {
                                    moveActiveMetrics(fromOffsets: IndexSet(integer: idx), toOffset: idx - 1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)
                                .help("Move Up")

                                Button {
                                    moveActiveMetrics(fromOffsets: IndexSet(integer: idx), toOffset: idx + 2)
                                } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx >= activeMetrics.count - 1)
                                .help("Move Down")
                            }
                            .padding(.vertical, 2)
                        }
                        .onMove(perform: moveActiveMetrics)
                    }

                    if !availableMetrics.isEmpty {
                        Section("Available") {
                            ForEach(availableMetrics) { metric in
                                Toggle(isOn: Binding(
                                    get: { false },
                                    set: { _ in toggleActiveMetric(metric) }
                                )) {
                                    metricLabel(metric)
                                }
                                .toggleStyle(.checkbox)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .frame(minHeight: 165)

                HStack {
                    Button(orderTarget == .menuBar && model.hasBattery ? "All Summary + Battery" : "All Summary (6)") {
                        if orderTarget == .menuBar {
                            let all = model.hasBattery
                                ? MonitorMetric.summaryMetrics + [.battery]
                                : MonitorMetric.summaryMetrics
                            model.setMetricOrder(all)
                        } else {
                            model.setSummaryMetricOrder(MonitorMetric.summaryMetrics)
                        }
                    }
                    Spacer()
                    Button("Restore Defaults") {
                        if orderTarget == .menuBar {
                            model.refreshInterval = 1.0
                            model.displayStyle = .valueOnly
                            model.colorizePercentageValues = true
                            model.setMetricOrder(MonitorMetric.defaultMetrics(hasBattery: model.hasBattery))
                            if !model.paused { model.start() }
                        } else {
                            model.setSummaryMetricOrder(MonitorMetric.summaryMetrics)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .frame(width: 500, height: 495)
        .onAppear {
            model.refreshLaunchAtLoginStatus()
        }
    }

    private func metricLabel(_ metric: MonitorMetric) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(.sRGB, red: metric.color.r, green: metric.color.g, blue: metric.color.b, opacity: 1))
                .frame(width: 9, height: 9)
            Text(metric.title)
            Text(metric.shortLabel)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }
    }

    private func toggleActiveMetric(_ metric: MonitorMetric) {
        if orderTarget == .menuBar {
            model.toggleMetric(metric)
        } else {
            model.toggleSummaryMetric(metric)
        }
    }

    private func moveActiveMetrics(fromOffsets source: IndexSet, toOffset destination: Int) {
        if orderTarget == .menuBar {
            model.moveMetrics(fromOffsets: source, toOffset: destination)
        } else {
            model.moveSummaryMetrics(fromOffsets: source, toOffset: destination)
        }
    }

    private static func intervalLabel(for value: TimeInterval) -> String {
        value < 1
            ? String(format: "%.1f seconds", value)
            : "\(Int(value)) second\(value == 1 ? "" : "s")"
    }
}
