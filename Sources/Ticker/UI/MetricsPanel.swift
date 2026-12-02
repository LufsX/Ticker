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

    private var coreIDs: [Int] {
        guard let snapshot else { return [] }
        return snapshot.values.keys.compactMap { key in
            key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
        }.sorted()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if cards.isEmpty {
                    EmptyStateView(
                        icon: "square.grid.2x2",
                        title: "尚未选择概览卡片",
                        detail: "在设置中勾选想要监控的硬件卡片",
                        actionTitle: "前往设置",
                        action: onOpenSettings
                    )
                } else if snapshot?.values.isEmpty != false {
                    EmptyStateView(
                        icon: "waveform.path.ecg",
                        title: "正在采集硬件数据…",
                        detail: "首次采样通常在 1 秒内完成"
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
        switch card {
        case "cpu":
            let usage = snapshot?.values["cpu.usage"]
            let hero = usage.map { MetricFormat.display("cpu.usage", $0) }
            let heroColor = usage.map { TickerMeta.loadColor(percent: $0, base: .blue) } ?? .secondary
            metricCard("cpu", hero: hero, heroColor: heroColor) {
                if let usage {
                    MiniProgressBar(fraction: usage / 100, tint: heroColor)
                }
                metricRow("cpu.usage", label: "总占用率", percent: true, tint: heroColor)
                detailRow("cpu.freq.p", label: "性能核频率")
                detailRow("cpu.freq.e", label: "能效核频率")
                detailRow("cpu.power", label: "CPU 功耗")
                if !coreIDs.isEmpty {
                    coreGrid
                        .padding(.top, 2)
                }
            }
        case "gpu":
            let usage = snapshot?.values["gpu.usage"]
            let hero = usage.map { MetricFormat.display("gpu.usage", $0) }
            let heroColor = usage.map { TickerMeta.loadColor(percent: $0, base: .purple) } ?? .secondary
            metricCard("gpu", hero: hero, heroColor: heroColor) {
                if let usage {
                    MiniProgressBar(fraction: usage / 100, tint: heroColor)
                }
                metricRow("gpu.usage", label: "图形占用", percent: true, tint: heroColor)
                metricRow("gpu.power", label: "GPU 功耗", tint: .purple)
                detailRow("ane.power", label: "神经引擎功耗")
            }
        case "memory":
            let pct = snapshot?.values["mem.pct"]
            let hero = pct.map { MetricFormat.display("mem.pct", $0) }
            let heroColor = pct.map { TickerMeta.loadColor(percent: $0, base: .teal) } ?? .secondary
            metricCard("memory", hero: hero, heroColor: heroColor) {
                if let pct {
                    MiniProgressBar(fraction: pct / 100, tint: heroColor)
                }
                metricRow("mem.used", label: "已用内存", tint: .teal)
                detailRow("mem.wired", label: "固定内存")
                detailRow("mem.compressed", label: "压缩内存")
                if let pressure = snapshot?.values["mem.pressure"] {
                    let info = TickerMeta.pressureInfo(pressure)
                    HStack {
                        Text("内存压力")
                            .foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(text: info.label, color: info.color)
                    }
                    .padding(.vertical, 1)
                }
                if !cards.contains("swap") {
                    metricRow("swap.used", label: "交换空间", tint: .indigo)
                }
            }
        case "swap":
            let hero = snapshot?.values["swap.used"].map { MetricFormat.display("swap.used", $0) }
            metricCard("swap", hero: hero, heroColor: .indigo) {
                metricRow("swap.used", label: "已用交换", tint: .indigo)
                detailRow("swap.total", label: "交换总量")
            }
        case "network":
            let down = snapshot?.values["net.down"].map { "↓ " + MetricFormat.display("net.down", $0) }
            metricCard("network", hero: down, heroColor: .cyan) {
                metricRow("net.down", label: "下行速率", tint: .cyan)
                metricRow("net.up", label: "上行速率", tint: .blue)
            }
        case "thermal":
            let cpuTemp = snapshot?.values["temp.cpu"]
            let hero = cpuTemp.map { MetricFormat.display("temp.cpu", $0) }
            let heroColor = cpuTemp.map { TickerMeta.temperatureColor($0) } ?? .orange
            metricCard("thermal", hero: hero, heroColor: heroColor) {
                metricRow("temp.cpu", label: "CPU 芯片", tint: heroColor)
                metricRow("temp.gpu", label: "GPU 传感器", tint: .orange)
                detailRow("temp.soc", label: "SoC 封装")
                detailRow("temp.ane", label: "神经引擎")
                detailRow("power.total", label: "总计算功耗")
            }
        case "fan":
            if let rpm = snapshot?.values["fan.rpm"] {
                metricCard("fan", hero: MetricFormat.display("fan.rpm", rpm), heroColor: .mint) {
                    metricRow("fan.rpm", label: "当前转速", tint: .mint)
                    detailRow("fan.target", label: "目标转速")
                    detailRow("fan.min", label: "最低转速")
                    detailRow("fan.max", label: "最高转速")
                }
            }
        case "disk":
            let hero = snapshot?.values["disk.free"].map { MetricFormat.display("disk.free", $0) }
            metricCard("disk", hero: hero, heroColor: .secondary) {
                metricRow("disk.free", label: "可用空间", tint: .secondary)
                detailRow("disk.read", label: "读取速率")
                detailRow("disk.write", label: "写入速率")
            }
        case "battery":
            if let pct = snapshot?.values["battery.pct"] {
                let color: Color = pct <= 20 ? .red : pct <= 40 ? .orange : .green
                metricCard("battery", hero: MetricFormat.display("battery.pct", pct), heroColor: color) {
                    MiniProgressBar(fraction: pct / 100, tint: color)
                    metricRow("battery.pct", label: "剩余电量", percent: true, tint: color)
                    detailRow("battery.watt", label: "电池功率")
                }
            }
        default:
            EmptyView()
        }
    }

    private func metricCard<Rows: View>(
        _ id: String,
        hero: String?,
        heroColor: Color,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        let meta = TickerMeta.card(id)
        let collapsed = model.collapsedCards.contains(id)
        return SurfaceCard(padding: 10, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 7) {
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        model.toggleCollapsed(id)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: meta.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(meta.tint)
                            .frame(width: 20, height: 20)
                            .background(meta.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                        Text(meta.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        if let hero {
                            Text(hero)
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(heroColor)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 5) {
                        rows()
                    }
                }
            }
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

    private var coreGrid: some View {
        let ids = coreIDs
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ids.compactMap { id in
            snapshot?.values["cpu.core." + String(id)].map { "核心 \(id) \(Int($0.rounded()))%" }
        }.joined(separator: "，"))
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
                    if isMatched && !reduced {
                        AreaSparkline(points: points, end: end, percentage: percent, tint: tint)
                            .equatable()
                            .frame(width: 60, height: 17)
                            .matchedGeometryEffect(id: "metric-plot-\(metricKey)", in: metricNamespace)
                            .accessibilityHidden(true)
                    } else {
                        AreaSparkline(points: points, end: end, percentage: percent, tint: tint)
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
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("点击查看「\(label)」历史曲线")
    }
}

private struct AreaSparkline: View, Equatable {
    let points: [MetricPoint]
    let end: Double
    let percentage: Bool
    let tint: Color

    static func == (lhs: AreaSparkline, rhs: AreaSparkline) -> Bool {
        lhs.percentage == rhs.percentage
            && lhs.tint == rhs.tint
            && lhs.points.count == rhs.points.count
            && lhs.points.last?.timestamp == rhs.points.last?.timestamp
            && lhs.points.last?.value == rhs.points.last?.value
    }

    var body: some View {
        Canvas { context, size in
            let peak = percentage ? 100 : max(1, points.lazy.map(\.value).max() ?? 0)
            var strokePath = Path()
            var segmentPoints: [CGPoint] = []
            var previousSegment: Int?

            func flushFill() {
                guard segmentPoints.count >= 2, let first = segmentPoints.first, let last = segmentPoints.last else { return }
                var area = Path()
                area.move(to: CGPoint(x: first.x, y: size.height))
                for pt in segmentPoints { area.addLine(to: pt) }
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(tint.opacity(0.14)))
            }

            var latestPoint: CGPoint?
            for sample in points {
                let x = (1 - (end - sample.timestamp) / 60) * (size.width - 3) + 1.5
                let y = 1.5 + (1 - min(max(sample.value / peak, 0), 1)) * (size.height - 3)
                let point = CGPoint(x: x, y: y)
                if previousSegment == sample.segment {
                    strokePath.addLine(to: point)
                    segmentPoints.append(point)
                } else {
                    flushFill()
                    segmentPoints = [point]
                    strokePath.move(to: point)
                }
                previousSegment = sample.segment
                latestPoint = point
            }
            flushFill()
            context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            if let last = latestPoint {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 1.75, y: last.y - 1.75, width: 3.5, height: 3.5)), with: .color(tint))
            }
        }
    }
}
