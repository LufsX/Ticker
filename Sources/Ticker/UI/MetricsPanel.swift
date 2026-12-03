import SwiftUI

final class PanelModel: ObservableObject {
    @Published var snapshot: PanelSnapshot?
    @Published var collapsedCards: Set<String> = []

    func toggleCollapsed(_ card: String) {
        if collapsedCards.contains(card) { collapsedCards.remove(card) }
        else { collapsedCards.insert(card) }
    }
}

struct MetricsPanel: View {
    @ObservedObject var model: PanelModel
    let cards: [String]
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    private var snapshot: PanelSnapshot? { model.snapshot }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if cards.isEmpty {
                    EmptyStateView(
                        icon: "square.grid.2x2",
                        title: L("尚未选择概览卡片"),
                        detail: L("在设置中勾选想要监控的硬件卡片"),
                        actionTitle: L("前往设置"),
                        action: onOpenSettings
                    )
                } else if snapshot?.values.isEmpty != false {
                    EmptyStateView(
                        icon: "waveform.path.ecg",
                        title: L("正在采集硬件数据…"),
                        detail: L("首次采样通常在 1 秒内完成")
                    )
                } else {
                    ForEach(cards, id: \.self) { card in
                        cardSection(card)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private func cardSection(_ card: String) -> some View {
        if let reading = headline(for: card) {
            metricCard(card, value: reading.value, hero: reading.text, heroColor: reading.tint)
        }
    }

    private func headline(for card: String) -> (value: Double?, text: String?, tint: Color)? {
        let key: String
        switch card {
        case "cpu": key = "cpu.usage"
        case "gpu": key = "gpu.usage"
        case "memory": key = "mem.pct"
        case "swap": key = "swap.used"
        case "network": key = "net.down"
        case "thermal": key = "temp.cpu"
        case "fan": key = "fan.rpm"
        case "disk": key = "disk.free"
        case "battery": key = "battery.pct"
        default: return nil
        }
        let value = snapshot?.values[key]
        if value == nil && (card == "fan" || card == "battery") { return nil }
        let tint: Color
        switch card {
        case "cpu", "gpu", "memory":
            tint = value.map { TickerMeta.loadColor(percent: $0, base: TickerMeta.card(card).tint) } ?? .secondary
        case "thermal": tint = value.map(TickerMeta.temperatureColor) ?? .orange
        case "battery": tint = (value ?? 0) <= 20 ? .red : (value ?? 0) <= 40 ? .orange : .green
        case "disk":
            if let total = snapshot?.values["disk.total"], total > 0, let free = value {
                let usedFraction = min(max((total - free) / total, 0), 1)
                tint = usedFraction >= 0.90 ? .red : usedFraction >= 0.80 ? .orange : .secondary
            } else {
                tint = .secondary
            }
        default: tint = TickerMeta.card(card).tint
        }
        let text = value.map { (card == "network" ? "↓ " : "") + MetricFormat.display(key, $0) }
        return (value, text, tint)
    }

    private func metricCard(_ id: String, value: Double?, hero: String?, heroColor: Color) -> some View {
        let meta = TickerMeta.card(id)
        let collapsed = model.collapsedCards.contains(id)
        return SurfaceCard(padding: 10, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 7) {
                MetricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id) }
                }

                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 5) {
                        MetricCardRows(card: id, value: value, heroColor: heroColor, snapshot: snapshot,
                                       cards: cards, matchedMetric: matchedMetric, metricNamespace: metricNamespace,
                                       onInspectMetric: onInspectMetric)
                    }
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: collapsed)
        }
    }

}

private struct MetricCardRows: View {
    let card: String
    let value: Double?
    let heroColor: Color
    let snapshot: PanelSnapshot?
    let cards: [String]
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void

    private var coreIDs: [Int] {
        guard let snapshot else { return [] }
        return snapshot.values.keys.compactMap { key in
            key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
        }.sorted()
    }

