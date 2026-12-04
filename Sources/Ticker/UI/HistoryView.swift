import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

final class HistoryModel: ObservableObject {
    var onSelection: ((String, Int) -> Void)?
    @Published var metric = "cpu.usage" { didSet { if metric != oldValue { onSelection?(metric, window) } } }
    @Published var window = 60 { didSet { if window != oldValue { onSelection?(metric, window) } } }
    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published private(set) var allowedKeySet: Set<String> = []
    @Published var snapshot: HistorySnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    func update(_ history: HistorySnapshot) {
        guard metric == history.requested, window == history.window else { return }
        if keys != history.keys {
            keys = history.keys
            allowedKeySet = Set(history.keys)
        }
        snapshot = history
        if metric != history.metric { metric = history.metric }
    }
}

private func formattedDuration(_ seconds: Int) -> String {
    L10n.duration(seconds)
}

enum HistoryTextMetrics {
    private static let windowFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    private static let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
    @MainActor private static var windowWidths: [String: CGFloat] = [:]
    @MainActor private static var axisWidths: [String: CGFloat] = [:]

    @MainActor static func clearCache() {
        windowWidths.removeAll()
        axisWidths.removeAll()
    }

    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    @MainActor static func windowPillWidth(_ text: String) -> CGFloat {
        if let cached = windowWidths[text] { return cached }
        let w = measure(text, font: windowFont) + 14
        if windowWidths.count >= 64 { windowWidths.removeAll(keepingCapacity: true) }
        windowWidths[text] = w
        return w
    }

    @MainActor static func axisLabelWidth(_ text: String) -> CGFloat {
        if let cached = axisWidths[text] { return cached }
        let w = measure(text, font: axisFont)
        if axisWidths.count >= 128 { axisWidths.removeAll(keepingCapacity: true) }
        axisWidths[text] = w
        return w
    }
}

struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    let originMetric: String?
    let metricNamespace: Namespace.ID
    let onReturnToMetrics: (() -> Void)?
    @Namespace private var windowNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    private enum WindowBarLayout {
        case inline
        case fullWidth
        case scrollable
    }

    private var windowBarLayout: WindowBarLayout {
        let widths = model.windows.map { HistoryTextMetrics.windowPillWidth(formattedDuration($0)) }
        let gaps = CGFloat(max(0, widths.count - 1)) * 2 + 4
        let total = widths.reduce(0, +) + gaps
        if model.windows.count <= 3 && total <= 172 {
            return .inline
        }
        let maxPill = widths.max() ?? 0
        if model.windows.count <= 6 && (maxPill * CGFloat(model.windows.count) + gaps) <= 384 {
            return .fullWidth
        }
        return .scrollable
    }

    var body: some View {
        let barLayout = windowBarLayout
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let onReturnToMetrics {
                        Button(action: onReturnToMetrics) {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L("概览"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help(L("返回概览 (⌘[)"))
                        .keyboardShortcut("[", modifiers: .command)
                    }
                    if !model.keys.isEmpty {
                        CategorizedMetricPicker(
                            label: L("指标"),
                            selection: $model.metric,
                            includeCores: true,
                            allowedKeys: model.allowedKeySet
                        )
                        .equatable()
                        .labelsHidden()
                        .frame(maxWidth: barLayout == .inline ? (onReturnToMetrics != nil ? 142 : 172) : 210)
                    }
                    Spacer(minLength: 4)
                    if let snapshot = model.snapshot, !snapshot.points.isEmpty {
                        Button {
                            exportCSV(snapshot)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(TickerButtonStyle())
                        .help(L("导出当前历史数据为 CSV"))
                    }
                    if barLayout == .inline {
                        windowBar(layout: .inline)
                    }
                }

                if barLayout != .inline {
                    windowBar(layout: barLayout)
                }
            }

            if let snapshot = model.snapshot, snapshot.metric == model.metric, snapshot.window == model.window {
                HistoryPlot(
                    snapshot: snapshot,
                    matchedFromOverview: originMetric == model.metric,
                    metricNamespace: metricNamespace
                )
            } else {
                EmptyStateView(
                    icon: "chart.xyaxis.line",
                    title: L("正在加载历史采样…"),
                    detail: L("正在收集数据点，请稍候")
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func windowBar(layout: WindowBarLayout) -> AnyView {
        switch layout {
        case .inline:
            return AnyView(WindowButtonsStrip(windows: model.windows, selection: $model.window, expand: false, namespace: windowNamespace)
                .padding(2)
                .background(SegmentSurface(radius: 8))
                .fixedSize(horizontal: true, vertical: false))

        case .fullWidth:
            return AnyView(WindowButtonsStrip(windows: model.windows, selection: $model.window, expand: true, namespace: windowNamespace)
                .padding(2)
                .frame(maxWidth: .infinity)
                .background(SegmentSurface(radius: 8)))

        case .scrollable:
            return AnyView(ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    WindowButtonsStrip(windows: model.windows, selection: $model.window, expand: false, namespace: windowNamespace)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                }
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 10)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 14)
                    }
                )
                .onChange(of: model.window) { _, next in
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .background(SegmentSurface(radius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
        }
    }

    private func exportCSV(_ snapshot: HistorySnapshot) {
        let panel = NSSavePanel()
        panel.title = L("导出历史数据")
        panel.allowedContentTypes = [.commaSeparatedText]
        let safeMetric = snapshot.metric.replacingOccurrences(of: ".", with: "-")
        panel.nameFieldStringValue = "ticker-\(safeMetric)-\(snapshot.window)s.csv"
        panel.canCreateDirectories = true

        let writeFile: (URL) -> Void = { url in
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            var csv = "timestamp,metric,value,min,max\n"
            csv.reserveCapacity(snapshot.points.count * 52)
            for p in snapshot.points {
                let wall = snapshot.wallTimestamp - (snapshot.timestamp - p.timestamp)
                let ts = iso.string(from: Date(timeIntervalSince1970: wall))
                csv += "\(ts),\(snapshot.metric),\(p.value),\(p.min),\(p.max)\n"
            }
            try? csv.write(to: url, atomically: true, encoding: .utf8)
        }

        if let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.level != .statusBar }) {
            panel.beginSheetModal(for: hostWindow) { response in
                if response == .OK, let url = panel.url { writeFile(url) }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let url = panel.url { writeFile(url) }
        }
    }

}

private struct WindowButtonsStrip: View {
    let windows: [Int]
    @Binding var selection: Int
    let expand: Bool
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(windows, id: \.self) { seconds in
                let active = selection == seconds
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        selection = seconds
                    }
                } label: {
                    Text(formattedDuration(seconds))
                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(expand ? 0.85 : 1)
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, expand ? 4 : 7)
                        .padding(.vertical, 4)
                        .frame(maxWidth: expand ? .infinity : nil)
                        .fixedSize(horizontal: !expand, vertical: true)
                        .background {
                            if active {
                                SegmentSurface(radius: 6, selected: true)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "history-window-pill", in: namespace)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .id(seconds)
            }
        }
    }
}

