import AppKit
import SwiftUI

struct PanelCardParam: Identifiable, Hashable {
    let id: String
    let title: String
}

enum PanelCardCatalog {
    static func parameters(for card: String) -> [PanelCardParam] {
        switch card {
        case "cpu":
            return [
                PanelCardParam(id: "cpu.summary", title: L("系统/用户占比与运行时间")),
                PanelCardParam(id: "cpu.usage", title: L("总占用率")),
                PanelCardParam(id: "cpu.load", title: L("平均负载")),
                PanelCardParam(id: "cpu.freq.p", title: L("性能核频率")),
                PanelCardParam(id: "cpu.freq.e", title: L("能效核频率")),
                PanelCardParam(id: "cpu.power", title: L("CPU 功耗")),
                PanelCardParam(id: "cpu.cores", title: L("单核负载网格")),
                PanelCardParam(id: "cpu.processes", title: L("CPU 占用排行入口")),
            ]
        case "gpu":
            return [
                PanelCardParam(id: "gpu.bar", title: L("占用进度条")),
                PanelCardParam(id: "gpu.usage", title: L("图形占用")),
                PanelCardParam(id: "gpu.freq", title: L("GPU 频率")),
                PanelCardParam(id: "gpu.power", title: L("GPU 功耗")),
                PanelCardParam(id: "ane.power", title: L("神经引擎功耗")),
            ]
        case "memory":
            return [
                PanelCardParam(id: "mem.bar", title: L("内存分布条")),
                PanelCardParam(id: "mem.used", title: L("已用内存")),
                PanelCardParam(id: "mem.app", title: L("应用内存")),
                PanelCardParam(id: "mem.wired", title: L("固定内存")),
                PanelCardParam(id: "mem.compressed", title: L("压缩内存")),
                PanelCardParam(id: "mem.pressure", title: L("内存压力")),
                PanelCardParam(id: "swap.used", title: L("交换空间")),
                PanelCardParam(id: "mem.processes", title: L("内存占用排行入口")),
            ]
        case "swap":
            return [
                PanelCardParam(id: "swap.used", title: L("已用交换")),
                PanelCardParam(id: "swap.total", title: L("交换总量")),
            ]
        case "network":
            return [
                PanelCardParam(id: "net.down", title: L("下行速率")),
                PanelCardParam(id: "net.up", title: L("上行速率")),
                PanelCardParam(id: "net.sessionDown", title: L("本次累计下行")),
                PanelCardParam(id: "net.sessionUp", title: L("本次累计上行")),
                PanelCardParam(id: "net.interface", title: L("网卡与本机 IP")),
            ]
        case "thermal":
            return [
                PanelCardParam(id: "temp.cpu", title: L("CPU 芯片")),
                PanelCardParam(id: "temp.gpu", title: L("GPU 传感器")),
                PanelCardParam(id: "temp.soc", title: L("SoC 封装")),
                PanelCardParam(id: "temp.ane", title: L("神经引擎")),
                PanelCardParam(id: "power.total", title: L("总计算功耗")),
                PanelCardParam(id: "thermal.sensors", title: L("全部传感器列表")),
            ]
        case "fan":
            return [
                PanelCardParam(id: "fan.rpm", title: L("当前转速")),
                PanelCardParam(id: "fan.target", title: L("目标转速")),
                PanelCardParam(id: "fan.min", title: L("最低转速")),
                PanelCardParam(id: "fan.max", title: L("最高转速")),
            ]
        case "disk":
            return [
                PanelCardParam(id: "disk.bar", title: L("容量进度条")),
                PanelCardParam(id: "disk.free", title: L("可用空间")),
                PanelCardParam(id: "disk.physicalFree", title: L("直接剩余")),
                PanelCardParam(id: "disk.purgeable", title: L("可释放空间")),
                PanelCardParam(id: "disk.read", title: L("读取速率")),
                PanelCardParam(id: "disk.write", title: L("写入速率")),
                PanelCardParam(id: "disk.volumes", title: L("外接卷列表")),
            ]
        case "battery":
            return [
                PanelCardParam(id: "battery.bar", title: L("电量进度条")),
                PanelCardParam(id: "battery.status", title: L("供电状态与充电器")),
                PanelCardParam(id: "battery.pct", title: L("剩余电量")),
                PanelCardParam(id: "battery.inputPower", title: L("输入功率")),
                PanelCardParam(id: "battery.inputVoltage", title: L("输入电压")),
                PanelCardParam(id: "battery.inputCurrent", title: L("输入电流")),
                PanelCardParam(id: "battery.systemLoad", title: L("整机功耗")),
                PanelCardParam(id: "battery.watt", title: L("电池功率")),
                PanelCardParam(id: "battery.health", title: L("电池健康度")),
                PanelCardParam(id: "battery.cycles", title: L("循环次数")),
                PanelCardParam(id: "battery.temp", title: L("电池温度")),
                PanelCardParam(id: "battery.capacity", title: L("最大容量")),
            ]
        default:
            return []
        }
    }
}