    var body: some View {
        switch card {
        case "cpu":
            if let usage = value {
                MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
            }
            metricRow("cpu.usage", label: L("总占用率"), percent: true, tint: heroColor)
            detailRow("cpu.freq.p", label: L("性能核频率"))
            detailRow("cpu.freq.e", label: L("能效核频率"))
            detailRow("cpu.power", label: L("CPU 功耗"))
            let ids = coreIDs
            if !ids.isEmpty {
                coreGrid(ids)
                    .padding(.top, 2)
            }
        case "gpu":
            if let usage = value {
                MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
            }
            metricRow("gpu.usage", label: L("图形占用"), percent: true, tint: heroColor)
            metricRow("gpu.power", label: L("GPU 功耗"), tint: .purple)
            detailRow("ane.power", label: L("神经引擎功耗"))
        case "memory":
            if let pct = value {
                MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5)
            }
            metricRow("mem.used", label: L("已用内存"), tint: .teal)
            detailRow("mem.wired", label: L("固定内存"))
            detailRow("mem.compressed", label: L("压缩内存"))
            if let pressure = snapshot?.values["mem.pressure"] {
                let info = TickerMeta.pressureInfo(pressure)
                PressureMetricRow(label: info.label, color: info.color) {
                    onInspectMetric("mem.pressure")
                }
            }
            if !cards.contains("swap") {
                metricRow("swap.used", label: L("交换空间"), tint: .indigo)
            }
        case "swap":
            metricRow("swap.used", label: L("已用交换"), tint: .indigo)
            detailRow("swap.total", label: L("交换总量"))
        case "network":
            metricRow("net.down", label: L("下行速率"), tint: .cyan)
            metricRow("net.up", label: L("上行速率"), tint: .blue)
        case "thermal":
            metricRow("temp.cpu", label: L("CPU 芯片"), tint: heroColor)
            metricRow("temp.gpu", label: L("GPU 传感器"), tint: .orange)
            detailRow("temp.soc", label: L("SoC 封装"))
            detailRow("temp.ane", label: L("神经引擎"))
            detailRow("power.total", label: L("总计算功耗"))
        case "fan":
            metricRow("fan.rpm", label: L("当前转速"), tint: .mint)
            detailRow("fan.target", label: L("目标转速"))
            detailRow("fan.min", label: L("最低转速"))
            detailRow("fan.max", label: L("最高转速"))
        case "disk":
            if let total = snapshot?.values["disk.total"], total > 0, let free = value {
                MiniProgressBar(fraction: (total - free) / total, tint: heroColor, height: 4.5)
            }
            metricRow("disk.free", label: L("可用空间"), tint: heroColor)
            if let purgeable = snapshot?.values["disk.purgeable"], purgeable >= 1_000_000 {
                detailRow("disk.physicalFree", label: L("直接剩余"))
                detailRow("disk.purgeable", label: L("可释放空间"))
            }
            detailRow("disk.read", label: L("读取速率"))
            detailRow("disk.write", label: L("写入速率"))
        case "battery":
            if let pct = value { MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5) }
            metricRow("battery.pct", label: L("剩余电量"), percent: true, tint: heroColor)
            detailRow("battery.watt", label: L("电池功率"))
        default: EmptyView()
        }
    }

    private func metricRow(_ key: String, label: String, percent: Bool = false, tint: Color) -> some View {
        InteractiveMetricRow(
            metricKey: key,
            label: label,
            value: snapshot?.values[key].map { MetricFormat.display(key, $0) },
            points: snapshot?.recent[key],
            end: snapshot?.timestamp ?? 0,
            percent: percent,
            tint: tint,
            isMatched: matchedMetric == key,
            metricNamespace: metricNamespace,
            onTap: { onInspectMetric(key) }
        )
    }

    @ViewBuilder
    private func detailRow(_ key: String, label: String) -> some View {
        if let value = snapshot?.values[key] {
            InteractiveMetricRow(
                metricKey: key,
                label: label,
                value: MetricFormat.display(key, value),
                points: nil,
                end: 0,
                percent: false,
                tint: TickerMeta.metricColor(for: key),
                isMatched: matchedMetric == key,
                metricNamespace: metricNamespace,
                subtle: true,
                onTap: { onInspectMetric(key) }
            )
        }
    }

    private func coreGrid(_ ids: [Int]) -> some View {
        let rowCount = (ids.count + 3) / 4
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(0..<rowCount, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { col in
                        let idx = row * 4 + col
                        if idx < ids.count {
                            let id = ids[idx]
                            let usage = snapshot?.values["cpu.core." + String(id)] ?? 0
                            let pct = Int(usage.rounded())
                            let barPct = Double((pct / 2) * 2) / 100
                            let tint = TickerMeta.loadColor(percent: usage, base: .blue)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 2) {
                                    Text("C\(id)")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 2)
                                    Text("\(pct)%")
                                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.primary)
                                }
                                MiniProgressBar(fraction: barPct, tint: tint, height: 3.5)
                            }
                            .frame(maxWidth: .infinity)
                        } else {
                            Spacer().frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .padding(7)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ids.compactMap { id in
            snapshot?.values["cpu.core." + String(id)].map { L("核心 %d %d%%", id, Int($0.rounded())) }
        }.joined(separator: ", "))
    }
}

private struct PressureMetricRow: View {
    let label: String
    let color: Color
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(L("内存压力"))
                    .foregroundStyle(.secondary)
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                StatusPill(text: label, color: color)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("点击查看「内存压力」历史曲线"))
    }
}