private struct AxisScale {
    let min: Double
    let max: Double
    let ticks: [(value: Double, label: String)]

    static func isDiscreteMetric(_ key: String) -> Bool {
        key == "mem.pressure" || key == "battery.state"
    }

    static func make(key: String, low: Double, high: Double) -> AxisScale {
        if key == "mem.pressure" {
            return AxisScale(min: 1, max: 4, ticks: L10n.pressureAxisTicks())
        }
        if key == "battery.state" {
            return AxisScale(min: 0, max: 2, ticks: L10n.batteryStateAxisTicks())
        }

        // Load average (dimensionless)
        if key == "cpu.load1" || key == "cpu.load5" || key == "cpu.load15" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "", minTop: 2, hardMax: nil)
        }

        // Signed battery wattage: anchor to 0 when single-sided, keep 0 on an exact gridline when crossing.
        if key == "battery.watt" {
            if low >= 0 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
            }
            if high <= 0 {
                let mirrored = zeroAnchored(low: 0, high: -low, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
                let ticks = mirrored.ticks.reversed().map { tick in
                    let v = tick.value == 0 ? 0.0 : -tick.value
                    return (value: v, label: formatTick(v, step: mirrored.max / Double(Swift.max(1, mirrored.ticks.count - 1)), unit: "W"))
                }
                return AxisScale(min: -mirrored.max, max: 0, ticks: ticks)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "W", minSpan: 2, hardMin: nil, hardMax: nil)
        }

        // Percentage metrics (0% .. 100%)
        if key == "cpu.usage" || key == "cpu.user" || key == "cpu.system" || key == "gpu.usage" || key == "mem.pct" || key == "battery.pct" || key == "battery.health" || key.hasPrefix("cpu.core.") {
            if key == "battery.health" {
                return banded(low: low, high: high, unitScale: 1, unit: "%", minSpan: 4, hardMin: 0, hardMax: 105)
            }
            if high > 75 {
                let values = [0.0, 25.0, 50.0, 75.0, 100.0]
                return AxisScale(min: 0, max: 100, ticks: values.map { ($0, "\(Int($0))%") })
            }
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "%", minTop: 20, hardMax: 100)
        }

        if key == "battery.cycles" {
            return banded(low: low, high: high, unitScale: 1, unit: "", minSpan: 4, hardMin: 0, hardMax: nil)
        }
        if key == "battery.time" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "m", minTop: 60, hardMax: nil)
        }
        if key == "battery.adapter" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 20, hardMax: nil)
        }
        if key == "battery.maxCap" || key == "battery.designCap" {
            return banded(low: low, high: high, unitScale: 1, unit: "mAh", minSpan: 100, hardMin: 0, hardMax: nil)
        }

        // Non-negative compute power metrics
        if key == "power.total" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.2, hardMax: nil)
        }
        if key == "cpu.power" || key == "gpu.power" || key == "ane.power" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "mW", minTop: 100, hardMax: nil)
        }

        // Network throughput (base-1000 starting at K/s)
        if key == "net.up" || key == "net.down" {
            let (scale, unit) = networkUnit(for: Swift.max(high * 1.06, 1000))
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Disk throughput (base-1000 starting at B/s)
        if key == "disk.io" || key == "disk.read" || key == "disk.write" {
            let (scale, unit) = byteUnit(for: Swift.max(high * 1.06, 1000), suffix: "/s")
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Fan speed (RPM)
        if key.hasPrefix("fan.") {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "RPM", minTop: 1000, hardMax: nil)
        }

        // Temperature (°C): narrow band around observed readings
        if key.hasPrefix("temp.") || key == "battery.temp" {
            return banded(low: low, high: high, unitScale: 1, unit: "°C", minSpan: 4, hardMin: 0, hardMax: nil)
        }

        // CPU / GPU frequency (MHz)
        if key.hasPrefix("cpu.freq") || key == "gpu.freq" {
            if low <= high * 0.25 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "MHz", minTop: 500, hardMax: nil)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "MHz", minSpan: 200, hardMin: 0, hardMax: nil)
        }

        // Byte capacities (memory, swap, disk.free, disk.physicalFree, disk.purgeable, disk.total)
        let peak = Swift.max(abs(low), abs(high))
        let (scale, unit) = byteUnit(for: Swift.max(peak, 1000), suffix: "")
        if (key == "swap.used" || key == "disk.purgeable") && low <= high * 0.2 {
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }
        let minSpan = Swift.max(0.4, (peak / scale) * 0.002)
        return banded(low: low, high: high, unitScale: scale, unit: unit, minSpan: minSpan, hardMin: 0, hardMax: nil)
    }

    private static func networkUnit(for bytesPerSec: Double) -> (Double, String) {
        let units = ["K/s", "M/s", "G/s", "T/s", "P/s", "E/s"]
        var divisor = 1000.0
        var index = 0
        while bytesPerSec >= 999.5 * divisor, index < units.count - 1 {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index])
    }

    private static func byteUnit(for bytes: Double, suffix: String) -> (Double, String) {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var divisor = 1.0
        var index = 0
        while bytes >= 1000 * divisor, index + 1 < units.count {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index] + suffix)
    }

    private static func candidateNiceSteps(around target: Double) -> [Double] {
        guard target > 0, target.isFinite else { return [1] }
        let baseExp = floor(log10(target))
        let bases = [1.0, 2.0, 2.5, 5.0]
        var result: [Double] = []
        result.reserveCapacity(12)
        for offset in -1...1 {
            let mag = pow(10.0, baseExp + Double(offset))
            for b in bases { result.append(b * mag) }
        }
        return result
    }

    private static func zeroAnchored(low: Double, high: Double, unitScale: Double, unit: String,
                                     minTop: Double, hardMax: Double?) -> AxisScale {
        let scaledHigh = Swift.max(0, high / unitScale)
        var rawTop = Swift.max(scaledHigh * 1.06, minTop)
        if let hardMax { rawTop = Swift.min(rawTop, hardMax / unitScale) }

        let candidates = candidateNiceSteps(around: rawTop / 4)
        var chosenStep = candidates.first { $0 >= rawTop / 4 } ?? 1
        var chosenCount = Swift.max(2, Int(ceil((rawTop - 1e-12) / chosenStep)))
        for step in candidates {
            let count = Swift.max(2, Int(ceil((rawTop - 1e-12) / step)))
            let top = step * Double(count)
            if let hardMax, top > (hardMax / unitScale) + 1e-9 { continue }
            if (3...5).contains(count) {
                chosenStep = step
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: 0, max: Double(chosenCount) * chosenStep * unitScale, ticks: ticks)
    }

    private static func banded(low: Double, high: Double, unitScale: Double, unit: String,
                               minSpan: Double, hardMin: Double?, hardMax: Double?) -> AxisScale {
        var sLow = low / unitScale
        var sHigh = high / unitScale
        let span = sHigh - sLow
        if span < minSpan {
            let mid = (sLow + sHigh) * 0.5
            sLow = mid - minSpan * 0.5
            sHigh = mid + minSpan * 0.5
        } else {
            sLow -= span * 0.08
            sHigh += span * 0.08
        }
        if let hardMin { sLow = Swift.max(hardMin / unitScale, sLow) }
        if let hardMax { sHigh = Swift.min(hardMax / unitScale, sHigh) }

        let rawSpan = Swift.max(sHigh - sLow, minSpan)
        let candidates = candidateNiceSteps(around: rawSpan / 4)
        var chosenStep = candidates.first { $0 >= rawSpan / 4 } ?? 1
        var axisLow = floor((sLow + 1e-12) / chosenStep) * chosenStep
        var axisHigh = ceil((sHigh - 1e-12) / chosenStep) * chosenStep
        if let hardMin { axisLow = Swift.max(hardMin / unitScale, axisLow) }
        if let hardMax { axisHigh = Swift.min(hardMax / unitScale, axisHigh) }
        var chosenCount = Swift.max(2, Int(((axisHigh - axisLow) / chosenStep).rounded()))

        for step in candidates {
            var lo = floor((sLow + 1e-12) / step) * step
            var hi = ceil((sHigh - 1e-12) / step) * step
            if let hardMin { lo = Swift.max(hardMin / unitScale, lo) }
            if let hardMax { hi = Swift.min(hardMax / unitScale, hi) }
            let count = Int(((hi - lo) / step).rounded())
            if (3...5).contains(count) {
                chosenStep = step
                axisLow = lo
                axisHigh = hi
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = axisLow + Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: axisLow * unitScale, max: axisHigh * unitScale, ticks: ticks)
    }

    private static func formatTick(_ value: Double, step: Double, unit: String) -> String {
        let cleaned = abs(value) < 1e-9 ? 0.0 : value
        let digits: Int
        let s = abs(step)
        if abs(s - s.rounded()) < 1e-6 { digits = 0 }
        else if abs(s * 10 - (s * 10).rounded()) < 1e-6 { digits = 1 }
        else { digits = 2 }

        let factor = digits == 0 ? 1 : digits == 1 ? 10 : 100
        let magnitude = (abs(cleaned) * Double(factor)).rounded()
        guard magnitude < Double(Int.max) else {
            return unit.isEmpty ? String(cleaned) : "\(cleaned) \(unit)"
        }
        let scaled = Int(magnitude)
        var text = (cleaned < 0 && scaled != 0 ? "−" : "") + String(scaled / factor)
        if digits > 0 {
            let rem = scaled % factor
            text += (digits == 2 && rem < 10 ? ".0" : ".") + String(rem)
        }
        if unit == "%" || unit == "°C" { return text + unit }
        return unit.isEmpty ? text : text + " " + unit
    }
}

private enum TimeAxisFormat {
    static let hms: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    static let hm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    static let md: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f
    }()
    static let mdHm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    struct Tick {
        let timestamp: Double
        let label: String
        let emphasized: Bool
    }

    static func ticks(end: Double, wallEnd: Double, span: Double, plotWidth: CGFloat) -> [Tick] {
        guard span > 0, plotWidth > 20 else { return [] }
        let start = end - span
        let wallStart = wallEnd - span
        let maxTicks = max(2, min(6, Int(plotWidth / 56)))

        // Short live windows (<= 90s): use stable relative offsets so labels don't jitter every second.
        if span <= 90 {
            let candidates = [10.0, 15.0, 20.0, 30.0, 60.0]
            let step = candidates.first { span / $0 <= Double(maxTicks) } ?? 30.0
            var result: [Tick] = []
            var offset = floor(span / step) * step
            while offset > step * 0.35 {
                let ts = end - offset
                if ts >= start - 1e-6 {
                    result.append(Tick(timestamp: ts, label: L10n.relativeOffset(Int(offset.rounded())), emphasized: false))
                }
                offset -= step
            }
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            return result
        }

        let calendar = Calendar.current
        // Medium windows (> 90s .. <= 36h): align to local clock minute/hour boundaries.
        if span <= 36 * 3600 {
            let candidates: [Double] = [60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200]
            let step = candidates.first { span / $0 <= Double(maxTicks) } ?? 43200
            let startDate = Date(timeIntervalSince1970: wallStart)
            let dayStart = calendar.startOfDay(for: startDate).timeIntervalSince1970
            let firstIdx = ceil((wallStart - dayStart) / step)
            var wallTick = dayStart + firstIdx * step
            let showDayBoundary = span > 12 * 3600
            var result: [Tick] = []
            while wallTick <= wallEnd - step * 0.25 {
                let mono = end - (wallEnd - wallTick)
                let date = Date(timeIntervalSince1970: wallTick)
                let comps = calendar.dateComponents([.hour, .minute], from: date)
                let isMidnight = (comps.hour == 0 && comps.minute == 0)
                let label = (showDayBoundary && isMidnight) ? md.string(from: date) : hm.string(from: date)
                result.append(Tick(timestamp: mono, label: label, emphasized: showDayBoundary && isMidnight))
                wallTick += step
            }
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            return result
        }

        // Multi-day windows (> 36h .. 90d): align to local calendar midnight (00:00).
        let days = span / 86400
        let daySteps = [1, 2, 3, 5, 7, 10, 15, 30]
        let dayStep = daySteps.first { days / Double($0) <= Double(maxTicks) } ?? 30
        let startDay = calendar.startOfDay(for: Date(timeIntervalSince1970: wallStart))
        var cursor = startDay
        if cursor.timeIntervalSince1970 < wallStart {
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor.addingTimeInterval(86400)
        }
        // Align multi-day steps backward from today's midnight so "today" and recent days stay crisp.
        if dayStep > 1 {
            let todayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: wallEnd))
            var anchors: [Date] = []
            var d = todayStart
            while d.timeIntervalSince1970 >= wallStart {
                anchors.append(d)
                guard let prev = calendar.date(byAdding: .day, value: -dayStep, to: d) else { break }
                d = prev
            }
            var result = anchors.reversed().map { date -> Tick in
                let mono = end - (wallEnd - date.timeIntervalSince1970)
                return Tick(timestamp: mono, label: md.string(from: date), emphasized: true)
            }
            if let last = result.last, (end - last.timestamp) / span > 0.14 {
                result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            }
            return result
        }

        var result: [Tick] = []
        while cursor.timeIntervalSince1970 <= wallEnd {
            let wt = cursor.timeIntervalSince1970
            let mono = end - (wallEnd - wt)
            result.append(Tick(timestamp: mono, label: md.string(from: cursor), emphasized: true))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        if let last = result.last, (end - last.timestamp) / span > 0.16 {
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
        }
        return result
    }

    static func hoverTime(pointTimestamp: Double, snapshot: HistorySnapshot, effectiveSpan: Double) -> String {
        let wallTime = snapshot.wallTimestamp - (snapshot.timestamp - pointTimestamp)
        let nowDate = Date(timeIntervalSince1970: snapshot.wallTimestamp)
        let calendar = Calendar.current

        if snapshot.bucketSeconds >= 300 {
            let bucket = snapshot.bucketSeconds
            let bucketStart = floor(wallTime / bucket) * bucket
            let bucketEnd = min(snapshot.wallTimestamp, bucketStart + bucket)
            let startDate = Date(timeIntervalSince1970: bucketStart)
            let endDate = Date(timeIntervalSince1970: bucketEnd)
            let sameDay = calendar.isDate(startDate, inSameDayAs: nowDate)
            let range = "\(hm.string(from: startDate))–\(hm.string(from: endDate))"
            if sameDay {
                return effectiveSpan > 86400 ? L10n.todayPrefix(range) : range
            }
            return "\(md.string(from: startDate)) \(range)"
        }

        let date = Date(timeIntervalSince1970: wallTime)
        if effectiveSpan <= 3600 {
            return hms.string(from: date)
        }
        if calendar.isDate(date, inSameDayAs: nowDate) {
            return L10n.todayPrefix(hm.string(from: date))
        }
        return mdHm.string(from: date)
    }

    static func resolutionBadge(bucketSeconds: Double, count: Int) -> String {
        L10n.resolutionBadge(bucketSeconds: bucketSeconds, count: count)
    }
}

