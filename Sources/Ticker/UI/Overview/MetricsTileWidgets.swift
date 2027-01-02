import AppKit
import SwiftUI

@MainActor
@inline(never)
func tileMetricLink(_ content: AnyView, metric: String, interactive: Bool, inspect: @escaping (String) -> Void) -> AnyView {
    guard interactive else { return content }
    return _erasedPlainButton(label: content.erasedContentRect()) { inspect(metric) }
}

// MARK: - 1. CPU Apple Silicon Cluster Matrix (S / P / E)

struct ProcessorReading {
    let key: String
    let number: String
    let unit: String
    let secondaryText: String?
    let fraction: Double

    init(tile: Config.Panel.Tile, values v: [String: Double]) {
        let device = tile.id
        let mode = tile.primary
        key = mode.key(device)
        number = v[key].map { Self.number(mode, $0) } ?? "—"
        unit = v[key] == nil ? "" : mode.unit
        secondaryText = tile.secondary.map { Self.text($0, v[$0.key(device)]) }
        let ratio: Double?
        switch mode {
        case .loadM, .mPercent: ratio = v[device + ".mPct"].map { $0 / 100 }
        case .usage: ratio = v[key].map { $0 / 100 }
        case .frequency:
            let peak = device == "gpu" ? v["gpu.maxMHz"] :
                [v["cpu.maxMHz.s"], v["cpu.maxMHz.p"], v["cpu.maxMHz.e"]].compactMap { $0 }.max()
            ratio = peak.flatMap { top in top > 0 ? v[mode.key(device)].map { $0 / top } : nil }
        }
        fraction = min(1, max(0, ratio ?? 0))
    }

    static func text(_ mode: ProcessorDisplayMode, _ value: Double?) -> String {
        guard let value else { return "—" }
        return number(mode, value) + (mode.isPercent ? "" : " ") + mode.unit
    }

    static func number(_ mode: ProcessorDisplayMode, _ value: Double) -> String {
        MetricFormat.decimal(value, digits: mode.isPercent && value != value.rounded() && value < 99.95 ? 1 : 0)
    }

    static func display(_ key: String, _ value: Double) -> String {
        if key.hasPrefix("cpu.mPct") || key == "gpu.mPct" { return text(.mPercent, value) }
        if MetricFormat.formatKind(for: key) == .percent { return text(.usage, value) }
        return MetricFormat.display(key, value)
    }
}

@MainActor
func overviewPair(_ label: String, _ reading: String) -> AnyView {
    erasedHStack(spacing: 4) {
        uiText(label, size: 11, style: .secondary, lineLimit: 1, minScale: 0.8)
        Spacer(minLength: 0)
        uiText(reading, size: 11.5, weight: .semibold, monospacedDigit: true, lineLimit: 1, minScale: 0.75)
            .layoutPriority(1)
    }
    .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
    .erasedContentRect()
}

struct CoreGroups: View {
    let keys: [String]
    let values: [String: Double]
    let display: CoreDisplay
    let mode: ProcessorDisplayMode
    let wide: Bool
    let interactive: Bool
    let inspect: (String) -> Void
    var hidden: Set<String> = []

    private struct GroupInfo {
        let prefix: String
        let suffix: String
        let color: Color
        let indices: [Int]
    }

    private static let topology: [GroupInfo] = {
        let kinds = CPUProvider.clusterKinds
        let types: [(UInt8, String, Color)] = [(3, "S", .red), (2, "P", .blue), (1, "E", .green)]
        return types.compactMap { kind, prefix, color in
            let indices = kinds.indices.filter { kinds[$0] == kind }
            return indices.isEmpty ? nil : GroupInfo(prefix: prefix, suffix: "." + prefix.lowercased(), color: color, indices: indices)
        }
    }()

    var body: AnyView {
        let grouped = keys.count == CPUProvider.clusterKinds.count && Self.topology.reduce(0, { $0 + $1.indices.count }) == keys.count
            && keys.indices.allSatisfy { Int(keys[$0].dropFirst(9)) == $0 }
        let groups = grouped ? Self.topology : [GroupInfo(prefix: "C", suffix: "", color: .blue, indices: Array(keys.indices))]
        return erasedVStack(alignment: .leading, spacing: 5) {
            ForEach(groups, id: \.prefix) { group in
                let percents = group.indices.map { index in values[keys[index]].map { Int($0.rounded()) } ?? -1 }
                let metric = mode.key("cpu") + group.suffix
                let row = erasedHStack(spacing: 6) {
                    uiText(group.prefix, size: 10, weight: .bold, color: group.color)
                        .erasedFrame(width: 15, height: 15)
                        .erasedRoundedFill(group.color.opacity(0.14), radius: 4)
                    if display == .compact {
                        TileCoreBarsCanvas(percents: percents).equatable().erasedFrame(height: 16)
                    } else if display == .matrix {
                        CoreMatrixRowCanvas(percents: percents, tint: group.color).equatable().erasedFrame(height: 15)
                    } else {
                        uiText("×\(percents.count)", size: 10.5, style: .secondary)
                        Spacer(minLength: 0)
                    }
                    if wide, mode != .frequency, !hidden.contains("cpu.freq" + group.suffix), let freq = values["cpu.freq" + group.suffix] {
                        uiText("\(Int(freq.rounded())) MHz", size: 10, style: .secondary, monospacedDigit: true, lineLimit: 1)
                    }
                    uiText(ProcessorReading.text(mode, values[metric]), size: 10.5, weight: .semibold, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
                        .erasedFrame(width: mode == .frequency ? 61 : 49, alignment: .trailing)
                }
                tileMetricLink(row, metric: metric, interactive: interactive, inspect: inspect)
                if display == .detailed {
                    CoreGridCanvas(percents: percents, prefix: group.prefix).equatable()
                }
            }
        }
    }
}

private struct CoreMatrixRowCanvas: View, Equatable {
    let percents: [Int]
    let tint: Color