final class PanelModel: ObservableObject {
    private static let collapsedKey = "ticker.panel.collapsedCards"
    var onCollapsedChange: (() -> Void)?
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
        onCollapsedChange?()
    }

    func activeTrendKeys(for cards: [String], hiddenMetrics: Set<String> = []) -> [String] {
        let hasDedicatedSwap = cards.contains("swap")
        var keys: [String] = []
        keys.reserveCapacity(13)
        for card in cards where !collapsedCards.contains(card) {
            guard let cardTrends = MetricsStore.overviewTrendsByCard[card] else { continue }
            for k in cardTrends {
                if card == "memory" && k == "swap.used" && hasDedicatedSwap { continue }
                if k == "cpu.system" && hiddenMetrics.contains("cpu.usage") { continue }
                if hiddenMetrics.contains(k) { continue }
                keys.append(k)
            }
        }
        return keys
    }
}

struct MetricsPanel: View {
    @ObservedObject var model: PanelModel
    let cards: [String]
    let hiddenMetrics: Set<String>
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSort) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var bluetoothDevices: [BluetoothDeviceBattery] = []
    private var snapshot: PanelSnapshot? { model.snapshot }
    private var extrasTick: Int { Int((snapshot?.timestamp ?? 0) / 5) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                contentView
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
        .onAppear { refreshBluetoothIfNeeded() }
        .onChange(of: extrasTick) { _, _ in refreshBluetoothIfNeeded() }
        .onChange(of: cards) { _, _ in refreshBluetoothIfNeeded() }
    }

    private func refreshBluetoothIfNeeded() {
        guard cards.contains("bluetooth") else {
            if !bluetoothDevices.isEmpty {
                withAnimation(PanelMotion.snappy(reduced: reduced)) { bluetoothDevices = [] }
            }
            return
        }
        overviewExtrasQueue.async {
            let list = OverviewExtras.scanBluetoothBatteries()
            DispatchQueue.main.async {
                guard bluetoothDevices != list else { return }
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    bluetoothDevices = list
                }
            }
        }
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
            if let view = cardView(card) { view }
        })
    }

    @inline(never)
    private func cardView(_ card: String) -> SurfaceCard? {
        if card == "bluetooth" {
            return bluetoothDevices.isEmpty ? nil : bluetoothCard(devices: bluetoothDevices)
        }
        guard let reading = headline(for: card) else { return nil }
        return metricCard(card, value: reading.value, hero: reading.text, heroColor: reading.tint)
    }

    private func bluetoothCard(devices: [BluetoothDeviceBattery]) -> SurfaceCard {
        let meta = TickerMeta.card("bluetooth")
        let collapsed = model.collapsedCards.contains("bluetooth")
        let minPct = devices.map(\.minPercent).min() ?? 100
        let heroColor: Color = minPct <= 20 ? .red : (minPct <= 40 ? .orange : .green)
        return SurfaceCard(padding: 8, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
                MetricCardHeader(meta: meta, hero: "\(minPct)%", heroColor: heroColor, collapsed: collapsed) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed("bluetooth") }
                }
                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(devices) { device in
                            BluetoothDeviceRow(device: device)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: collapsed)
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

    private func metricCard(_ id: String, value: Double?, hero: String?, heroColor: Color) -> SurfaceCard {
        let meta = TickerMeta.card(id)
        let collapsed = model.collapsedCards.contains(id)
        return SurfaceCard(padding: 8, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
                MetricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id) }
                }

                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 2) {
                        MetricCardRows(
                            card: id, value: value, heroColor: heroColor, snapshot: snapshot,
                            coreKeys: model.coreKeys, cards: cards, hiddenMetrics: hiddenMetrics,
                            matchedMetric: matchedMetric, metricNamespace: metricNamespace,
                            onInspectMetric: onInspectMetric, onInspectProcesses: onInspectProcesses
                        )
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
    let hiddenMetrics: Set<String>
    let matchedMetric: String?
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSort) -> Void

    private func show(_ key: String) -> Bool { !hiddenMetrics.contains(key) }

    var body: AnyView {
        switch card {
        case "cpu":
            return AnyView(Group {
                if show("cpu.summary") {
                    if let user = snapshot?.values["cpu.user"], let sys = snapshot?.values["cpu.system"] {
                        SegmentedProgressBar(
                            segments: [
                                ProgressBarSegment(fraction: sys / 100, color: .red),
                                ProgressBarSegment(fraction: user / 100, color: .blue)
                            ],
                            height: 4.5
                        )
                        .padding(.horizontal, 6)
                        CPUSummaryStrip(system: sys, user: user, uptimeSeconds: OverviewExtras.systemUptimeSeconds())
                            .padding(.horizontal, 6)
                            .padding(.bottom, 2)
                    } else if let usage = value {
                        MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 3)
                    }
                }
                if show("cpu.usage") {
                    metricRow("cpu.usage", label: L("总占用率"), percent: true,
                              tint: snapshot?.recent["cpu.system"]?.isEmpty == false ? .blue : heroColor,
                              overlayKey: "cpu.system", overlayTint: .red)
                }
                if show("cpu.load"),
                   let l1 = snapshot?.values["cpu.load1"],
                   let l5 = snapshot?.values["cpu.load5"],
                   let l15 = snapshot?.values["cpu.load15"] {
                    LoadAverageRow(l1: l1, l5: l5, l15: l15) {
                        onInspectMetric("cpu.load1")
                    }
                }
                detailRows([
                    ("cpu.freq.p", "性能核频率"),
                    ("cpu.freq.e", "能效核频率"),
                    ("cpu.power", "CPU 功耗")
                ])
                if show("cpu.cores"), !coreKeys.isEmpty {
                    let percents = coreKeys.map { Int((snapshot?.values[$0] ?? 0).rounded()) }
                    CoreGridCanvas(percents: percents)
                        .equatable()
                        .padding(.horizontal, 6)
                        .padding(.top, 4)
                }
                if show("cpu.processes") {
                    OverviewDivider()
                        .padding(.top, 4)
                    CardFooterActionRow(title: L("查看 CPU 占用排行"), icon: "list.bullet.indent") {
                        onInspectProcesses(.cpu)
                    }
                }
            })
        case "gpu":
            return AnyView(Group {
                if show("gpu.bar"), let usage = value {
                    MiniProgressBar(fraction: usage / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                if show("gpu.usage") {
                    metricRow("gpu.usage", label: L("图形占用"), percent: true, tint: heroColor)
                }
                if show("gpu.freq") {
                    detailRow("gpu.freq", label: L("GPU 频率"))
                }
                if show("gpu.power") {
                    metricRow("gpu.power", label: L("GPU 功耗"), tint: .purple, subtle: true)
                }
                if show("ane.power") {
                    detailRow("ane.power", label: L("神经引擎功耗"))
                }
            })
        case "memory":
            return AnyView(Group {
                if show("mem.bar") {
                    if let total = snapshot?.values["mem.total"], total > 0,
                       snapshot?.values["mem.app"] != nil || snapshot?.values["mem.wired"] != nil || snapshot?.values["mem.compressed"] != nil {
                        let app = snapshot?.values["mem.app"] ?? 0
                        let wired = snapshot?.values["mem.wired"] ?? 0
                        let comp = snapshot?.values["mem.compressed"] ?? 0
                        SegmentedProgressBar(
                            segments: [
                                ProgressBarSegment(fraction: app / total, color: .teal),
                                ProgressBarSegment(fraction: wired / total, color: .orange),
                                ProgressBarSegment(fraction: comp / total, color: .purple)
                            ],
                            height: 4.5
                        )
                        .padding(.horizontal, 6)
                        MemoryLegendStrip()
                            .padding(.horizontal, 6)
                            .padding(.bottom, 2)
                    } else if let pct = value {
                        MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 3)
                    }
                }
                if show("mem.used") {
                    metricRow("mem.used", label: L("已用内存"), tint: .teal)
                }
                detailRows([
                    ("mem.app", "应用内存"),
                    ("mem.wired", "固定内存"),
                    ("mem.compressed", "压缩内存")
                ])
                if show("mem.pressure"), let pressure = snapshot?.values["mem.pressure"] {
                    let info = TickerMeta.pressureInfo(pressure)
                    PressureMetricRow(label: info.label, color: info.color) {
                        onInspectMetric("mem.pressure")
                    }
                }
                if !cards.contains("swap"), show("swap.used") {
                    metricRow("swap.used", label: L("交换空间"), tint: .indigo)
                }
                if show("mem.processes") {
                    OverviewDivider()
                        .padding(.top, 2)
                    CardFooterActionRow(title: L("查看内存占用排行"), icon: "list.bullet.indent") {
                        onInspectProcesses(.memory)
                    }
                }
            })
        case "swap":
            return AnyView(Group {
                if show("swap.used") {
                    metricRow("swap.used", label: L("已用交换"), tint: .indigo)
                }
                if show("swap.total") {
                    detailRow("swap.total", label: L("交换总量"))
                }
            })
        case "network":
            return AnyView(Group {
                if show("net.down") {
                    metricRow("net.down", label: L("下行速率"), tint: .cyan)
                }
                if show("net.up") {
                    metricRow("net.up", label: L("上行速率"), tint: .blue)
                }
                detailRows([
                    ("net.sessionDown", "本次累计下行"),
                    ("net.sessionUp", "本次累计上行")
                ])
                if show("net.interface") {
                    ActiveNetworkRow(tick: Int((snapshot?.timestamp ?? 0) / 5))
                }
            })
        case "thermal":
            return AnyView(Group {
                if show("temp.cpu") {
                    metricRow("temp.cpu", label: L("CPU 芯片"), tint: heroColor)
                }
                if show("temp.gpu") {
                    metricRow("temp.gpu", label: L("GPU 传感器"), tint: .orange)
                }
                detailRows([
                    ("temp.soc", "SoC 封装"),
                    ("temp.ane", "神经引擎"),
                    ("power.total", "总计算功耗")
                ])
                if show("thermal.sensors") {
                    OverviewDivider()
                        .padding(.top, 2)
                    AllSensorsDisclosure(tick: Int((snapshot?.timestamp ?? 0) / 5))
                }
            })
        case "fan":
            return AnyView(Group {
                if show("fan.rpm") {
                    metricRow("fan.rpm", label: L("当前转速"), tint: .mint)
                }
                detailRows([
                    ("fan.target", "目标转速"),
                    ("fan.min", "最低转速"),
                    ("fan.max", "最高转速")
                ])
            })
        case "disk":
            return AnyView(Group {
                if show("disk.bar"), let total = snapshot?.values["disk.total"], total > 0, let free = value {
                    MiniProgressBar(fraction: (total - free) / total, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                if show("disk.free") {
                    metricRow("disk.free", label: L("可用空间"), tint: heroColor)
                }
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
                if show("disk.volumes") {
                    MountedVolumesStrip(tick: Int((snapshot?.timestamp ?? 0) / 15))
                }
            })
        case "battery":
            return AnyView(Group {
                if show("battery.bar"), let pct = value {
                    MiniProgressBar(fraction: pct / 100, tint: heroColor, height: 4.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 3)
                }
                if show("battery.status"), let state = snapshot?.values["battery.state"] {
                    BatteryStatusStrip(
                        state: Int(state.rounded()),
                        minutes: snapshot?.values["battery.time"],
                        adapterWatts: snapshot?.values["battery.adapter"]
                    )
                    .padding(.horizontal, 6)
                }
                if show("battery.pct") {
                    metricRow("battery.pct", label: L("剩余电量"), percent: true, tint: heroColor)
                }
                detailRows([
                    ("battery.inputPower", "输入功率"),
                    ("battery.inputVoltage", "输入电压"),
                    ("battery.inputCurrent", "输入电流"),
                    ("battery.systemLoad", "整机功耗"),
                    ("battery.watt", "电池功率"),
                    ("battery.health", "电池健康度"),
                    ("battery.cycles", "循环次数"),
                    ("battery.temp", "电池温度")
                ])
                if show("battery.capacity"),
                   let maxCap = snapshot?.values["battery.maxCap"],
                   let designCap = snapshot?.values["battery.designCap"],
                   maxCap > 0, designCap > 0 {
                    HStack(spacing: 6) {
                        Text(L("最大容量"))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text("\(Int(maxCap.rounded())) / \(Int(designCap.rounded())) mAh")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                }
            })
        default: return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func metricRow(_ key: String, label: String, percent: Bool = false, tint: Color,
                           subtle: Bool = false, overlayKey: String? = nil, overlayTint: Color = .red) -> some View {
        InteractiveMetricRow(
            metricKey: key,
            label: label,
            value: snapshot?.values[key].map { MetricFormat.display(key, $0) },
            points: snapshot?.recent[key],
            overlayPoints: overlayKey.flatMap { snapshot?.recent[$0] },
            overlayTint: overlayTint,
            end: snapshot?.timestamp ?? 0,
            percent: percent,
            tint: tint,
            isMatched: matchedMetric == key,
            metricNamespace: metricNamespace,
            subtle: subtle,
            onTap: { onInspectMetric(key) }
        )
        .equatable()
    }

    @inline(never)
    private func detailRows(_ metrics: [(key: String, label: String)]) -> some View {
        ForEach(metrics, id: \.key) { metric in
            if show(metric.key) {
                detailRow(metric.key, label: L(metric.label))
            }
        }
    }

    @inline(never)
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
            .equatable()
        }
    }
}