private struct HistoryPlot: View {
    let snapshot: HistorySnapshot
    private var key: String { snapshot.metric }
    private var seconds: Int { snapshot.window }
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID

    @State private var fitToData = false
    private var tint: Color { TickerMeta.metricColor(for: key) }

    private struct ChartGeometry {
        let padTop: CGFloat = 10
        let padBottom: CGFloat = 20
        let padRight: CGFloat = 8
        let axisGap: CGFloat = 8
        let axisWidth: CGFloat

        var plotLeft: CGFloat { axisWidth + axisGap }
        func plotWidth(for totalWidth: CGFloat) -> CGFloat { max(1, totalWidth - plotLeft - padRight) }
        func plotHeight(for totalHeight: CGFloat) -> CGFloat { max(1, totalHeight - padTop - padBottom) }

        func x(_ timestamp: Double, width: CGFloat, end: Double, span: Double) -> CGFloat {
            let fraction = span > 0 ? 1 - (end - timestamp) / span : 1
            return plotLeft + min(max(fraction, 0), 1) * plotWidth(for: width)
        }

        func y(_ value: Double, height: CGFloat, axis: AxisScale) -> CGFloat {
            let span = axis.max - axis.min
            let fraction = span > 0 ? (axis.max - value) / span : 0.5
            return padTop + min(max(fraction, 0), 1) * plotHeight(for: height)
        }