    @inline(never)
    var body: some View {
        Canvas { context, size in
            let count = percents.count
            guard count > 0, size.width > 4, size.height > 4 else { return }
            let gap = min(count > 10 ? 2 : 3, size.width / CGFloat(count * 3))
            let cellMax = min(size.height, 14)
            let cellW = min(cellMax, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let y = (size.height - cellMax) / 2
            let radius = min(3.2, cellW * 0.28)
            for (idx, pct) in percents.enumerated() {
                let x = CGFloat(idx) * (cellW + gap)
                let rect = CGRect(x: x, y: y, width: cellW, height: cellMax)
                let path = Path(roundedRect: rect, cornerRadius: radius)
                context.fill(path, with: .color(primaryInk(0.065)))
                if pct > 2 {
                    let alpha = min(0.95, 0.20 + Double(min(pct, 100)) / 100.0 * 0.75)
                    let cellColor: Color = pct >= 85 ? .red : (pct >= 65 ? .orange : tint)
                    context.fill(path, with: .color(cellColor.opacity(alpha)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 2. Memory Pressure Vitals (12-Bucket 60s Pressure Strip)

struct MemoryPressureStripCanvas: View, Equatable {
    /// 0 = missing, 1 = normal, 2 = warn, 4 = critical
    let levels: [UInt8]

    @inline(never)
    var body: some View {
        Canvas { context, size in
            let count = levels.count
            guard count > 0, size.width > 4, size.height > 4 else { return }
            let gap: CGFloat = 3
            let w = max(3, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let h = min(size.height, 12)
            let y = (size.height - h) / 2
            let radius = min(3, w * 0.3)
            for (idx, lvl) in levels.enumerated() {
                let x = CGFloat(idx) * (w + gap)
                let rect = CGRect(x: x, y: y, width: w, height: h)
                let path = Path(roundedRect: rect, cornerRadius: radius)
                switch lvl {
                case 4:
                    context.fill(path, with: .color(Color.red.opacity(0.88)))
                case 2:
                    context.fill(path, with: .color(Color.orange.opacity(0.86)))
                case 1:
                    context.fill(path, with: .color(Color.green.opacity(0.55)))
                default:
                    context.stroke(path, with: .color(primaryInk(0.14)), style: StrokeStyle(lineWidth: 0.9))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 3. Power Energy Flow Topology (2-Col Half / 3-Col Wide Sankey)

private struct PowerFlowBranch: Equatable {
    let sourceY: CGFloat
    let targetY: CGFloat
    let ratio: Double
    let tint: Color
    let dashed: Bool
    let arrow: Bool
}

private struct PowerFlowCurveShape: Shape {
    var sourceY: CGFloat
    var targetY: CGFloat
    let compact: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(sourceY, targetY) }
        set {
            sourceY = newValue.first
            targetY = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 8, h > 16 else { return Path() }
        let endX = w - (compact ? 2.6 : 3.5)
        let p0 = CGPoint(x: 1, y: h * sourceY)
        let p1 = CGPoint(x: endX, y: h * targetY)
        let dx = p1.x - p0.x
        var path = Path()
        path.move(to: p0)
        path.addCurve(
            to: p1,
            control1: CGPoint(x: p0.x + dx * 0.52, y: p0.y),
            control2: CGPoint(x: p1.x - dx * 0.52, y: p1.y)
        )
        return path
    }
}

private struct PowerFlowArrowShape: Shape {
    var y: CGFloat
    let compact: Bool

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 8, h > 16 else { return Path() }
        let ahX: CGFloat = compact ? 3.2 : 4.2
        let ahY: CGFloat = compact ? 2.3 : 3.0
        let tip = CGPoint(x: w - 1.2, y: h * y)
        var head = Path()
        head.move(to: CGPoint(x: tip.x - ahX, y: tip.y - ahY))
        head.addLine(to: tip)
        head.addLine(to: CGPoint(x: tip.x - ahX, y: tip.y + ahY))
        return head
    }
}

private struct PowerFlowDotShape: Shape {
    var y: CGFloat

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard rect.width > 4, rect.height > 16 else { return Path() }
        return Path(ellipseIn: CGRect(x: 0, y: rect.height * y - 2, width: 4, height: 4))
    }
}

private struct PowerFlowBranchCanvas: View, Equatable {
    let branches: [PowerFlowBranch]
    let trunkDotY: CGFloat?
    let mergeArrowY: CGFloat?
    let mergeTint: Color
    var compact: Bool = true

    private func lineWidth(for ratio: Double) -> CGFloat {
        let r = min(max(ratio, 0), 1)
        return compact ? CGFloat(1.15 + r * 1.65) : CGFloat(1.4 + r * 2.2)
    }

    @inline(never)
    var body: some View {
        ZStack {
            ForEach(branches.indices, id: \.self) { idx in
                let b = branches[idx]
                let curve = PowerFlowCurveShape(sourceY: b.sourceY, targetY: b.targetY, compact: compact)
                curve
                    .stroke(b.tint.opacity(0.82), style: StrokeStyle(lineWidth: lineWidth(for: b.ratio), lineCap: .round))
                    .opacity(b.dashed ? 0 : 1)
                curve
                    .stroke(Color.secondary.opacity(0.32), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, dash: [3, 3]))
                    .opacity(b.dashed ? 1 : 0)
                PowerFlowArrowShape(y: b.targetY, compact: compact)
                    .stroke(b.tint.opacity(0.92), style: StrokeStyle(lineWidth: compact ? 1.3 : 1.5, lineCap: .round, lineJoin: .round))
                    .opacity(b.arrow && !b.dashed ? 1 : 0)
            }
            PowerFlowDotShape(y: trunkDotY ?? 0.5)
                .fill(primaryInk(0.28))
                .opacity(trunkDotY != nil ? 1 : 0)
            PowerFlowArrowShape(y: mergeArrowY ?? 0.5, compact: compact)
                .stroke(mergeTint.opacity(0.95), style: StrokeStyle(lineWidth: compact ? 1.3 : 1.5, lineCap: .round, lineJoin: .round))
                .opacity(mergeArrowY != nil ? 1 : 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Animatable 3-column layout for external power that smoothly glides the adapter, system,
/// and battery cards between normal (1 -> 2 -> 3) and deficit (2 -> 1 -> 3) topologies.
private struct PowerFlowExternalLayout: Layout {
    struct Cache {
        var width: CGFloat = -1
        var c1: CGFloat = 0
        var c2: CGFloat = 0
        var c3: CGFloat = 0
        var aH: CGFloat = 0
        var sH: CGFloat = 0
        var bMaxH: CGFloat = 0
        var bW: CGFloat = -1
        var bH: CGFloat = 0
        var col3H: CGFloat = 0
    }

    let w1: CGFloat
    let w2: CGFloat
    let branchWidth: CGFloat
    let stackSpacing: CGFloat
    var deficitProgress: CGFloat

    var animatableData: CGFloat {
        get { deficitProgress }
        set { deficitProgress = newValue }
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache.width = -1 }

    private func ensureMeasured(totalW: CGFloat, subviews: Subviews, cache: inout Cache) {
        let avail = max(0, totalW - branchWidth * 2)
        let c1 = (avail * w1).rounded(.down)
        let c2 = (avail * w2).rounded(.down)
        let c3 = max(0, avail - c1 - c2)
        if cache.width >= 0, cache.c1 == c1, cache.c2 == c2, cache.c3 == c3 { return }
        cache.width = totalW
        cache.c1 = c1
        cache.c2 = c2
        cache.c3 = c3
        cache.aH = subviews[0].sizeThatFits(ProposedViewSize(width: c1, height: nil)).height
        cache.sH = subviews[1].sizeThatFits(ProposedViewSize(width: c2, height: nil)).height
        cache.bMaxH = subviews[2].sizeThatFits(ProposedViewSize(width: max(c1, c2), height: nil)).height
        cache.bW = max(c1, c2)
        cache.bH = cache.bMaxH
        cache.col3H = subviews[5].sizeThatFits(ProposedViewSize(width: c3, height: nil)).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard subviews.count == 6 else { return .zero }
        let totalW = proposal.width ?? 360
        ensureMeasured(totalW: totalW, subviews: subviews, cache: &cache)
        let t = min(max(deficitProgress, 0), 1)
        let normalH = max(cache.aH, cache.sH + stackSpacing + cache.bMaxH)
        let deficitH = max(cache.sH, cache.aH + stackSpacing + cache.bMaxH)
        let flowH = normalH * (1 - t) + deficitH * t
        return CGSize(width: totalW, height: max(68, cache.col3H, flowH))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 6 else { return }
        ensureMeasured(totalW: bounds.width, subviews: subviews, cache: &cache)
        let c1 = cache.c1, c2 = cache.c2, c3 = cache.c3
        let aH = cache.aH, sH = cache.sH, col3H = cache.col3H
        let t = min(max(deficitProgress, 0), 1)
        let h = bounds.height

        let bW = c2 + (c1 - c2) * t
        if abs(cache.bW - bW) >= 0.25 {
            cache.bW = bW
            cache.bH = subviews[2].sizeThatFits(ProposedViewSize(width: bW, height: nil)).height
        }
        let bH = cache.bH

        let col1X = bounds.minX
        let branch1X = col1X + c1
        let col2X = branch1X + branchWidth
        let branch2X = col2X + c2
        let col3X = branch2X + branchWidth

        let normalStackTop = bounds.minY + (h - (sH + stackSpacing + bH)) / 2
        let deficitStackTop = bounds.minY + (h - (aH + stackSpacing + bH)) / 2

        let adapterY = (bounds.minY + (h - aH) / 2) * (1 - t) + deficitStackTop * t
        let systemY = normalStackTop * (1 - t) + (bounds.minY + (h - sH) / 2) * t
        let batteryX = col2X * (1 - t) + col1X * t
        let batteryY = (normalStackTop + sH + stackSpacing) * (1 - t) + (deficitStackTop + aH + stackSpacing) * t

        subviews[0].place(at: CGPoint(x: col1X, y: adapterY), proposal: ProposedViewSize(width: c1, height: aH))
        subviews[1].place(at: CGPoint(x: col2X, y: systemY), proposal: ProposedViewSize(width: c2, height: sH))
        subviews[2].place(at: CGPoint(x: batteryX, y: batteryY), proposal: ProposedViewSize(width: bW, height: bH))
        subviews[3].place(at: CGPoint(x: branch1X, y: bounds.minY), proposal: ProposedViewSize(width: branchWidth, height: h))
        subviews[4].place(at: CGPoint(x: branch2X, y: bounds.minY), proposal: ProposedViewSize(width: branchWidth, height: h))
        subviews[5].place(at: CGPoint(x: col3X, y: bounds.minY + (h - col3H) / 2), proposal: ProposedViewSize(width: c3, height: col3H))
    }
}

/// Animatable 2-column compact layout for half-width external power (1 -> 2 <-> 2 -> 1).
private struct PowerFlowHalfExternalLayout: Layout {
    struct Cache {
        var width: CGFloat = -1
        var colW: CGFloat = 0
        var aH: CGFloat = 0
        var sH: CGFloat = 0
        var bH: CGFloat = 0
    }

    let branchWidth: CGFloat
    let stackSpacing: CGFloat
    var deficitProgress: CGFloat

    var animatableData: CGFloat {
        get { deficitProgress }
        set { deficitProgress = newValue }
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache.width = -1 }

    private func ensureMeasured(totalW: CGFloat, subviews: Subviews, cache: inout Cache) {
        let colW = max(0, (totalW - branchWidth) / 2)
        if cache.width >= 0, cache.colW == colW { return }
        cache.width = totalW
        cache.colW = colW
        cache.aH = subviews[0].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height
        cache.sH = subviews[1].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height
        cache.bH = subviews[2].sizeThatFits(ProposedViewSize(width: colW, height: nil)).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let totalW = proposal.width ?? 160
        ensureMeasured(totalW: totalW, subviews: subviews, cache: &cache)
        let t = min(max(deficitProgress, 0), 1)
        let normalH = max(cache.aH, cache.sH + stackSpacing + cache.bH)
        let deficitH = max(cache.sH, cache.aH + stackSpacing + cache.bH)
        return CGSize(width: totalW, height: max(54, normalH * (1 - t) + deficitH * t))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 4 else { return }
        ensureMeasured(totalW: bounds.width, subviews: subviews, cache: &cache)
        let colW = cache.colW, aH = cache.aH, sH = cache.sH, bH = cache.bH
        let t = min(max(deficitProgress, 0), 1)
        let h = bounds.height

        let col1X = bounds.minX
        let branchX = col1X + colW
        let col2X = branchX + branchWidth

        let normalStackTop = bounds.minY + (h - (sH + stackSpacing + bH)) / 2
        let deficitStackTop = bounds.minY + (h - (aH + stackSpacing + bH)) / 2

        let adapterY = (bounds.minY + (h - aH) / 2) * (1 - t) + deficitStackTop * t
        let systemY = normalStackTop * (1 - t) + (bounds.minY + (h - sH) / 2) * t
        let batteryX = col2X * (1 - t) + col1X * t
        let batteryY = (normalStackTop + sH + stackSpacing) * (1 - t) + (deficitStackTop + aH + stackSpacing) * t

        subviews[0].place(at: CGPoint(x: col1X, y: adapterY), proposal: ProposedViewSize(width: colW, height: aH))
        subviews[1].place(at: CGPoint(x: col2X, y: systemY), proposal: ProposedViewSize(width: colW, height: sH))
        subviews[2].place(at: CGPoint(x: batteryX, y: batteryY), proposal: ProposedViewSize(width: colW, height: bH))
        subviews[3].place(at: CGPoint(x: branchX, y: bounds.minY), proposal: ProposedViewSize(width: branchWidth, height: h))
    }
}

/// Proportional 3-column + 2-branch layout that preserves exact natural height without GeometryReader.
private struct PowerFlowColumnsLayout: Layout {
    struct Cache {
        var width: CGFloat = -1
        var c1: CGFloat = 0
        var c2: CGFloat = 0
        var c3: CGFloat = 0
        var h0: CGFloat = 0
        var h2: CGFloat = 0
        var h4: CGFloat = 0
    }

    let w1: CGFloat
    let w2: CGFloat
    let branchWidth: CGFloat

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache.width = -1 }

    private func ensureMeasured(totalW: CGFloat, subviews: Subviews, cache: inout Cache) {
        let avail = max(0, totalW - branchWidth * 2)
        let c1 = (avail * w1).rounded(.down)
        let c2 = (avail * w2).rounded(.down)
        let c3 = max(0, avail - c1 - c2)
        if cache.width >= 0, cache.c1 == c1, cache.c2 == c2, cache.c3 == c3 { return }
        cache.width = totalW
        cache.c1 = c1
        cache.c2 = c2
        cache.c3 = c3
        cache.h0 = subviews[0].sizeThatFits(ProposedViewSize(width: c1, height: nil)).height
        cache.h2 = subviews[2].sizeThatFits(ProposedViewSize(width: c2, height: nil)).height
        cache.h4 = subviews[4].sizeThatFits(ProposedViewSize(width: c3, height: nil)).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard subviews.count == 5 else { return .zero }
        let totalW = proposal.width ?? 360
        ensureMeasured(totalW: totalW, subviews: subviews, cache: &cache)
        return CGSize(width: totalW, height: max(68, cache.h0, cache.h2, cache.h4))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 5 else { return }
        ensureMeasured(totalW: bounds.width, subviews: subviews, cache: &cache)
        var x = bounds.minX
        let h = bounds.height
        subviews[0].place(at: CGPoint(x: x, y: bounds.minY + (h - cache.h0) / 2), proposal: ProposedViewSize(width: cache.c1, height: cache.h0))
        x += cache.c1
        subviews[1].place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: branchWidth, height: h))
        x += branchWidth
        subviews[2].place(at: CGPoint(x: x, y: bounds.minY + (h - cache.h2) / 2), proposal: ProposedViewSize(width: cache.c2, height: cache.h2))
        x += cache.c2
        subviews[3].place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: branchWidth, height: h))
        x += branchWidth
        subviews[4].place(at: CGPoint(x: x, y: bounds.minY + (h - cache.h4) / 2), proposal: ProposedViewSize(width: cache.c3, height: cache.h4))
    }
}

@MainActor
final class PowerFlowHysteresis {
    static let shared = PowerFlowHysteresis()

    private var lastSampleTime = -Double.infinity
    private var deficit = false
    private var charging = false
    private var enterDeficitTicks = 0
    private var exitDeficitTicks = 0

    func resolve(
        sampleTime: Double,
        cadence: Double,
        hasExternal: Bool,
        batteryWatts: Double?,
        live: Bool
    ) -> (deficit: Bool, charging: Bool) {
        let batW = batteryWatts ?? 0
        guard live else {
            return (hasExternal && batW < -0.4, hasExternal && batW > 0.4)
        }
        guard sampleTime.isFinite else {
            return (deficit, charging)
        }
        if abs(sampleTime - lastSampleTime) < 1e-6 {
            return (deficit, charging)
        }
        let resetGap = max(15.0, max(1.0, cadence) * 3.5)
        let reset = !lastSampleTime.isFinite || sampleTime < lastSampleTime || (sampleTime - lastSampleTime) > resetGap
        lastSampleTime = sampleTime
        guard hasExternal else {
            deficit = false
            charging = false
            enterDeficitTicks = 0
            exitDeficitTicks = 0
            return (false, false)
        }
        if reset {
            deficit = batW <= -0.65
            charging = !deficit && batW >= 0.60
            enterDeficitTicks = 0
            exitDeficitTicks = 0
            return (deficit, charging)
        }
        if deficit {
            enterDeficitTicks = 0
            if batW >= 0.2 {
                deficit = false
                exitDeficitTicks = 0
            } else if batW >= -0.15 {
                exitDeficitTicks += 1
                if exitDeficitTicks >= 2 {
                    deficit = false
                    exitDeficitTicks = 0
                }
            } else {
                exitDeficitTicks = 0
            }
        } else {
            exitDeficitTicks = 0
            if batW <= -1.8 {
                deficit = true
                enterDeficitTicks = 0
            } else if batW <= -0.65 {
                enterDeficitTicks += 1
                if enterDeficitTicks >= 2 {
                    deficit = true
                    enterDeficitTicks = 0
                }
            } else {
                enterDeficitTicks = 0
            }
        }
        if deficit {
            charging = false
        } else if charging {
            if batW <= 0.15 { charging = false }
        } else if batW >= 0.60 {
            charging = true
        }
        return (deficit, charging)
    }
}

struct PowerFlowDiagram: View, Equatable {
    let wide: Bool
    let adapterWatts: Double?
    let inputWatts: Double?
    let systemWatts: Double?
    let computeWatts: Double
    let cpuWatts: Double
    let gpuWatts: Double
    let aneWatts: Double?
    let dramWatts: Double?
    let batteryWatts: Double?
    let batteryState: Int
    var chargeReason: BatteryChargeReason = .normal
    var adapterPDHelp: String? = nil
    let isDeficit: Bool
    let isCharging: Bool
    let interactive: Bool
    let onInspectMetric: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct TopologyKey: Equatable {
        let external: Bool
        let deficit: Bool
        let charging: Bool
        let hasDram: Bool
        let hasOther: Bool
    }

    private static func q(_ v: Double?) -> Double? {
        guard let v, v.isFinite else { return nil }
        let mag = abs(v)
        if mag < 10 { return (v * 100).rounded() }
        if mag < 100 { return (v * 10).rounded() * 10 }
        return v.rounded() * 100
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wide == rhs.wide
            && lhs.batteryState == rhs.batteryState
            && lhs.chargeReason == rhs.chargeReason
            && lhs.adapterPDHelp == rhs.adapterPDHelp
            && lhs.isDeficit == rhs.isDeficit
            && lhs.isCharging == rhs.isCharging
            && lhs.interactive == rhs.interactive
            && q(lhs.adapterWatts) == q(rhs.adapterWatts)
            && q(lhs.inputWatts) == q(rhs.inputWatts)
            && q(lhs.systemWatts) == q(rhs.systemWatts)
            && q(lhs.computeWatts) == q(rhs.computeWatts)
            && q(lhs.cpuWatts) == q(rhs.cpuWatts)
            && q(lhs.gpuWatts) == q(rhs.gpuWatts)
            && q(lhs.aneWatts) == q(rhs.aneWatts)
            && q(lhs.dramWatts) == q(rhs.dramWatts)
            && q(lhs.batteryWatts) == q(rhs.batteryWatts)
    }

    @inline(never)
    var body: AnyView {
        let inpW = max(0, inputWatts ?? 0)
        let hasExternal = inpW > 0.5 || batteryState > 0
        let batW = batteryWatts ?? 0
        let deficit = hasExternal && isDeficit
        let charging = hasExternal && !deficit && isCharging
        let sysLoad = max(0, systemWatts ?? computeWatts)
        let dramW = dramWatts.map { max(0, $0) }
        let otherW: Double? = systemWatts.map { max(0, $0 - computeWatts - (dramW ?? 0)) }
        let nonComputeW = max(0, sysLoad - computeWatts)
        let isExternalFlow = hasExternal && (deficit || systemWatts != nil || inputWatts != nil || batteryWatts != nil)
        let topoKey = TopologyKey(external: isExternalFlow, deficit: deficit, charging: charging, hasDram: dramW != nil, hasOther: otherW != nil)

        if wide {
            return AnyView(erasedZStack {
                if isExternalFlow {
                    wideExternalBody(
                        inpW: inpW,
                        batW: batW,
                        isCharging: charging,
                        deficit: deficit,
                        sysLoad: sysLoad,
                        dramW: dramW,
                        otherW: otherW
                    )
                    .erasedTransition()
                } else {
                    wideBatteryOrDesktopBody(
                        sysLoad: sysLoad,
                        dramW: dramW,
                        otherW: otherW
                    )
                    .erasedTransition()
                }
            }
            .animation(PanelMotion.standard(reduced: reduced), value: topoKey))
        }

        // Half-width compact 2-column Y-branch
        let branchWidth: CGFloat = 18
        let stackSpacing: CGFloat = 3

        return AnyView(erasedZStack {
            if isExternalFlow {
                let drainW = abs(batW)
                let chargeW = max(0, batW)
                let denom = deficit ? max(inpW + drainW, 0.1) : max(sysLoad + chargeW, inpW, 0.1)

                let adapterNode = compactNode(
                    icon: "powerplug.fill",
                    title: L("输入"),
                    value: deficit ? MetricFormat.compactWatts(inpW) : (inputWatts.map(MetricFormat.compactWatts) ?? "—"),
                    tint: .green,
                    metric: "battery.inputPower",
                    prominent: !deficit
                )
                let systemNode = compactNode(
                    icon: "macbook",
                    title: L("消耗"),
                    value: MetricFormat.compactWatts(sysLoad),
                    tint: deficit ? .orange : .blue,
                    metric: systemWatts != nil ? "battery.systemLoad" : "power.total",
                    prominent: deficit
                )
                let batteryNode = compactNode(
                    icon: deficit ? "battery.50percent" : (charging ? "battery.100percent.bolt" : "battery.100percent"),
                    title: L("电池"),
                    value: deficit
                        ? ("−" + MetricFormat.compactWatts(drainW))
                        : (charging ? ("+" + MetricFormat.compactWatts(chargeW)) : MetricFormat.compactWatts(0)),
                    tint: deficit ? .orange : (charging ? .green : .secondary),
                    metric: "battery.watt",
                    prominent: false
                )
                let canvas = PowerFlowBranchCanvas(
                    branches: [
                        PowerFlowBranch(
                            sourceY: deficit ? 0.24 : 0.5,
                            targetY: deficit ? 0.5 : 0.24,
                            ratio: deficit ? inpW / denom : sysLoad / denom,
                            tint: deficit ? .green : .blue,
                            dashed: false,
                            arrow: !deficit
                        ),
                        PowerFlowBranch(
                            sourceY: deficit ? 0.76 : 0.5,
                            targetY: deficit ? 0.5 : 0.76,
                            ratio: deficit ? drainW / denom : chargeW / denom,
                            tint: deficit ? .orange : .green,
                            dashed: !deficit && !charging,
                            arrow: !deficit
                        ),
                    ],
                    trunkDotY: deficit ? nil : 0.5,
                    mergeArrowY: deficit ? 0.5 : nil,
                    mergeTint: deficit ? .orange : .clear
                )
                PowerFlowHalfExternalLayout(
                    branchWidth: branchWidth,
                    stackSpacing: stackSpacing,
                    deficitProgress: deficit ? 1 : 0
                ) {
                    adapterNode.zIndex(1)
                    systemNode.zIndex(1)
                    batteryNode.zIndex(2)
                    canvas.equatable().zIndex(0)
                }
                .erasedTransition()
            } else {
                let denom = max(sysLoad, computeWatts, 0.1)
                let sourceTitle = batteryWatts != nil ? L("电池") : L("整机")
                let sourceIcon = batteryWatts != nil ? "battery.75percent" : "bolt.fill"
                let sourceTint: Color = batteryWatts != nil ? .orange : .yellow
                let sourceMetric = batteryWatts != nil ? "battery.watt" : (systemWatts != nil ? "battery.systemLoad" : "power.total")
                let left = compactNode(icon: sourceIcon, title: sourceTitle, value: MetricFormat.compactWatts(sysLoad), tint: sourceTint, metric: sourceMetric, prominent: true)
                let right = erasedVStack(alignment: .leading, spacing: stackSpacing) {
                    compactNode(icon: "cpu", title: L("计算"), value: MetricFormat.compactWatts(computeWatts), tint: .blue, metric: "power.total")
                    compactNode(icon: "display", title: L("其他"), value: MetricFormat.compactWatts(nonComputeW), tint: .secondary, metric: systemWatts != nil ? "battery.systemLoad" : "power.total")
                }
                let canvas = PowerFlowBranchCanvas(
                    branches: [
                        PowerFlowBranch(sourceY: 0.5, targetY: 0.24, ratio: computeWatts / denom, tint: .blue, dashed: false, arrow: true),
                        PowerFlowBranch(sourceY: 0.5, targetY: 0.76, ratio: nonComputeW / denom, tint: .secondary, dashed: nonComputeW < 0.05, arrow: true),
                    ],
                    trunkDotY: 0.5,
                    mergeArrowY: nil,
                    mergeTint: .clear
                )
                halfFlowRow(left: left, canvas: canvas, branchWidth: branchWidth, right: right)
                    .erasedTransition()
            }
        }
        .animation(PanelMotion.standard(reduced: reduced), value: topoKey))
    }

    // MARK: - Wide 3-Column Energy Flow (Source → Distribution → Compute Breakdown)

    @inline(never)
    private func wideExternalBody(
        inpW: Double,
        batW: Double,
        isCharging: Bool,
        deficit: Bool,
        sysLoad: Double,
        dramW: Double?,
        otherW: Double?
    ) -> AnyView {
        // Unified External Power Topology: smoothly morphs between Normal (1→2→3) and Deficit (2→1→3)
        let drainW = abs(batW)
        let chargeW = max(0, batW)
        let denom1 = deficit ? max(inpW + drainW, 0.1) : max(sysLoad + chargeW, inpW, 0.1)
        let hasDram = dramW != nil
        let sysCenterY: CGFloat = hasDram ? 0.29 : 0.25
        let batCenterY: CGFloat = hasDram ? 0.71 : 0.75

        let idleTitle = chargeReason.shortLabel ?? L("待机")
        let idleTint: Color = (chargeReason == .thermalLimit || chargeReason == .slowCharger) ? .orange : .secondary
        let adapterNode = wideFlowNode(
            icon: "powerplug.fill",
            title: adapterWatts.map { L("适配器 %@", MetricFormat.display("battery.adapter", $0)) } ?? L("适配器输入"),
            value: deficit ? MetricFormat.compactWatts(inpW) : (inputWatts.map(MetricFormat.compactWatts) ?? "—"),
            detail: nil,
            tint: .green,
            prominent: !deficit,
            metric: "battery.inputPower"
        )
        .erasedHelp(adapterPDHelp ?? "")
        let systemNode = wideFlowNode(
            icon: "macbook",
            title: L("整机消耗"),
            value: MetricFormat.compactWatts(sysLoad),
            detail: deficit ? L("供电不足") : nil,
            tint: deficit ? .orange : .blue,
            prominent: deficit,
            metric: systemWatts != nil ? "battery.systemLoad" : "power.total"
        )
        let batteryNode = wideFlowNode(
            icon: deficit ? "battery.50percent" : (isCharging ? "battery.100percent.bolt" : "battery.100percent"),
            title: deficit ? L("电池补电") : (isCharging ? (chargeReason.shortLabel ?? L("充电中")) : idleTitle),
            value: deficit
                ? ("−" + MetricFormat.compactWatts(drainW))
                : (isCharging ? ("+" + MetricFormat.compactWatts(chargeW)) : MetricFormat.compactWatts(0)),
            detail: nil,
            tint: deficit ? .orange : (isCharging ? (chargeReason == .normal ? .green : .orange) : idleTint),
            prominent: false,
            metric: "battery.watt"
        )
        .erasedHelp((!deficit ? chargeReason.detailLabel : nil) ?? "")

        let branch1 = PowerFlowBranchCanvas(
            branches: [
                PowerFlowBranch(
                    sourceY: deficit ? 0.28 : 0.5,
                    targetY: deficit ? 0.5 : sysCenterY,
                    ratio: deficit ? inpW / denom1 : sysLoad / denom1,
                    tint: deficit ? .green : .blue,
                    dashed: false,
                    arrow: !deficit
                ),
                PowerFlowBranch(
                    sourceY: deficit ? 0.72 : 0.5,
                    targetY: deficit ? 0.5 : batCenterY,
                    ratio: deficit ? drainW / denom1 : chargeW / denom1,
                    tint: deficit ? .orange : .green,
                    dashed: !deficit && !isCharging,
                    arrow: !deficit
                ),
            ],
            trunkDotY: deficit ? nil : 0.5,
            mergeArrowY: deficit ? 0.5 : nil,
            mergeTint: deficit ? .orange : .clear
        )

        let (branch2, col3) = systemBreakdownStage(
            sourceY: deficit ? 0.5 : sysCenterY,
            sysLoad: sysLoad,
            dramW: dramW,
            otherW: otherW
        )

        return AnyView(PowerFlowExternalLayout(
            w1: 0.27,
            w2: 0.27,
            branchWidth: 18,
            stackSpacing: 5,
            deficitProgress: deficit ? 1 : 0
        ) {
            adapterNode.zIndex(1)
            systemNode.zIndex(1)
            batteryNode.zIndex(2)
            branch1.equatable().zIndex(0)
            branch2.equatable().zIndex(0)
            col3.zIndex(1)
        })
    }

    @inline(never)
    private func wideBatteryOrDesktopBody(
        sysLoad: Double,
        dramW: Double?,
        otherW: Double?
    ) -> AnyView {
        // Case 3: On Battery (or Desktop) — [Battery / Total] → [Compute + (DRAM) + Other] → [CPU / GPU / ANE]
        let hasDram = dramW != nil
        let isDesktopOnly = systemWatts == nil
        let desktopTotal = isDesktopOnly ? (computeWatts + (dramW ?? 0)) : sysLoad
        let denom1 = max(desktopTotal, computeWatts, 0.1)

        let sourceTitle = batteryWatts != nil ? L("电池供电") : L("总功耗")
        let sourceIcon = batteryWatts != nil ? "battery.75percent" : "bolt.fill"
        let sourceTint: Color = batteryWatts != nil ? .orange : .yellow
        let sourceMetric = batteryWatts != nil ? "battery.watt" : (systemWatts != nil ? "battery.systemLoad" : "power.total")

        let col1 = wideProminentNode(
            icon: sourceIcon,
            title: sourceTitle,
            value: MetricFormat.compactWatts(desktopTotal),
            detail: nil,
            tint: sourceTint,
            metric: sourceMetric
        )

        let col2: AnyView
        let branch1: PowerFlowBranchCanvas
        let computeCenterY: CGFloat

        if isDesktopOnly && !hasDram {
            // Desktop without DRAM telemetry: Source -> Compute -> CPU / GPU / ANE
            computeCenterY = 0.5
            col2 = wideProminentNode(
                icon: "cpu",
                title: L("计算功耗"),
                value: MetricFormat.compactWatts(computeWatts),
                detail: nil,
                tint: .blue,
                metric: "power.total"
            )
            branch1 = PowerFlowBranchCanvas(
                branches: [
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.5, ratio: 1, tint: .blue, dashed: false, arrow: true),
                ],
                trunkDotY: 0.5,
                mergeArrowY: nil,
                mergeTint: .clear
            )
        } else if hasDram && !isDesktopOnly, let dW = dramW, let oW = otherW {
            // On Battery with DRAM: Compute (top) + DRAM (mid) + Other (bottom)
            computeCenterY = 0.22
            col2 = erasedVStack(alignment: .leading, spacing: 4) {
                wideStackNode(icon: "cpu", title: L("计算功耗"), value: MetricFormat.compactWatts(computeWatts), tint: .blue, metric: "power.total")
                slimRailNode(label: "DRAM", value: MetricFormat.compactWatts(dW), tint: .orange, metric: "dram.power", dimmed: dW < 0.05)
                slimRailNode(label: L("其他功耗"), value: MetricFormat.compactWatts(oW), tint: .secondary, metric: "battery.systemLoad", dimmed: oW < 0.05)
            }
            branch1 = PowerFlowBranchCanvas(
                branches: [
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.22, ratio: computeWatts / denom1, tint: .blue, dashed: false, arrow: true),
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.62, ratio: dW / denom1, tint: .orange, dashed: dW < 0.05, arrow: true),
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.87, ratio: oW / denom1, tint: .secondary, dashed: oW < 0.05, arrow: true),
                ],
                trunkDotY: 0.5,
                mergeArrowY: nil,
                mergeTint: .clear
            )
        } else {
            // On Battery without DRAM, or Desktop with DRAM
            computeCenterY = 0.26
            let secondLabel = isDesktopOnly ? "DRAM" : L("其他功耗")
            let secondVal = isDesktopOnly ? (dramW ?? 0) : (otherW ?? 0)
            let secondIcon = isDesktopOnly ? "memorychip" : "display"
            let secondTint: Color = isDesktopOnly ? .orange : .secondary
            let secondMetric = isDesktopOnly ? "dram.power" : "battery.systemLoad"
            col2 = erasedVStack(alignment: .leading, spacing: 5) {
                wideStackNode(icon: "cpu", title: L("计算功耗"), value: MetricFormat.compactWatts(computeWatts), tint: .blue, metric: "power.total")
                wideStackNode(icon: secondIcon, title: secondLabel, value: MetricFormat.compactWatts(secondVal), tint: secondTint, metric: secondMetric)
            }
            branch1 = PowerFlowBranchCanvas(
                branches: [
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.26, ratio: computeWatts / denom1, tint: .blue, dashed: false, arrow: true),
                    PowerFlowBranch(sourceY: 0.5, targetY: 0.74, ratio: secondVal / denom1, tint: secondTint, dashed: secondVal < 0.05, arrow: true),
                ],
                trunkDotY: 0.5,
                mergeArrowY: nil,
                mergeTint: .clear
            )
        }

        // Column 3: Direct CPU / GPU / ANE compute rail fan-out
        let computeDenom = max(computeWatts, cpuWatts + gpuWatts + (aneWatts ?? 0), 0.1)
        let hasANE = aneWatts != nil
        let aW = max(0, aneWatts ?? 0)
        var railBranches: [PowerFlowBranch] = []
        if hasANE {
            railBranches = [
                PowerFlowBranch(sourceY: computeCenterY, targetY: 0.17, ratio: cpuWatts / computeDenom, tint: .blue, dashed: cpuWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: computeCenterY, targetY: 0.50, ratio: gpuWatts / computeDenom, tint: .purple, dashed: gpuWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: computeCenterY, targetY: 0.83, ratio: aW / computeDenom, tint: .mint, dashed: aW < 0.05, arrow: true),
            ]
        } else {
            railBranches = [
                PowerFlowBranch(sourceY: computeCenterY, targetY: 0.27, ratio: cpuWatts / computeDenom, tint: .blue, dashed: cpuWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: computeCenterY, targetY: 0.73, ratio: gpuWatts / computeDenom, tint: .purple, dashed: gpuWatts < 0.05, arrow: true),
            ]
        }
        let branch2 = PowerFlowBranchCanvas(branches: railBranches, trunkDotY: computeCenterY, mergeArrowY: nil, mergeTint: .clear)
        let col3 = erasedVStack(alignment: .leading, spacing: 4) {
            slimRailNode(label: "CPU", value: MetricFormat.compactWatts(cpuWatts), tint: .blue, metric: "cpu.power", dimmed: cpuWatts < 0.05, tall: true)
            slimRailNode(label: "GPU", value: MetricFormat.compactWatts(gpuWatts), tint: .purple, metric: "gpu.power", dimmed: gpuWatts < 0.05, tall: true)
            if hasANE {
                slimRailNode(label: "ANE", value: MetricFormat.compactWatts(aW), tint: .mint, metric: "ane.power", dimmed: aW < 0.05, tall: true)
            }
        }
        return wideThreeColumnRow(w1: 0.30, w2: 0.35, col1: col1, branch1: branch1, col2: col2, branch2: branch2, col3: col3)
    }

    @inline(never)
    private func systemBreakdownStage(
        sourceY: CGFloat,
        sysLoad: Double,
        dramW: Double?,
        otherW: Double?
    ) -> (PowerFlowBranchCanvas, AnyView) {
        let denom = max(sysLoad, computeWatts + (dramW ?? 0) + (otherW ?? 0), 0.1)
        let hasDram = dramW != nil
        let hasOther = otherW != nil
        let dW = dramW ?? 0
        let oW = otherW ?? 0

        let branches: [PowerFlowBranch]
        switch (hasDram, hasOther) {
        case (true, true):
            branches = [
                PowerFlowBranch(sourceY: sourceY, targetY: 0.27, ratio: computeWatts / denom, tint: .blue, dashed: computeWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: sourceY, targetY: 0.67, ratio: dW / denom, tint: .orange, dashed: dW < 0.05, arrow: true),
                PowerFlowBranch(sourceY: sourceY, targetY: 0.90, ratio: oW / denom, tint: .secondary, dashed: oW < 0.05, arrow: true),
            ]
        case (true, false):
            branches = [
                PowerFlowBranch(sourceY: sourceY, targetY: 0.34, ratio: computeWatts / denom, tint: .blue, dashed: computeWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: sourceY, targetY: 0.86, ratio: dW / denom, tint: .orange, dashed: dW < 0.05, arrow: true),
            ]
        case (false, true):
            branches = [
                PowerFlowBranch(sourceY: sourceY, targetY: 0.34, ratio: computeWatts / denom, tint: .blue, dashed: computeWatts < 0.05, arrow: true),
                PowerFlowBranch(sourceY: sourceY, targetY: 0.86, ratio: oW / denom, tint: .secondary, dashed: oW < 0.05, arrow: true),
            ]
        case (false, false):
            branches = [
                PowerFlowBranch(sourceY: sourceY, targetY: 0.50, ratio: computeWatts / denom, tint: .blue, dashed: computeWatts < 0.05, arrow: true),
            ]
        }
        let canvas = PowerFlowBranchCanvas(branches: branches, trunkDotY: sourceY, mergeArrowY: nil, mergeTint: .clear)

        let col3 = erasedVStack(alignment: .leading, spacing: 4) {
            computeBreakdownCard()
            if hasDram {
                slimRailNode(label: "DRAM", value: MetricFormat.compactWatts(dW), tint: .orange, metric: "dram.power", dimmed: dW < 0.05)
            }
            if hasOther {
                slimRailNode(label: L("其他功耗"), value: MetricFormat.compactWatts(oW), tint: .secondary, metric: "battery.systemLoad", dimmed: oW < 0.05)
            }
        }
        return (canvas, col3)
    }

    @inline(never)
    private func computeBreakdownCard() -> AnyView {
        let aW = max(0, aneWatts ?? 0)
        let sum = max(computeWatts, cpuWatts + gpuWatts + aW, 0.05)
        var segs: [ProgressBarSegment] = [
            ProgressBarSegment(fraction: cpuWatts / sum, color: .blue),
            ProgressBarSegment(fraction: gpuWatts / sum, color: .purple),
        ]
        if aneWatts != nil {
            segs.append(ProgressBarSegment(fraction: aW / sum, color: .mint))
        }

        let header = erasedHStack(spacing: 4) {
            uiIcon("cpu", size: 9, weight: .semibold, color: .blue)
            uiText(L("计算功耗"), size: 9.5, weight: .semibold, style: .secondary, lineLimit: 1, minScale: 0.72)
            Spacer(minLength: 2)
            uiText(MetricFormat.compactWatts(computeWatts), size: 11.5, weight: .bold, design: .rounded, color: .blue, monospacedDigit: true, lineLimit: 1)
                .erasedFixedSize()
        }

        let rails = erasedHStack(spacing: 4) {
            computeRailColumn(label: "CPU", watts: cpuWatts, tint: .blue, metric: "cpu.power")
            computeRailColumn(label: "GPU", watts: gpuWatts, tint: .purple, metric: "gpu.power")
            if aneWatts != nil {
                computeRailColumn(label: "ANE", watts: aW, tint: .mint, metric: "ane.power")
            }
        }

        return erasedVStack(alignment: .leading, spacing: 4) {
            tileMetricLink(header, metric: "power.total", interactive: interactive, inspect: onInspectMetric)
            SegmentedProgressBar(segments: segs, height: 3.5)
            rails
        }
        .padding(horizontal: 7, vertical: 5.5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 7.5,
            fill: Color.blue.opacity(0.065),
            stroke: Color.blue.opacity(0.20),
            lineWidth: 0.65
        )
    }

    @inline(never)
    private func computeRailColumn(label: String, watts: Double, tint: Color, metric: String) -> AnyView {
        let dimmed = watts < 0.05
        let col = erasedVStack(alignment: .leading, spacing: 1) {
            erasedHStack(spacing: 2.5) {
                uiDot(tint, size: 4.5)
                uiText(label, size: 8.5, weight: .medium, style: .secondary, lineLimit: 1)
            }
            uiText(MetricFormat.compactWatts(watts), size: 10, weight: .semibold, design: .rounded, color: primaryInk(0.9), monospacedDigit: true, lineLimit: 1, minScale: 0.82)
        }
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .erasedOpacity(dimmed ? 0.45 : 1)
        return tileMetricLink(col, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }

    @inline(never)
    private func slimRailNode(
        label: String,
        value: String,
        tint: Color,
        metric: String,
        dimmed: Bool = false,
        tall: Bool = false
    ) -> AnyView {
        let dotColor = tint == .secondary ? primaryInk(0.55) : tint
        let valColor = tint == .secondary ? primaryInk(0.85) : tint
        let row = erasedHStack(spacing: 4) {
            uiDot(dotColor, size: 5)
            uiText(label, size: tall ? 10 : 9.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.72)
            Spacer(minLength: 2)
            uiText(value, size: tall ? 11.5 : 10.5, weight: .bold, design: .rounded, color: valColor, monospacedDigit: true, lineLimit: 1)
                .erasedFixedSize()
        }
        .padding(horizontal: 7, vertical: tall ? 5.5 : 3.5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 6.5,
            fill: tint.opacity(dimmed ? 0.03 : 0.06),
            stroke: tint.opacity(dimmed ? 0.10 : 0.17),
            lineWidth: 0.6
        )
        .erasedOpacity(dimmed ? 0.62 : 1)
        return tileMetricLink(row, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }

    @inline(never)
    private func wideFlowNode(
        icon: String,
        title: String,
        value: String,
        detail: String?,
        tint: Color,
        prominent: Bool,
        metric: String
    ) -> AnyView {
        let accent = tint == .secondary ? primaryInk(0.65) : tint
        let valueColor: Color = prominent ? .primary : (tint == .secondary ? primaryInk(0.85) : tint)
        let box = erasedVStack(alignment: .leading, spacing: prominent ? 2 : 1.5) {
            erasedHStack(spacing: 3.5) {
                uiIcon(icon, size: 9, weight: .semibold, color: accent)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                uiText(title, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.72)
            }
            uiText(value, size: prominent ? 14.5 : 12.5, weight: .bold, design: .rounded, color: valueColor, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
                .erasedFixedSize()
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
            if let detail, !detail.isEmpty {
                uiText(detail, size: 8.5, style: .tertiary, monospacedDigit: true, lineLimit: 1, minScale: 0.78)
                    .erasedTransition(.badge, reduced: reduced)
            }
        }
        .padding(horizontal: prominent ? 7.5 : 7, vertical: prominent ? 7 : 5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 7.5,
            fill: tint.opacity(prominent ? 0.095 : 0.06),
            stroke: tint.opacity(prominent ? 0.28 : 0.16),
            lineWidth: 0.65
        )
        return tileMetricLink(box, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }

    @inline(never)
    private func wideProminentNode(
        icon: String,
        title: String,
        value: String,
        detail: String?,
        tint: Color,
        metric: String
    ) -> AnyView {
        let accent = tint == .secondary ? primaryInk(0.65) : tint
        let box = erasedVStack(alignment: .leading, spacing: 2) {
            erasedHStack(spacing: 3.5) {
                uiIcon(icon, size: 9, weight: .semibold, color: accent)
                uiText(title, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.78)
            }
            uiText(value, size: 15, weight: .bold, design: .rounded, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
                .erasedFixedSize()
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
            if let detail, !detail.isEmpty {
                uiText(detail, size: 8.5, style: .tertiary, monospacedDigit: true, lineLimit: 1, minScale: 0.78)
            }
        }
        .padding(horizontal: 7.5, vertical: 7)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 7.5,
            fill: tint.opacity(0.095),
            stroke: tint.opacity(0.28),
            lineWidth: 0.65
        )
        return tileMetricLink(box, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }

    @inline(never)
    private func wideStackNode(
        icon: String,
        title: String,
        value: String,
        tint: Color,
        metric: String
    ) -> AnyView {
        let accent = tint == .secondary ? primaryInk(0.65) : tint
        let box = erasedVStack(alignment: .leading, spacing: 1.5) {
            erasedHStack(spacing: 3.5) {
                uiIcon(icon, size: 9, weight: .semibold, color: accent)
                uiText(title, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.72)
            }
            uiText(value, size: 12.5, weight: .bold, design: .rounded, color: tint == .secondary ? primaryInk(0.85) : tint, monospacedDigit: true, lineLimit: 1)
                .erasedFixedSize()
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(horizontal: 7, vertical: 5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 7.5,
            fill: tint.opacity(0.06),
            stroke: tint.opacity(0.16),
            lineWidth: 0.65
        )
        return tileMetricLink(box, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }

    @inline(never)
    private func wideThreeColumnRow(
        w1: CGFloat,
        w2: CGFloat,
        col1: AnyView,
        branch1: PowerFlowBranchCanvas,
        col2: AnyView,
        branch2: PowerFlowBranchCanvas,
        col3: AnyView
    ) -> AnyView {
        AnyView(PowerFlowColumnsLayout(w1: w1, w2: w2, branchWidth: 18) {
            col1
            branch1.equatable()
            col2
            branch2.equatable()
            col3
        })
    }

    @inline(never)
    private func halfFlowRow(left: AnyView, canvas: PowerFlowBranchCanvas, branchWidth: CGFloat, right: AnyView) -> AnyView {
        erasedHStack(alignment: .center, spacing: 0) {
            left.erasedFlexFrame(maxWidth: .infinity)
            canvas.equatable().erasedFrame(width: branchWidth, height: 54)
            right.erasedFlexFrame(maxWidth: .infinity)
        }
    }

    @inline(never)
    private func compactNode(
        icon: String,
        title: String,
        value: String,
        tint: Color,
        metric: String,
        prominent: Bool = false
    ) -> AnyView {
        let accent = tint == .secondary ? primaryInk(0.65) : tint
        let box = erasedVStack(alignment: .leading, spacing: prominent ? 2 : 0.5) {
            erasedHStack(spacing: 3) {
                uiIcon(icon, size: prominent ? 8.5 : 7.5, weight: .semibold, color: accent)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                uiText(title, size: prominent ? 9 : 8.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.8)
            }
            .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
            uiText(value, size: prominent ? 12.5 : 10.5, weight: .bold, design: .rounded, color: prominent ? .primary : (tint == .secondary ? primaryInk(0.88) : tint), monospacedDigit: true, lineLimit: 1)
                .erasedFixedSize()
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(horizontal: 5.5, vertical: prominent ? 5.5 : 2.5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(
            radius: 6.5,
            fill: tint.opacity(prominent ? 0.095 : 0.06),
            stroke: tint.opacity(prominent ? 0.28 : 0.16),
            lineWidth: 0.65
        )
        return tileMetricLink(box, metric: metric, interactive: interactive, inspect: onInspectMetric)
    }
}

// MARK: - 4. Disk Read/Write Pulse Heatmap (Dual-Row 60s Log-Scaled Activity)

struct DiskPulseHeatmapCanvas: View, Equatable {
    /// 0...255 log-scaled intensity per bucket
    let readBins: [UInt8]
    let writeBins: [UInt8]

    static func binRates(_ points: [MetricPoint]?, end: Double, count: Int) -> [UInt8] {
        var bins = [UInt8](repeating: 0, count: count)
        guard let points, !points.isEmpty, count > 0 else { return bins }
        let start = end - 60.0
        let span = 60.0 / Double(count)
        for pt in points where pt.timestamp >= start && pt.timestamp <= end {
            let idx = min(count - 1, max(0, Int((pt.timestamp - start) / span)))
            // Log10 scale from ~4 KB/s (3.6) to ~1 GB/s (9.0)
            let v = max(0, pt.value)
            let norm: Double = v < 1024 ? 0 : min(1, max(0.12, (log10(v) - 3.6) / 5.4))
            let q = UInt8((norm * 255).rounded())
            if q > bins[idx] { bins[idx] = q }
        }
        return bins
    }

    @inline(never)
    var body: some View {
        Canvas { context, size in
            let count = min(readBins.count, writeBins.count)
            guard count > 0, size.width > 6, size.height > 8 else { return }
            let colGap: CGFloat = count > 16 ? 2 : 2.5
            let rowGap: CGFloat = 3
            let cellW = (size.width - colGap * CGFloat(count - 1)) / CGFloat(count)
            guard cellW > 0 else { return }
            let rowH = max(4, (size.height - rowGap) / 2)
            let radius = min(2.4, cellW * 0.3)

            func drawRow(_ bins: [UInt8], y: CGFloat, tint: Color) {
                for i in 0..<count {
                    let x = CGFloat(i) * (cellW + colGap)
                    let rect = CGRect(x: x, y: y, width: cellW, height: rowH)
                    let p = Path(roundedRect: rect, cornerRadius: radius)
                    context.fill(p, with: .color(primaryInk(0.06)))
                    let q = bins[i]
                    if q > 0 {
                        let alpha = 0.22 + (Double(q) / 255.0) * 0.74
                        context.fill(p, with: .color(tint.opacity(alpha)))
                    }
                }
            }
            drawRow(readBins, y: 0, tint: .cyan)
            drawRow(writeBins, y: rowH + rowGap, tint: .orange)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 5. Network Duplex Mirrored Waveform (Smooth Monotone Spline: Top Download / Bottom Upload)

struct DuplexWaveformCanvas: View, Equatable {
    let down: [MetricPoint]
    let up: [MetricPoint]
    let end: Double

    init(down: [MetricPoint]?, up: [MetricPoint]?, end: Double) {
        self.down = down ?? []
        self.up = up ?? []
        self.end = end
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        Int(lhs.end) == Int(rhs.end)
            && lhs.down.count == rhs.down.count
            && lhs.down.last?.timestamp == rhs.down.last?.timestamp
            && lhs.down.last?.value == rhs.down.last?.value
            && lhs.up.count == rhs.up.count
            && lhs.up.last?.timestamp == rhs.up.last?.timestamp
            && lhs.up.last?.value == rhs.up.last?.value
    }

    @inline(never)
    var body: some View {
        Canvas { context, size in
            guard size.width > 6, size.height > 8 else { return }
            let pad: CGFloat = 1.5
            let usableW = max(1, size.width - pad * 2)
            let midY = size.height / 2
            let halfH = max(3, midY - pad)

            // Shared vertical peak across both directions over the visible window.
            var peak = 1024.0
            for pt in down where pt.value.isFinite && pt.value > peak { peak = pt.value }
            for pt in up where pt.value.isFinite && pt.value > peak { peak = pt.value }

            // Subtle center axis
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(primaryInk(0.10)), style: StrokeStyle(lineWidth: 0.6))

            func drawHalf(_ series: [MetricPoint], upward: Bool, tint: Color, fillAlpha: Double) {
                guard !series.isEmpty else { return }
                func point(at index: Int) -> CGPoint {
                    let sample = series[index]
                    let xFrac = min(max(1 - (end - sample.timestamp) / 60, 0), 1)
                    let v = sample.value.isFinite ? max(0, sample.value) : 0
                    let amp = CGFloat(min(v / peak, 1)) * halfH
                    return CGPoint(x: xFrac * usableW + pad, y: upward ? (midY - amp) : (midY + amp))
                }

                var stroke = Path()
                var area = Path()
                ChartCurve.forEachSegment(in: series) { range in
                    ChartCurve.append(range, point: point, baseline: midY, stroke: &stroke, area: &area)
                }

                let gradient = Gradient(colors: [tint.opacity(fillAlpha), tint.opacity(0.015)])
                let gradStart = CGPoint(x: 0, y: upward ? pad : (size.height - pad))
                context.fill(area, with: .linearGradient(gradient, startPoint: gradStart, endPoint: CGPoint(x: 0, y: midY)))
                context.stroke(stroke, with: .color(tint), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                context.drawHaloDot(
                    at: point(at: series.count - 1),
                    outer: upward ? 2.6 : 0,
                    inner: upward ? 1.5 : 1.25,
                    color: tint
                )
            }

            drawHalf(down, upward: true, tint: .cyan, fillAlpha: 0.25)
            drawHalf(up, upward: false, tint: .blue, fillAlpha: 0.22)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 6. Thermal Multi-Zone Matrix (CPU / GPU / SoC / ANE / Battery)

struct ThermalZoneEntry: Equatable {
    let label: String
    let metricKey: String
    let temp: Double
}

@inline(never)
private func matrixCapsuleBar(fraction: Double, tint: Color, fillOpacity: Double, hideEmpty: Bool = false) -> AnyView {
    let clamped = min(max(fraction, 0), 1)
    let visible = (!hideEmpty || clamped > 0.005) ? max(0.04, clamped) : 0
    return AnyView(MiniProgressBar(fraction: visible, tint: tint.opacity(fillOpacity), height: 5))
}

struct ThermalZoneMatrixView: View, Equatable {
    let zones: [ThermalZoneEntry]
    let hottestKey: String?
    let interactive: Bool
    let onInspectMetric: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.zones == rhs.zones && lhs.hottestKey == rhs.hottestKey && lhs.interactive == rhs.interactive
    }

    @inline(never)
    var body: AnyView {
        erasedVStack(alignment: .leading, spacing: 4) {
            ForEach(zones, id: \.metricKey) { zone in
                let frac = min(max((zone.temp - 25) / 75, 0.06), 1.0)
                let tint = TickerMeta.temperatureColor(zone.temp)
                let hottest = zone.metricKey == hottestKey && zones.count > 1
                let row = erasedHStack(spacing: 5) {
                    uiText(zone.label, size: 9.5, weight: hottest ? .semibold : .medium, color: hottest ? .primary : .secondary, lineLimit: 1)
                        .erasedFrame(width: 28, alignment: .leading)
                    matrixCapsuleBar(fraction: frac, tint: tint, fillOpacity: hottest ? 0.92 : 0.72)
                    uiText("\(Int(zone.temp.rounded()))°", size: 10, weight: hottest ? .bold : .medium, design: .rounded, color: hottest ? tint : primaryInk(0.85), monospacedDigit: true)
                        .erasedFrame(width: 24, alignment: .trailing)
                }
                tileMetricLink(row, metric: zone.metricKey, interactive: interactive, inspect: onInspectMetric)
            }
        }
    }
}

// MARK: - 6b. GPU Pipeline Matrix (Renderer / Tiler / VRAM / ANE)

struct GPUPipelineRowData: Equatable {
    let label: String
    let metricKey: String
    let fraction: Double
    let valueText: String
    let tint: Color
}

struct GPUPipelineMatrixView: View, Equatable {
    let rows: [GPUPipelineRowData]
    let wide: Bool
    let interactive: Bool
    let onInspectMetric: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rows == rhs.rows && lhs.wide == rhs.wide && lhs.interactive == rhs.interactive
    }

    @inline(never)
    var body: AnyView {
        erasedVStack(alignment: .leading, spacing: 4.5) {
            ForEach(rows, id: \.metricKey) { item in
                let frac = min(max(item.fraction, 0), 1)
                let row = erasedHStack(spacing: 5) {
                    uiText(item.label, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.78)
                        .erasedFrame(width: wide ? 46 : 42, alignment: .leading)
                    matrixCapsuleBar(fraction: frac, tint: item.tint, fillOpacity: 0.84, hideEmpty: true)
                    uiText(item.valueText, size: 10, weight: .semibold, design: .rounded, color: primaryInk(frac > 0.005 ? 0.88 : 0.42), monospacedDigit: true, lineLimit: 1, minScale: 0.78)
                        .erasedFrame(width: wide ? 80 : 40, alignment: .trailing)
                        .erasedFixedSize(horizontal: false, vertical: true)
                }
                tileMetricLink(row, metric: item.metricKey, interactive: interactive, inspect: onInspectMetric)
            }
        }
    }
}

// MARK: - 6c. Network Copyable IP Pill (Zero-Timer Auto-Reset via Sample Timestamp)

struct NetworkCopyBadge: View {
    let label: String
    let ip: String
    let tint: Color
    let timestamp: Double
    let interactive: Bool

    @ViewState private var copiedAt: Double?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var copied: Bool {
        guard let copiedAt else { return false }
        return timestamp - copiedAt < 2.2
    }

    @inline(never)
    var body: AnyView {
        let pill = StatusPill(
            text: copied ? "✓ \(L("已复制"))" : label,
            color: copied ? .green : tint,
            compact: true
        )
        guard interactive, !ip.isEmpty else { return AnyView(pill) }
        return AnyView(_erasedPlainButton(label: AnyView(pill)) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ip, forType: .string)
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                copiedAt = timestamp
            }
        }
        .erasedHelp(copied ? L("已复制") : L("点击复制本机 IP：%@", ip))
        .onChange(of: timestamp) { _, now in
            if let at = copiedAt, now - at >= 2.2 {
                withAnimation(PanelMotion.quick(reduced: reduced)) {
                    copiedAt = nil
                }
            }
        })
    }
}

private struct TileOutlineOverlay: View {
    let color: Color?
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(color ?? .clear, lineWidth: width)
            .animation(PanelMotion.standard(reduced: reduced), value: color)
            .allowsHitTesting(false)
    }
}

extension AnyView {
    // Keep the content identity stable and fade the stroke smoothly when animated.
    @inline(never)
    func tileOutline(_ color: Color?, width: CGFloat = 1, animated: Bool = false) -> AnyView {
        if animated {
            return AnyView(overlay {
                TileOutlineOverlay(color: color, width: width)
            })
        }
        return AnyView(overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(color ?? .clear, lineWidth: width)
                .allowsHitTesting(false)
        })
    }
}

extension SurfaceCard {
    @inline(never)
    func activityTileHover(interactive: Bool, hovered: Binding<Bool>, reduced: Bool) -> AnyView {
        AnyView(AnyView(self)
            .tileOutline(interactive && hovered.wrappedValue ? accentInk(0.35) : nil)
            .animation(PanelMotion.micro(reduced: reduced), value: hovered.wrappedValue)
            .onHover { over in
                if interactive { hovered.wrappedValue = over }
            })
    }
}

// MARK: - 7. Local Dev Ports Tile (Independent Tile, Reuses PortScanner)

struct PortsTile: View, Equatable {
    let model: OverviewPorts
    private let language = L10n.resolved

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.wide == rhs.wide && lhs.interactive == rhs.interactive && lhs.language == rhs.language
    }

    let wide: Bool
    let interactive: Bool
    let onInspectPort: (PortRow?, Bool) -> Void

    @ViewState private var devOnly = true
    @ViewState private var cardHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let rows = devOnly ? model.dev : model.all
        let displayCount = wide ? 5 : 4
        let headerTitle = erasedHStack(spacing: 4.5) {
            uiIcon("point.3.connected.trianglepath.dotted", size: 11, weight: .semibold, color: .green)
            uiText(L("本地服务"), size: 11.5, weight: .semibold, style: .secondary, lineLimit: 1, minScale: 0.88)
            if !rows.isEmpty {
                StatusPill(text: rows.count == 6 ? "6+" : "\(rows.count)", color: .green, compact: !wide)
            }
        }

        return SurfaceCard(padding: 10, cornerRadius: 11) {
            erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 5) {
                    if interactive {
                        _erasedPlainButton(label: headerTitle.erasedContentRect()) {
                            onInspectPort(nil, devOnly)
                        }
                        .erasedHelp(L("打开完整端口列表"))
                    } else {
                        headerTitle
                    }
                    Spacer(minLength: 4)
                    if wide {
                        scopeButton(title: L("开发"), active: devOnly) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) { devOnly = true }
                        }
                        scopeButton(title: L("全部"), active: !devOnly) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) { devOnly = false }
                        }
                    } else {
                        let scopePill = uiText(devOnly ? L("开发") : L("全部"), size: 9.5, weight: .semibold, color: .accentColor)
                            .padding(horizontal: 5, vertical: 1.5)
                            .erasedCapsuleSurface(fill: accentInk(0.11))
                        if interactive {
                            _erasedPlainButton(label: scopePill) {
                                withAnimation(PanelMotion.quick(reduced: reduced)) { devOnly.toggle() }
                            }
                        } else {
                            scopePill
                        }
                    }
                    if interactive {
                        erasedPlainButton { onInspectPort(nil, devOnly) } label: {
                            uiIcon("chevron.right", size: 9.5, weight: .semibold, style: .tertiary)
                                .erasedFrame(width: 14, height: 14)
                        }
                        .erasedHelp(L("打开完整端口列表"))
                    }
                }

                if !model.loaded {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 4)
                        uiText(L("正在扫描端口…"), size: 11, style: .tertiary)
                        Spacer(minLength: 4)
                    }
                } else if rows.isEmpty {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 4)
                        uiText(devOnly ? L("暂无运行中的开发服务") : L("暂无监听端口"), size: 11, style: .tertiary)
                        Spacer(minLength: 4)
                    }
                } else if wide {
                    erasedVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows.prefix(displayCount)) { row in
                            widePortRow(row)
                        }
                    }
                } else {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        halfPortGrid(rows.prefix(displayCount))
                        Spacer(minLength: 0)
                    }
                }
            }
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .activityTileHover(interactive: interactive, hovered: $cardHovered, reduced: reduced)
    }

    @inline(never)
    private func scopeButton(title: String, active: Bool, action: @escaping () -> Void) -> AnyView {
        erasedPlainButton(action: action) {
            uiText(title, size: 10.5, weight: active ? .semibold : .regular, color: active ? .accentColor : .secondary)
                .padding(horizontal: 4, vertical: 1)
                .erasedContentRect()
        }
        .erasedDisabled(!interactive)
    }

    @inline(never)
    private func attachPortContextMenu(_ content: AnyView, row: PortRow, webURL: URL?) -> AnyView {
        guard interactive else { return content }
        return AnyView(content.contextMenu {
            if let webURL {
                Button {
                    NSWorkspace.shared.open(webURL)
                } label: {
                    Label(L("打开网页"), systemImage: "safari")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(webURL.absoluteString, forType: .string)
                } label: {
                    Label(L("复制地址"), systemImage: "doc.on.doc")
                }
                Divider()
            }
            Button {
                onInspectPort(row, devOnly)
            } label: {
                Label(L("查看进程详情"), systemImage: "info.circle")
            }
        })
    }

    @inline(never)
    private func widePortRow(_ row: PortRow) -> AnyView {
        let scope = PortScanner.bindScope(for: row.localAddress)
        let webURL = PortsModel.browserURL(for: row)
        let line = erasedHStack(spacing: 6) {
            uiDot(Color.green.opacity(0.88), size: 5.5)
            uiText(":\(row.localPort)", size: 11, weight: .semibold, design: .monospaced)
                .erasedFrame(width: 46, alignment: .leading)
            uiText(row.name, size: 11.5, weight: .medium, lineLimit: 1)
            Spacer(minLength: 4)
            uiText(scope == "*" ? L("所有接口") : scope, size: 10, style: .tertiary, lineLimit: 1)
            if interactive, let webURL {
                erasedPlainButton {
                    NSWorkspace.shared.open(webURL)
                } label: {
                    uiIcon("arrow.up.right.square", size: 10.5, color: accentInk(0.85))
                        .erasedFrame(width: 18, height: 18)
                        .erasedContentRect()
                }
                .erasedHelp(L("在浏览器中打开 %@", webURL.absoluteString))
            }
        }
        guard interactive else {
            return line.padding(horizontal: 5, vertical: 3)
        }
        let btn = AnyView(ScrollHoverRowButton(hoverID: "tile-port:\(row.localPort):\(row.pid)", hPad: 5, vPad: 3, radius: 6) {
            onInspectPort(row, devOnly)
        } label: { _ in line })
        return attachPortContextMenu(btn, row: row, webURL: webURL)
    }

    @inline(never)
    private func halfPortGrid(_ rows: ArraySlice<PortRow>) -> AnyView {
        let cols = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]
        return AnyView(LazyVGrid(columns: cols, alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                let webURL = PortsModel.browserURL(for: row)
                let content = erasedHStack(spacing: 3) {
                    uiDot(Color.green.opacity(0.85), size: 4.5)
                    uiText(":\(row.localPort)", size: 10, weight: .semibold, design: .monospaced, lineLimit: 1)
                        .erasedFixedSize(horizontal: true, vertical: false)
                    uiText(row.name, size: 9.5, style: .secondary, lineLimit: 1)
                    Spacer(minLength: 0)
                }

                if interactive {
                    let btn = AnyView(ScrollHoverRowButton(
                        hoverID: "tile-port-chip:\(row.localPort):\(row.pid)",
                        hPad: 0,
                        vPad: 0,
                        radius: 6,
                        hoverFill: .clear
                    ) {
                        onInspectPort(row, devOnly)
                    } label: { hovered in
                        content
                            .padding(horizontal: 5, vertical: 4)
                            .erasedRoundedFill(primaryInk(hovered ? 0.095 : 0.045), radius: 6)
                    })
                    attachPortContextMenu(btn, row: row, webURL: webURL)
                } else {
                    content
                        .padding(horizontal: 5, vertical: 4)
                        .erasedRoundedFill(primaryInk(0.045), radius: 6)
                }
            }
        })
    }
}


extension PanelSnapshot {
    func powerSummary(_ key: String) -> String? {
        guard let points = recent[key], !points.isEmpty else { return nil }
        var sum = 0.0, peak = 0.0
        for point in points {
            sum += point.value
            peak = max(peak, point.max)
        }
        return L("平均 %@ · 峰值 %@", MetricFormat.compactWatts(sum / Double(points.count)), MetricFormat.compactWatts(peak))
    }
}

func powerRemainder(_ values: [String: Double]) -> Double? {
    guard let system = values["battery.systemLoad"], let compute = values["power.total"],
          let dram = values["dram.power"] else { return nil }
    let remaining = system - compute - dram / 1000
    return remaining >= 0 ? remaining : nil
}
