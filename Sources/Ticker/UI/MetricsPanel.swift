import AppKit
import SwiftUI

final class PanelModel: ObservableObject {
    private static let collapsedKey = "ticker.panel.collapsedCards"
    @Published var snapshot: PanelSnapshot? {
        didSet {
            if coreKeys.isEmpty, let keys = snapshot?.values.keys {
                let ids = keys.compactMap { key in
                    key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
                }.sorted()
                if !ids.isEmpty { coreKeys = ids.map { "cpu.core.\($0)" } }
            }
        }
    }
    @Published var collapsedCards: Set<String>
    private(set) var coreKeys: [String] = []

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.collapsedKey) ?? []
        self.collapsedCards = Set(saved)
    }

    func toggleCollapsed(_ card: String) {
        if collapsedCards.contains(card) { collapsedCards.remove(card) }
        else { collapsedCards.insert(card) }
        UserDefaults.standard.set(Array(collapsedCards), forKey: Self.collapsedKey)
    }
}

struct MetricsPanel: View {
    @ObservedObject var model: PanelModel
    let cards: [String]
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSort) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    private var snapshot: PanelSnapshot? { model.snapshot }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                contentView
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
    }

    private var contentView: AnyView {
        if cards.isEmpty {
            return AnyView(EmptyStateView(
                icon: "square.grid.2x2",
                title: L("尚未选择概览卡片"),
                detail: L("前往「设置 → 面板」勾选需要监控的卡片"),
                actionTitle: L("前往设置"),
                action: onOpenSettings
            ))
        }
        if snapshot?.values.isEmpty != false {
            return AnyView(EmptyStateView(
                icon: "waveform.path.ecg",
                title: L("正在采集硬件数据…"),
                detail: L("首次数据通常在 1 秒内就绪")
            ))
        }
        return AnyView(ForEach(cards, id: \.self) { card in
            cardSection(card)
        })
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
        let processAction: (() -> Void)? = id == "cpu"
            ? { onInspectProcesses(.cpu) }
            : (id == "memory" ? { onInspectProcesses(.memory) } : nil)
        return SurfaceCard(padding: 8, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
                MetricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed,
                                 quickAction: processAction) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id) }
                }

                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 2) {
                        MetricCardRows(card: id, value: value, heroColor: heroColor, snapshot: snapshot,
                                       coreKeys: model.coreKeys, cards: cards, matchedMetric: matchedMetric,
                                       metricNamespace: metricNamespace, onInspectMetric: onInspectMetric)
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
    let coreKeys: [String]
    let cards: [String]
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void

    var body: AnyView {
        switch card {
        case "cpu":
            return AnyView(Group {
                if let usage = value {
                    MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                metricRow("cpu.usage", label: L("总占用率"), percent: true, tint: heroColor)
                detailRows([
                    ("cpu.freq.p", "性能核频率"),
                    ("cpu.freq.e", "能效核频率"),
                    ("cpu.power", "CPU 功耗")
                ])
                if !coreKeys.isEmpty {
                    let percents = coreKeys.map { Int((snapshot?.values[$0] ?? 0).rounded()) }
                    CoreGridCanvas(percents: percents)
                        .equatable()
                        .padding(.horizontal, 6)
                        .padding(.top, 4)
                }
            })
        case "gpu":
            return AnyView(Group {
                if let usage = value {
                    MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                metricRow("gpu.usage", label: L("图形占用"), percent: true, tint: heroColor)
                metricRow("gpu.power", label: L("GPU 功耗"), tint: .purple)
                detailRow("ane.power", label: L("神经引擎功耗"))
            })
        case "memory":
            return AnyView(Group {
                if let pct = value {
                    MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                metricRow("mem.used", label: L("已用内存"), tint: .teal)
                detailRows([
                    ("mem.wired", "固定内存"),
                    ("mem.compressed", "压缩内存")
                ])
                if let pressure = snapshot?.values["mem.pressure"] {
                    let info = TickerMeta.pressureInfo(pressure)
                    PressureMetricRow(label: info.label, color: info.color) {
                        onInspectMetric("mem.pressure")
                    }
                }
                if !cards.contains("swap") {
                    metricRow("swap.used", label: L("交换空间"), tint: .indigo)
                }
            })
        case "swap":
            return AnyView(Group {
                metricRow("swap.used", label: L("已用交换"), tint: .indigo)
                detailRow("swap.total", label: L("交换总量"))
            })
        case "network":
            return AnyView(Group {
                metricRow("net.down", label: L("下行速率"), tint: .cyan)
                metricRow("net.up", label: L("上行速率"), tint: .blue)
                detailRows([
                    ("net.sessionDown", "本次累计下行"),
                    ("net.sessionUp", "本次累计上行")
                ])
                ActiveNetworkRow(tick: Int((snapshot?.timestamp ?? 0) / 5))
                    .padding(.horizontal, 6)
            })
        case "thermal":
            return AnyView(Group {
                metricRow("temp.cpu", label: L("CPU 芯片"), tint: heroColor)
                metricRow("temp.gpu", label: L("GPU 传感器"), tint: .orange)
                detailRows([
                    ("temp.soc", "SoC 封装"),
                    ("temp.ane", "神经引擎"),
                    ("power.total", "总计算功耗")
                ])
            })
        case "fan":
            return AnyView(Group {
                metricRow("fan.rpm", label: L("当前转速"), tint: .mint)
                detailRows([
                    ("fan.target", "目标转速"),
                    ("fan.min", "最低转速"),
                    ("fan.max", "最高转速")
                ])
            })
        case "disk":
            return AnyView(Group {
                if let total = snapshot?.values["disk.total"], total > 0, let free = value {
                    MiniProgressBar(fraction: (total - free) / total, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                metricRow("disk.free", label: L("可用空间"), tint: heroColor)
                if let purgeable = snapshot?.values["disk.purgeable"], purgeable >= 1_000_000 {
                    detailRows([
                        ("disk.physicalFree", "直接剩余"),
                        ("disk.purgeable", "可释放空间")
                    ])
                }
                detailRows([
                    ("disk.read", "读取速率"),
                    ("disk.write", "写入速率")
                ])
            })
        case "battery":
            return AnyView(Group {
                if let pct = value {
                    MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                if let state = snapshot?.values["battery.state"] {
                    BatteryStatusStrip(state: Int(state.rounded()), minutes: snapshot?.values["battery.time"])
                        .padding(.horizontal, 6)
                }
                metricRow("battery.pct", label: L("剩余电量"), percent: true, tint: heroColor)
                detailRows([
                    ("battery.watt", "电池功率"),
                    ("battery.health", "电池健康度"),
                    ("battery.cycles", "循环次数"),
                    ("battery.temp", "电池温度")
                ])
            })
        default: return AnyView(EmptyView())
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

    private func detailRows(_ metrics: [(key: String, label: String)]) -> some View {
        ForEach(metrics, id: \.key) { metric in
            detailRow(metric.key, label: L(metric.label))
        }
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

}

private struct CoreGridCanvas: View, Equatable {
    let percents: [Int]

    private var rowCount: Int { (percents.count + 3) / 4 }
    private var canvasHeight: CGFloat { CGFloat(rowCount) * 20 + CGFloat(max(0, rowCount - 1)) * 6 }

    var body: some View {
        Canvas { context, size in
            let cols = 4
            let colGap: CGFloat = 8
            let rowGap: CGFloat = 6
            let cellW = (size.width - colGap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH: CGFloat = 20
            let barH: CGFloat = 3.5

            for (idx, pct) in percents.enumerated() {
                let row = idx / cols
                let col = idx % cols
                let x = CGFloat(col) * (cellW + colGap)
                let y = CGFloat(row) * (cellH + rowGap)
                let clamped = min(max(pct, 0), 100)
                let tint = TickerMeta.loadColor(percent: Double(clamped), base: .blue)

                let labelText = Text("C\(idx)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                context.draw(labelText, at: CGPoint(x: x, y: y + 6), anchor: .leading)

                let valText = Text("\(clamped)%")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                context.draw(valText, at: CGPoint(x: x + cellW, y: y + 6), anchor: .trailing)

                let barY = y + cellH - barH
                let track = Path(roundedRect: CGRect(x: x, y: barY, width: cellW, height: barH), cornerRadius: barH / 2)
                context.fill(track, with: .color(Color.primary.opacity(0.08)))
                let fillW = max(clamped > 0 ? 2 : 0, cellW * CGFloat(clamped) / 100)
                if fillW > 0 {
                    let fill = Path(roundedRect: CGRect(x: x, y: barY, width: fillW, height: barH), cornerRadius: barH / 2)
                    context.fill(fill, with: .color(tint))
                }
            }
        }
        .frame(height: canvasHeight)
        .padding(7)
        .cardSurface(radius: 7, fill: Color.primary.opacity(0.03), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percents.enumerated().map { L("核心 %d %d%%", $0.offset, $0.element) }.joined(separator: ", "))
    }
}

private struct BatteryStatusStrip: View {
    let state: Int
    let minutes: Double?

    var body: some View {
        let info: (text: String, color: Color) = {
            switch state {
            case 1: return (L("充电中"), .green)
            case 2: return (L("电源供电"), .blue)
            default: return (L("使用电池"), .orange)
            }
        }()
        HStack(spacing: 6) {
            StatusPill(text: info.text, color: info.color)
            if let minutes, minutes > 0 {
                let dur = L10n.duration(Int(minutes.rounded()) * 60)
                Text(state == 1 ? L("预计 %@ 后充满", dur) : L("预计可用 %@", dur))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
    }
}

private struct ActiveNetworkRow: View {
    let tick: Int
    @State private var info: ActiveNetworkInfo?
    @State private var copied = false

    var body: some View {
        Group {
            if let info {
                HStack(spacing: 6) {
                    Text(info.interface)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    if info.vpnActive {
                        StatusPill(text: "VPN", color: .indigo)
                    }
                    Spacer(minLength: 4)
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(info.ip, forType: .string)
                        copied = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(info.ip)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9.5))
                                .foregroundStyle(copied ? Color.green : Color.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(copied ? L("已复制") : L("复制本机 IP"))
                }
                .padding(.top, 1)
            }
        }
        .onAppear { info = NetworkProvider.activeInterfaceInfo() }
        .onChange(of: tick) { _, _ in
            copied = false
            info = NetworkProvider.activeInterfaceInfo()
        }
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
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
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
    var quickAction: (() -> Void)? = nil
    let toggle: () -> Void
    @State private var hovered = false
    @State private var quickHovered = false

    var body: some View {
        HStack(spacing: 6) {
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
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }

            if let quickAction {
                Button(action: quickAction) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(quickHovered ? Color.accentColor : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(quickHovered ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(quickHovered ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.07), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .onHover { quickHovered = $0 }
                .help(L("查看占用最高的进程"))
            }
        }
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
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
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