        func position(_ point: MetricPoint, size: CGSize, axis: AxisScale, end: Double, span: Double) -> CGPoint {
            CGPoint(x: x(point.timestamp, width: size.width, end: end, span: span),
                    y: y(point.value, height: size.height, axis: axis))
        }
    }

    var body: some View {
        let samples = snapshot.points
        if let first = samples.first, let last = samples.last {
            let stats = computeStats(samples)
            let axis = AxisScale.make(key: key, low: stats.low, high: stats.high)
            let maxLabelWidth = axis.ticks.reduce(CGFloat(28)) { acc, tick in
                max(acc, HistoryTextMetrics.axisLabelWidth(tick.label))
            }
            let geom = ChartGeometry(axisWidth: min(max(maxLabelWidth, 30), 76))

            let spanSeconds = max(0, Int((last.timestamp - first.timestamp).rounded()))
            let isSparse = seconds > 60 && samples.count >= 2 && Double(spanSeconds) < Double(seconds) * 0.6
            let activeFit = isSparse && fitToData
            let effectiveSpan = activeFit
                ? max(10, (snapshot.timestamp - first.timestamp) * 1.05)
                : Double(max(1, seconds))

            InteractivePlot(
                snapshot: snapshot,
                hasAnySpread: stats.hasSpread,
                last: last,
                geom: geom,
                axis: axis,
                averageValue: stats.average,
                average: MetricFormat.display(key, stats.average),
                minimum: MetricFormat.display(key, stats.low),
                maximum: MetricFormat.display(key, stats.high),
                spanSeconds: spanSeconds,
                effectiveSpan: effectiveSpan,
                isSparse: isSparse,
                fitToData: $fitToData,
                matchedFromOverview: matchedFromOverview,
                metricNamespace: metricNamespace,
                chart: AnyView(GeometryReader { geo in
                    chartCanvas(samples: samples, axis: axis, geom: geom, size: geo.size,
                                effectiveSpan: effectiveSpan, averageValue: stats.average,
                                showRecordingStart: !activeFit)
                })
            )
            .onChange(of: seconds) { _, _ in fitToData = false }
            .onChange(of: key) { _, _ in fitToData = false }
        } else {
            EmptyStateView(
                icon: "clock.arrow.circlepath",
                title: L("当前窗口暂无采样数据"),
                detail: L("可切换更短窗口或等待新数据写入")
            )
        }
    }

    private func computeStats(_ samples: [MetricPoint]) -> (low: Double, high: Double, average: Double, hasSpread: Bool) {
        var hasSpread = false
        var lo = samples[0].min
        var hi = samples[0].max
        var weightedSum = 0.0
        var totalWeight = 0.0
        let maxGapWeight = max(snapshot.bucketSeconds, 10)
        for i in samples.indices {
            let p = samples[i]
            if p.hasSpread { hasSpread = true }
            if p.min < lo { lo = p.min }
            if p.max > hi { hi = p.max }
            let weight: Double
            if i > 0 && samples[i - 1].segment == p.segment {
                let dt = p.timestamp - samples[i - 1].timestamp
                weight = dt > 0 ? min(dt, maxGapWeight * 2) : 1
            } else {
                weight = min(snapshot.bucketSeconds, maxGapWeight)
            }
            weightedSum += p.value * weight
            totalWeight += weight
        }
        let avg = totalWeight > 0 ? weightedSum / totalWeight : samples[0].value
        return (lo, hi, avg, hasSpread)
    }