private struct MetricCardHeader: View {
    let meta: CardMeta
    let hero: String?
    let heroColor: Color
    let collapsed: Bool
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                SectionIconBadge(icon: meta.icon, tint: meta.tint)
                Text(meta.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let hero {
                    Text(hero)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(heroColor)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovered ? .secondary : .tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.04) : Color.clear)
            )
            .padding(.horizontal, -5)
            .padding(.vertical, -2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct InteractiveMetricRow: View {
    let metricKey: String
    let label: String
    let value: String?
    let points: [MetricPoint]?
    let end: Double
    let percent: Bool
    let tint: Color
    let isMatched: Bool
    let metricNamespace: Namespace.ID
    var subtle: Bool = false
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if isMatched && !reduced {
                    Text(label)
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                        .matchedGeometryEffect(id: "metric-label-\(metricKey)", in: metricNamespace)
                } else {
                    Text(label)
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                }
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                if let points, !points.isEmpty {
                    let banded = metricKey.hasPrefix("temp.") || metricKey == "mem.used" || metricKey == "disk.free"
                    if isMatched && !reduced {
                        AreaSparkline(points: points, end: end, percentage: percent, banded: banded, tint: tint)
                            .equatable()
                            .frame(width: 60, height: 17)
                            .matchedGeometryEffect(id: "metric-plot-\(metricKey)", in: metricNamespace)
                            .accessibilityHidden(true)
                    } else {
                        AreaSparkline(points: points, end: end, percentage: percent, banded: banded, tint: tint)
                            .equatable()
                            .frame(width: 60, height: 17)
                            .accessibilityHidden(true)
                    }
                }
                if let value {
                    Text(value)
                        .font(.system(size: subtle ? 11.5 : 12, weight: subtle ? .regular : .medium))
                        .monospacedDigit()
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                        .frame(width: 78, alignment: .trailing)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("点击查看「%@」历史曲线", label))
    }
}

private struct AreaSparkline: View, Equatable {
    let points: [MetricPoint]
    let end: Double
    let percentage: Bool
    let banded: Bool
    let tint: Color

    static func == (lhs: AreaSparkline, rhs: AreaSparkline) -> Bool {
        lhs.end == rhs.end
            && lhs.percentage == rhs.percentage
            && lhs.banded == rhs.banded
            && lhs.tint == rhs.tint
            && lhs.points.count == rhs.points.count
            && lhs.points.last?.timestamp == rhs.points.last?.timestamp
            && lhs.points.last?.value == rhs.points.last?.value
    }

    var body: some View {
        Canvas { context, size in
            let loBound: Double
            let hiBound: Double
            if percentage {
                loBound = 0
                hiBound = 100
            } else if banded, let first = points.first {
                var lo = first.value
                var hi = first.value
                for p in points {
                    if p.value < lo { lo = p.value }
                    if p.value > hi { hi = p.value }
                }
                let ref = max(abs(lo), abs(hi))
                let minSpan = ref >= 1e6 ? max(50e6, ref * 0.015) : 3.0
                let span = hi - lo
                if span < minSpan {
                    let mid = (lo + hi) * 0.5
                    loBound = max(0, mid - minSpan * 0.5)
                    hiBound = loBound + minSpan
                } else {
                    loBound = max(0, lo - span * 0.15)
                    hiBound = hi + span * 0.15
                }
            } else {
                loBound = 0
                hiBound = max(1, points.lazy.map(\.value).max() ?? 0)
            }
            let span = max(1e-9, hiBound - loBound)
            let pad: CGFloat = 1.5
            let usableH = max(1, size.height - pad * 2)
            let usableW = max(1, size.width - pad * 2)

            var strokePath = Path()
            var area = Path()
            var run: [CGPoint] = []
            run.reserveCapacity(points.count)
            var previousSegment: Int?
            var latestPoint: CGPoint?

            func flushRun() {
                ChartCurve.append(run, baseline: size.height, stroke: &strokePath, area: &area)
                run.removeAll(keepingCapacity: true)
            }

            for sample in points {
                let xFrac = min(max(1 - (end - sample.timestamp) / 60, 0), 1)
                let yFrac = min(max((sample.value - loBound) / span, 0), 1)
                let point = CGPoint(x: xFrac * usableW + pad, y: pad + (1 - yFrac) * usableH)
                if previousSegment != nil && previousSegment != sample.segment {
                    flushRun()
                }
                run.append(point)
                previousSegment = sample.segment
                latestPoint = point
            }
            flushRun()

            let gradient = Gradient(colors: [tint.opacity(0.24), tint.opacity(0.01)])
            context.fill(area, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            if let last = latestPoint {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(tint.opacity(0.22)))
                context.fill(Path(ellipseIn: CGRect(x: last.x - 1.75, y: last.y - 1.75, width: 3.5, height: 3.5)), with: .color(tint))
            }
        }
    }
}