    private func chartCanvas(samples: [MetricPoint], axis: AxisScale, geom: ChartGeometry,
                             size: CGSize, effectiveSpan: Double, averageValue: Double,
                             showRecordingStart: Bool) -> some View {
        let plotLeft = geom.plotLeft
        let plotWidth = geom.plotWidth(for: size.width)
        let plotHeight = geom.plotHeight(for: size.height)
        let plotRight = plotLeft + plotWidth
        let plotBottom = geom.padTop + plotHeight
        let areaBaselineY = axis.min < 0 ? geom.y(0, height: size.height, axis: axis) : plotBottom
        let renderSamples = prepareRenderSeries(samples: samples, plotWidth: plotWidth, span: effectiveSpan)
        let renderSecondary = snapshot.secondaryPoints.isEmpty ? [] : prepareRenderSeries(samples: snapshot.secondaryPoints, plotWidth: plotWidth, span: effectiveSpan)
        let xTicks = TimeAxisFormat.ticks(end: snapshot.timestamp, wallEnd: snapshot.wallTimestamp,
                                          span: effectiveSpan, plotWidth: plotWidth)
        let isDiscrete = AxisScale.isDiscreteMetric(key)

        return Canvas { context, _ in
            // 1. Vertical time gridlines + X-axis labels
            var lastLabelRight: CGFloat = -1000
            for tick in xTicks {
                let x = geom.x(tick.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                var vGrid = Path()
                vGrid.move(to: CGPoint(x: x, y: geom.padTop))
                vGrid.addLine(to: CGPoint(x: x, y: plotBottom))
                if tick.emphasized {
                    context.stroke(vGrid, with: .color(.primary.opacity(0.11)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 2.5]))
                } else {
                    context.stroke(vGrid, with: .color(.primary.opacity(0.055)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
                }

                let w = HistoryTextMetrics.axisLabelWidth(tick.label)
                let labelX: CGFloat
                let anchor: UnitPoint
                if x - w * 0.5 < plotLeft {
                    labelX = plotLeft
                    anchor = .leading
                } else if x + w * 0.5 > plotRight {
                    labelX = plotRight
                    anchor = .trailing
                } else {
                    labelX = x
                    anchor = .center
                }
                let leftEdge = anchor == .leading ? labelX : (anchor == .trailing ? labelX - w : labelX - w * 0.5)
                if leftEdge >= lastLabelRight + 8 {
                    let label = Text(tick.label)
                        .font(.system(size: 9.5, weight: tick.emphasized ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(tick.emphasized ? Color.primary.opacity(0.68) : Color.secondary.opacity(0.82))
                    context.draw(label, at: CGPoint(x: labelX, y: plotBottom + 11), anchor: anchor)
                    lastLabelRight = leftEdge + w
                }
            }

            // 2. Horizontal Y-axis gridlines + Y-axis labels
            for (index, tick) in axis.ticks.enumerated() {
                let y = geom.y(tick.value, height: size.height, axis: axis)
                let isZeroCrossing = axis.min < 0 && axis.max > 0 && abs(tick.value) < 1e-9
                let isBaseline = index == 0 || isZeroCrossing

                var grid = Path()
                grid.move(to: CGPoint(x: plotLeft, y: y))
                grid.addLine(to: CGPoint(x: plotRight, y: y))
                if isBaseline {
                    context.stroke(grid, with: .color(.primary.opacity(0.15)), lineWidth: 0.75)
                } else {
                    context.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                }

                let text = Text(tick.label)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.85))
                context.draw(text, at: CGPoint(x: geom.axisWidth, y: y), anchor: .trailing)
            }

            // 3. Subtle recording-start boundary marker when data covers only a small tail of a long window
            if showRecordingStart, let firstSample = samples.first {
                let startFrac = 1 - (snapshot.timestamp - firstSample.timestamp) / effectiveSpan
                if startFrac > 0.08 && startFrac < 0.96 {
                    let startX = plotLeft + startFrac * plotWidth
                    var marker = Path()
                    marker.move(to: CGPoint(x: startX, y: geom.padTop))
                    marker.addLine(to: CGPoint(x: startX, y: plotBottom))
                    context.stroke(marker, with: .color(tint.opacity(0.24)), style: StrokeStyle(lineWidth: 0.85, dash: [2, 2.5]))
                }
            }

            // 4. Split rendered points by contiguous segment and draw envelope band, area fill, and trend curve
            var strokePath = Path()
            var areaPath = Path()
            var envelopeFill = Path()
            var envelopeEdges = Path()
            var isolatedDots = Path()
            var isolatedBars = Path()

            var segMean: [CGPoint] = []
            var segHigh: [CGPoint] = []
            var segLow: [CGPoint] = []
            var segHasSpread = false
            var currentSegment: Int?

            func flushSegment() {
                guard let first = segMean.first, let last = segMean.last else { return }
                if segMean.count == 1 {
                    if segHasSpread, let hiPt = segHigh.first, let loPt = segLow.first {
                        isolatedBars.move(to: hiPt)
                        isolatedBars.addLine(to: loPt)
                    }
                    isolatedDots.addEllipse(in: CGRect(x: first.x - 2.25, y: first.y - 2.25, width: 4.5, height: 4.5))
                } else {
                    if segHasSpread && !isDiscrete {
                        envelopeFill.move(to: segHigh[0])
                        for pt in segHigh.dropFirst() { envelopeFill.addLine(to: pt) }
                        for pt in segLow.reversed() { envelopeFill.addLine(to: pt) }
                        envelopeFill.closeSubpath()

                        envelopeEdges.move(to: segHigh[0])
                        for pt in segHigh.dropFirst() { envelopeEdges.addLine(to: pt) }
                        envelopeEdges.move(to: segLow[0])
                        for pt in segLow.dropFirst() { envelopeEdges.addLine(to: pt) }
                    }

                    if isDiscrete {
                        strokePath.move(to: first)
                        areaPath.move(to: CGPoint(x: first.x, y: areaBaselineY))
                        areaPath.addLine(to: first)
                        for i in 1..<segMean.count {
                            let prev = segMean[i - 1]
                            let curr = segMean[i]
                            let corner = CGPoint(x: curr.x, y: prev.y)
                            strokePath.addLine(to: corner)
                            strokePath.addLine(to: curr)
                            areaPath.addLine(to: corner)
                            areaPath.addLine(to: curr)
                        }
                        areaPath.addLine(to: CGPoint(x: last.x, y: areaBaselineY))
                        areaPath.closeSubpath()
                    } else {
                        ChartCurve.append(segMean, baseline: areaBaselineY, stroke: &strokePath, area: &areaPath)
                    }
                }
                segMean.removeAll(keepingCapacity: true)
                segHigh.removeAll(keepingCapacity: true)
                segLow.removeAll(keepingCapacity: true)
                segHasSpread = false
            }

            for rp in renderSamples {
                let x = geom.x(rp.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                let yVal = geom.y(rp.value, height: size.height, axis: axis)
                let yHi = geom.y(rp.max, height: size.height, axis: axis)
                let yLo = geom.y(rp.min, height: size.height, axis: axis)
                if currentSegment != nil && currentSegment != rp.segment {
                    flushSegment()
                }
                segMean.append(CGPoint(x: x, y: yVal))
                segHigh.append(CGPoint(x: x, y: yHi))
                segLow.append(CGPoint(x: x, y: yLo))
                if rp.hasSpread { segHasSpread = true }
                currentSegment = rp.segment
            }
            flushSegment()

            let hasSecondary = !renderSecondary.isEmpty
            let gradient = Gradient(colors: [tint.opacity(hasSecondary ? 0.16 : 0.20), tint.opacity(0.01)])
            context.fill(areaPath, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
            if !envelopeFill.isEmpty {
                context.fill(envelopeFill, with: .color(tint.opacity(hasSecondary ? 0.09 : 0.15)))
                context.stroke(envelopeEdges, with: .color(tint.opacity(hasSecondary ? 0.17 : 0.24)), lineWidth: 0.5)
            }
            if !isolatedBars.isEmpty {
                context.stroke(isolatedBars, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }

            // 5. Subtle average reference line (pill label drawn on top after curves so it never collides)
            var avgLineY: CGFloat? = nil
            if !isDiscrete && axis.max > axis.min && averageValue.isFinite {
                let avgY = geom.y(averageValue, height: size.height, axis: axis)
                if avgY > geom.padTop + 6 && avgY < plotBottom - 6 {
                    var avgLine = Path()
                    avgLine.move(to: CGPoint(x: plotLeft, y: avgY))
                    avgLine.addLine(to: CGPoint(x: plotRight, y: avgY))
                    context.stroke(avgLine, with: .color(tint.opacity(0.34)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                    avgLineY = avgY
                }
            }

            context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            if !isolatedDots.isEmpty {
                context.fill(isolatedDots, with: .color(tint))
            }

            // 5b. Combined secondary series (e.g. cpu.system overlaid on cpu.usage)
            if hasSecondary {
                var secStroke = Path()
                var secArea = Path()
                var secDots = Path()
                var secRun: [CGPoint] = []
                var secSeg: Int?
                func flushSecondary() {
                    guard let first = secRun.first else { return }
                    if secRun.count == 1 {
                        secDots.addEllipse(in: CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4))
                    } else {
                        ChartCurve.append(secRun, baseline: areaBaselineY, stroke: &secStroke, area: &secArea)
                    }
                    secRun.removeAll(keepingCapacity: true)
                }
                for rp in renderSecondary {
                    let pt = CGPoint(
                        x: geom.x(rp.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                        y: geom.y(rp.value, height: size.height, axis: axis)
                    )
                    if secSeg != nil && secSeg != rp.segment { flushSecondary() }
                    secRun.append(pt)
                    secSeg = rp.segment
                }
                flushSecondary()

                let secColor = Color.red
                let secGrad = Gradient(colors: [secColor.opacity(0.20), secColor.opacity(0.02)])
                context.fill(secArea, with: .linearGradient(secGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                context.stroke(secStroke, with: .color(secColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                if !secDots.isEmpty { context.fill(secDots, with: .color(secColor)) }
                if let tail = renderSecondary.last {
                    let endPt = CGPoint(
                        x: geom.x(tail.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                        y: geom.y(tail.value, height: size.height, axis: axis)
                    )
                    context.fill(Path(ellipseIn: CGRect(x: endPt.x - 3.5, y: endPt.y - 3.5, width: 7, height: 7)), with: .color(secColor.opacity(0.20)))
                    context.fill(Path(ellipseIn: CGRect(x: endPt.x - 2, y: endPt.y - 2, width: 4, height: 4)), with: .color(secColor))
                }
            }

            // 6. Crisp latest-point indicator
            if let tail = renderSamples.last {
                let endPt = CGPoint(
                    x: geom.x(tail.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                    y: geom.y(tail.value, height: size.height, axis: axis)
                )
                context.fill(Path(ellipseIn: CGRect(x: endPt.x - 4.5, y: endPt.y - 4.5, width: 9, height: 9)), with: .color(tint.opacity(0.20)))
                context.fill(Path(ellipseIn: CGRect(x: endPt.x - 2.4, y: endPt.y - 2.4, width: 4.8, height: 4.8)), with: .color(tint))
            }

            // 7. Frosted pill tag for the average reference line (anchored left, clear of the live tail)
            if let avgY = avgLineY {
                let avgText = context.resolve(
                    Text(L("均值"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(tint.opacity(0.92))
                )
                let textSize = avgText.measure(in: CGSize(width: 80, height: 16))
                let pillW = textSize.width + 8
                let pillH = textSize.height + 3
                let pillY = avgY > geom.padTop + pillH + 3 ? avgY - pillH - 2 : avgY + 2
                let pillRect = CGRect(x: plotLeft + 3, y: pillY, width: pillW, height: pillH)
                let pillPath = Path(roundedRect: pillRect, cornerRadius: pillH / 2)
                context.fill(pillPath, with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.9)))
                context.stroke(pillPath, with: .color(tint.opacity(0.28)), lineWidth: 0.6)
                context.draw(avgText, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
            }
        }
    }

    /// Aggregates dense series into horizontal visual buckets (~2.5 pt each), emitting the
    /// bucket mean for the primary trend curve alongside exact min–max envelope bounds.
    private func prepareRenderSeries(samples: [MetricPoint], plotWidth: CGFloat, span: Double) -> [MetricPoint] {
        let targetBuckets = max(48, Int((plotWidth / 2.5).rounded()))
        if samples.count <= targetBuckets {
            return samples
        }

        let windowSpan = max(1, span)
        var out: [MetricPoint] = []
        out.reserveCapacity(targetBuckets + 16)

        var currentBucket = Int.min
        var currentSegment = Int.min
        var sumVal = 0.0
        var sumTs = 0.0
        var count = 0
        var minVal = Double.infinity
        var maxVal = -Double.infinity

        func flushBucket() {
            guard count > 0 else { return }
            let meanVal = sumVal / Double(count)
            let meanTs = sumTs / Double(count)
            out.append(MetricPoint(
                timestamp: meanTs,
                value: meanVal,
                min: min(minVal, meanVal),
                max: max(maxVal, meanVal),
                segment: currentSegment
            ))
            sumVal = 0
            sumTs = 0
            count = 0
            minVal = .infinity
            maxVal = -.infinity
        }

        for p in samples {
            let xFrac = min(max(1 - (snapshot.timestamp - p.timestamp) / windowSpan, 0), 1)
            let bucket = Int(xFrac * Double(targetBuckets))
            if p.segment != currentSegment {
                flushBucket()
                currentSegment = p.segment
                currentBucket = bucket
                // Preserve exact segment start point
                out.append(p)
                continue
            }
            if bucket != currentBucket {
                flushBucket()
                currentBucket = bucket
            }
            sumVal += p.value
            sumTs += p.timestamp
            count += 1
            if p.min < minVal { minVal = p.min }
            if p.max > maxVal { maxVal = p.max }
        }
        flushBucket()
        if let tail = samples.last, let lastOut = out.last, lastOut.segment == tail.segment, tail.timestamp > lastOut.timestamp {
            out.append(tail)
        }
        return out
    }

    private struct InteractivePlot: View {
        let snapshot: HistorySnapshot
        let hasAnySpread: Bool
        let last: MetricPoint
        let geom: ChartGeometry
        let axis: AxisScale
        let averageValue: Double
        let average: String
        let minimum: String
        let maximum: String
        let spanSeconds: Int
        let effectiveSpan: Double
        let isSparse: Bool
        @Binding var fitToData: Bool
        let matchedFromOverview: Bool
        let metricNamespace: Namespace.ID
        let chart: AnyView

        @State private var hoverFraction: CGFloat?
        @Environment(\.accessibilityReduceMotion) private var reduced
        private var key: String { snapshot.metric }
        private var seconds: Int { snapshot.window }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        var body: some View {
            let samples = snapshot.points
            let hoverPoint = hoverFraction.flatMap { nearestSample(at: $0, samples: samples) }
            let hoverSecondary = hoverFraction.flatMap { nearestSample(at: $0, samples: snapshot.secondaryPoints) }
            let activeSample = hoverPoint ?? last
            let ageSeconds = max(0, Int((snapshot.timestamp - activeSample.timestamp).rounded()))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    HistoryStatTile(
                        title: hoverPoint == nil ? (snapshot.currentValue == nil ? L("末点") : L("当前")) : (ageSeconds == 0 ? L("最新") : L10n.ago(ageSeconds)),
                        value: MetricFormat.display(key, hoverPoint?.value ?? snapshot.currentValue ?? last.value),
                        accent: hoverPoint != nil ? tint : .primary,
                        highlighted: hoverPoint != nil,
                        dotColor: tint
                    )
                    HistoryStatTile(title: L("平均"), value: average)
                    HistoryStatTile(title: L("最低"), value: minimum)
                    HistoryStatTile(title: L("最高"), value: maximum)
                }

                SurfaceCard(padding: 10, cornerRadius: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        PlotHeader(key: key, seconds: seconds, spanSeconds: spanSeconds, sampleCount: samples.count,
                                   bucketSeconds: snapshot.bucketSeconds, matchedFromOverview: matchedFromOverview,
                                   metricNamespace: metricNamespace, isSparse: isSparse, fitToData: fitToData) {
                            fitToData.toggle()
                            hoverFraction = nil
                        }

                        GeometryReader { geo in
                            let plotWidth = geom.plotWidth(for: geo.size.width)
                            let plotHeight = geom.plotHeight(for: geo.size.height)
                            let plotBottom = geom.padTop + plotHeight

                            chart
                                .overlay {
                                    if let hoverPoint {
                                        let pos = geom.position(hoverPoint, size: geo.size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                                        ZStack(alignment: .topLeading) {
                                            Canvas { context, size in
                                                // Vertical crosshair
                                                var vGuide = Path()
                                                vGuide.move(to: CGPoint(x: pos.x, y: geom.padTop))
                                                vGuide.addLine(to: CGPoint(x: pos.x, y: plotBottom))
                                                context.stroke(vGuide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

                                                // Horizontal crosshair
                                                var hGuide = Path()
                                                hGuide.move(to: CGPoint(x: geom.plotLeft, y: pos.y))
                                                hGuide.addLine(to: CGPoint(x: geom.plotLeft + plotWidth, y: pos.y))
                                                context.stroke(hGuide, with: .color(tint.opacity(0.24)), style: StrokeStyle(lineWidth: 0.85, dash: [2.5, 2.5]))

                                                // Bucket min–max vertical range highlight
                                                if hoverPoint.hasSpread && !AxisScale.isDiscreteMetric(key) {
                                                    let hiY = geom.y(hoverPoint.max, height: size.height, axis: axis)
                                                    let loY = geom.y(hoverPoint.min, height: size.height, axis: axis)
                                                    var rangeBar = Path()
                                                    rangeBar.move(to: CGPoint(x: pos.x, y: hiY))
                                                    rangeBar.addLine(to: CGPoint(x: pos.x, y: loY))
                                                    context.stroke(rangeBar, with: .color(tint.opacity(0.55)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                                                }

                                                // Point ring + core
                                                context.fill(Path(ellipseIn: CGRect(x: pos.x - 6, y: pos.y - 6, width: 12, height: 12)), with: .color(tint.opacity(0.22)))
                                                context.fill(Path(ellipseIn: CGRect(x: pos.x - 3.2, y: pos.y - 3.2, width: 6.4, height: 6.4)), with: .color(tint))

                                                if let secPt = hoverSecondary {
                                                    let secPos = geom.position(secPt, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                                                    context.fill(Path(ellipseIn: CGRect(x: secPos.x - 4.5, y: secPos.y - 4.5, width: 9, height: 9)), with: .color(Color.red.opacity(0.22)))
                                                    context.fill(Path(ellipseIn: CGRect(x: secPos.x - 2.4, y: secPos.y - 2.4, width: 4.8, height: 4.8)), with: .color(Color.red))
                                                }
                                            }
                                            .allowsHitTesting(false)

                                            let showSpread = hoverPoint.hasSpread && !AxisScale.isDiscreteMetric(key)
                                            let showSecondary = key == "cpu.usage" && hoverSecondary != nil
                                            hoverCallout(for: hoverPoint, secondary: hoverSecondary)
                                                .fixedSize()
                                                .position(calloutPosition(for: pos, plotLeft: geom.plotLeft, plotWidth: plotWidth,
                                                                          plotTop: geom.padTop, plotBottom: plotBottom,
                                                                          hasSpread: showSpread, hasSecondary: showSecondary))
                                                .allowsHitTesting(false)
                                        }
                                    }
                                }
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        guard location.x >= geom.plotLeft - 6, location.x <= geom.plotLeft + plotWidth + 6,
                                              location.y >= 0, location.y <= plotBottom + 6 else {
                                            if hoverFraction != nil { hoverFraction = nil }
                                            return
                                        }
                                        let fraction = min(max((location.x - geom.plotLeft) / plotWidth, 0), 1)
                                        if hoverFraction != fraction { hoverFraction = fraction }
                                    case .ended:
                                        if hoverFraction != nil { hoverFraction = nil }
                                    }
                                }
                                .onChange(of: key) { _, _ in hoverFraction = nil }
                                .onChange(of: seconds) { _, _ in hoverFraction = nil }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: 196)
                        .matchedGeometryEffect(
                            id: matchedFromOverview && !reduced ? "metric-plot-\(key)" : "history-plot-\(key)",
                            in: metricNamespace,
                            isSource: matchedFromOverview && !reduced
                        )

                        HStack(spacing: 8) {
                            if key == "cpu.usage" && !snapshot.secondaryPoints.isEmpty {
                                HStack(spacing: 7) {
                                    HStack(spacing: 3) {
                                        Circle().fill(Color.red).frame(width: 5.5, height: 5.5)
                                        Text(L("系统"))
                                    }
                                    HStack(spacing: 3) {
                                        Circle().fill(tint).frame(width: 5.5, height: 5.5)
                                        Text(L("用户"))
                                    }
                                    if hasAnySpread {
                                        HStack(spacing: 3) {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(tint.opacity(0.24))
                                                .frame(width: 9, height: 5.5)
                                            Text(L("峰谷"))
                                        }
                                    }
                                }
                                .foregroundStyle(.secondary)
                            } else if hasAnySpread && !AxisScale.isDiscreteMetric(key) {
                                HStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(tint.opacity(0.28))
                                        .frame(width: 10, height: 6)
                                    Text(L("阴影为时段峰谷"))
                                }
                            }
                            Spacer(minLength: 4)
                            Text(hoverPoint == nil ? L("悬停图表查看各时段均值与峰谷") : TimeAxisFormat.hoverTime(pointTimestamp: activeSample.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan))
                                .foregroundStyle(hoverPoint == nil ? .tertiary : .secondary)
                                .lineLimit(1)
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, geom.plotLeft)
                        .padding(.trailing, geom.padRight)
                    }
                }
            }
            .monospacedDigit()
        }

        private func hoverCallout(for point: MetricPoint, secondary: MetricPoint?) -> some View {
            let discrete = AxisScale.isDiscreteMetric(key)
            let showSpread = point.hasSpread && !discrete
            let timeText = TimeAxisFormat.hoverTime(pointTimestamp: point.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan)
            return VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(MetricFormat.display(key, point.value))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    if !discrete && averageValue.isFinite {
                        let diff = point.value - averageValue
                        if abs(diff) > max(1e-6, abs(averageValue) * 0.015) {
                            Text(diff > 0 ? L("高于均值") : L("低于均值"))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(diff > 0 ? tint : .secondary)
                        }
                    }
                }
                if key == "cpu.usage", let secondary {
                    let sys = min(point.value, max(0, secondary.value))
                    let usr = max(0, point.value - sys)
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            Circle().fill(Color.red).frame(width: 5, height: 5)
                            Text("\(L("系统")) \(Int(sys.rounded()))%")
                        }
                        HStack(spacing: 3) {
                            Circle().fill(tint).frame(width: 5, height: 5)
                            Text("\(L("用户")) \(Int(usr.rounded()))%")
                        }
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                }
                if showSpread {
                    Text(L("范围 %@ – %@", MetricFormat.display(key, point.min), MetricFormat.display(key, point.max)))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Text(timeText)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.94))
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 1.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(tint.opacity(0.32), lineWidth: 0.75)
            )
        }

        private func calloutPosition(for pos: CGPoint, plotLeft: CGFloat, plotWidth: CGFloat,
                                     plotTop: CGFloat, plotBottom: CGFloat,
                                     hasSpread: Bool, hasSecondary: Bool) -> CGPoint {
            let extraLines = (hasSpread ? 1 : 0) + (hasSecondary ? 1 : 0)
            let estWidth: CGFloat = (hasSpread || hasSecondary) ? 148 : 114
            let estHeight: CGFloat = 36 + CGFloat(extraLines) * 14
            let onLeft = pos.x > plotLeft + plotWidth * 0.54
            let rawX = onLeft ? pos.x - estWidth * 0.5 - 12 : pos.x + estWidth * 0.5 + 12
            let clampedX = min(max(rawX, plotLeft + estWidth * 0.5 + 3), plotLeft + plotWidth - estWidth * 0.5 - 3)
            let rawY = pos.y < plotTop + estHeight + 12 ? pos.y + estHeight * 0.5 + 12 : pos.y - estHeight * 0.5 - 10
            let clampedY = min(max(rawY, plotTop + estHeight * 0.5 + 3), plotBottom - estHeight * 0.5 - 3)
            return CGPoint(x: clampedX, y: clampedY)
        }

        private func nearestSample(at fraction: CGFloat, samples: [MetricPoint]) -> MetricPoint? {
            guard !samples.isEmpty else { return nil }
            let target = snapshot.timestamp - (1 - Double(fraction)) * effectiveSpan
            let maxSnapSeconds = max(snapshot.bucketSeconds * 1.5, effectiveSpan * 0.06)

            // Binary search on monotonically ordered timestamps: O(log N)
            var lo = 0
            var hi = samples.count - 1
            while lo < hi {
                let mid = (lo + hi) >> 1
                if samples[mid].timestamp < target {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            let candidate: MetricPoint
            if lo == 0 {
                candidate = samples[0]
            } else {
                let right = samples[lo]
                let left = samples[lo - 1]
                // Inside a continuous segment, always snap smoothly to the closer neighbor.
                if left.segment == right.segment && target >= left.timestamp && target <= right.timestamp {
                    return abs(left.timestamp - target) <= abs(right.timestamp - target) ? left : right
                }
                candidate = abs(left.timestamp - target) <= abs(right.timestamp - target) ? left : right
            }
            // Do not falsely snap across wide empty recording gaps.
            return abs(candidate.timestamp - target) <= maxSnapSeconds ? candidate : nil
        }
    }
}

private struct HistoryStatTile: View {
    let title: String
    let value: String
    var accent: Color = .primary
    var highlighted = false
    var dotColor: Color?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle().fill(dotColor).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(highlighted ? accent : .secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8.5)
        .padding(.vertical, 6.5)
        .cardSurface(
            radius: 8.5,
            fill: highlighted ? accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.72),
            stroke: highlighted ? accent.opacity(0.4) : Color.primary.opacity(0.09)
        )
        .animation(PanelMotion.quick(reduced: reduced), value: highlighted)
    }
}

private struct PlotHeader: View {
    let key: String
    let seconds: Int
    let spanSeconds: Int
    let sampleCount: Int
    let bucketSeconds: Double
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID
    let isSparse: Bool
    let fitToData: Bool
    let toggleFit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(TickerMeta.metricColor(for: key))
                .frame(width: 7, height: 7)
            Text(MetricFormat.label(key).name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .matchedGeometryEffect(
                    id: matchedFromOverview && !reduced ? "metric-label-\(key)" : "history-title-\(key)",
                    in: metricNamespace,
                    isSource: matchedFromOverview && !reduced
                )
            if bucketSeconds >= 10 {
                StatusPill(text: TimeAxisFormat.resolutionBadge(bucketSeconds: bucketSeconds, count: sampleCount), color: .secondary)
            }
            Spacer(minLength: 4)
            if isSparse {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        toggleFit()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: fitToData ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(fitToData ? L("完整窗口") : L("适配已有"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(fitToData ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(fitToData ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help(fitToData ? L("切回完整 %@ 时间轴", formattedDuration(seconds)) : L("缩放时间轴以铺满已记录的 %@", formattedDuration(spanSeconds)))
            } else {
                Text(L("已记录 %@", formattedDuration(spanSeconds)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
