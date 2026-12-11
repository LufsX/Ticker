import AppKit
import os
import SwiftUI

struct PanelCardParam: Identifiable {
    let id: String
    let title: String
}

enum PanelCardCatalog {
    private static let spec = """
    cpu:cpu.summary=系统/用户占比与运行时间|cpu.usage=总占用率|cpu.load=平均负载|cpu.freq.s=超级核频率|cpu.freq.p=性能核频率|cpu.freq.e=能效核频率|cpu.power=CPU 功耗|cpu.cores=单核负载网格|cpu.processes=CPU 占用排行入口
    gpu:gpu.bar=占用进度条|gpu.usage=图形占用|gpu.renderer=GPU 渲染占用|gpu.tiler=GPU 分块占用|gpu.mem.inUse=GPU 显存|gpu.mem.alloc=GPU 分配显存|gpu.freq=GPU 频率|gpu.power=GPU 功耗|ane.power=神经引擎功耗
    memory:mem.bar=内存分布条|mem.used=已用内存|mem.app=应用内存|mem.wired=固定内存|mem.compressed=压缩内存|mem.pressure=内存压力|swap.used=交换空间|mem.processes=内存占用排行入口
    swap:swap.used=已用交换|swap.total=交换总量
    network:net.down=下行速率|net.up=上行速率|net.sessionDown=本次累计下行|net.sessionUp=本次累计上行|net.interface=网卡与本机 IP
    thermal:temp.cpu=CPU 芯片|temp.gpu=GPU 传感器|temp.soc=SoC 封装|temp.ane=神经引擎|power.total=总计算功耗|dram.power=DRAM 功耗|thermal.sensors=全部传感器列表
    fan:fan.rpm=当前转速|fan.target=目标转速|fan.min=最低转速|fan.max=最高转速
    disk:disk.bar=容量进度条|disk.free=可用空间|disk.physicalFree=直接剩余|disk.purgeable=可释放空间|disk.read=读取速率|disk.write=写入速率|disk.volumes=外接卷列表
    battery:battery.bar=电量进度条|battery.status=供电状态与充电器|battery.pct=剩余电量|battery.inputPower=输入功率|battery.inputVoltage=输入电压|battery.inputCurrent=输入电流|battery.systemLoad=整机功耗|battery.watt=电池功率|battery.health=电池健康度|battery.cycles=循环次数|battery.temp=电池温度|battery.capacity=最大容量
    """

    static func parameters(for card: String) -> [PanelCardParam] {
        let prefix = card + ":"
        for line in spec.split(separator: "\n") where line.hasPrefix(prefix) {
            return line.dropFirst(prefix.count).split(separator: "|").compactMap { entry in
                let kv = entry.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { return nil }
                return PanelCardParam(id: String(kv[0]), title: L10n.string(String(kv[1])))
            }
        }
        return []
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
    @Published var activeNetwork: ActiveNetworkInfo?
    @Published var mountedVolumes: [MountedVolumeInfo] = []
    private(set) var coreKeys: [String] = []
    var scrollOffset: CGFloat = 0
    private var isScrolling = false
    private var deferredSnapshot: PanelSnapshot?
    private var requiredTrendKeys: [String] = []

    func setRequiredTrendKeys(_ keys: [String]) {
        requiredTrendKeys = keys
    }

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        if !scrolling, let pending = deferredSnapshot {
            deferredSnapshot = nil
            snapshot = mergeMissingTrends(into: pending, from: snapshot)
        }
    }

    func deliver(_ next: PanelSnapshot) {
        let merged = mergeMissingTrends(into: next, from: deferredSnapshot ?? snapshot)
        if isScrolling {
            deferredSnapshot = merged
        } else {
            snapshot = merged
        }
    }

    private func mergeMissingTrends(into next: PanelSnapshot, from previous: PanelSnapshot?) -> PanelSnapshot {
        guard let previous, !requiredTrendKeys.isEmpty else { return next }
        var recent = next.recent
        var patched = false
        for key in requiredTrendKeys where recent[key] == nil && next.values[key] != nil {
            if let existing = previous.recent[key], !existing.isEmpty {
                recent[key] = existing
                patched = true
            }
        }
        return patched ? PanelSnapshot(timestamp: next.timestamp, values: next.values, recent: recent) : next
    }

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
    @State private var extrasGeneration: OSAllocatedUnfairLock<Bool>?
    private struct ExtrasDemand: Equatable {
        let network: Bool, volumes: Bool, bluetooth: Bool
    }
    private var extrasDemand: ExtrasDemand {
        let visible = snapshot?.values.isEmpty == false
        return ExtrasDemand(network: visible && cards.contains("network") && !model.collapsedCards.contains("network") && show("net.interface"),
                           volumes: visible && cards.contains("disk") && !model.collapsedCards.contains("disk") && show("disk.volumes"),
                           bluetooth: cards.contains("bluetooth"))
    }
    @State private var bluetoothDevices: [BluetoothDeviceBattery] = []
    @State private var scrollTracker = ScrollRowHoverTracker()
    private var snapshot: PanelSnapshot? { model.snapshot }
    private var extrasTick: Int { Int((snapshot?.timestamp ?? 0) / 20) }
    private var networkTick: Int { Int((snapshot?.timestamp ?? 0) / 5) }
    private var volumesTick: Int { Int((snapshot?.timestamp ?? 0) / 15) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                contentView
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OverviewScrollKeeper(model: model))
            .trackScrollActivity(scrollTracker)
        }
        .font(.system(size: 12))
        .onAppear {
            scrollTracker.onScrollingChanged = { [weak model] scrolling in
                model?.setScrolling(scrolling)
            }
            restartExtras()
        }
        .onDisappear {
            extrasGeneration?.withLock { $0 = false }
            extrasGeneration = nil
        }
        .onChange(of: extrasTick) { _, _ in refreshBluetoothIfNeeded() }
        .onChange(of: networkTick) { _, _ in refreshActiveNetworkIfNeeded() }
        .onChange(of: volumesTick) { _, _ in refreshVolumesIfNeeded() }
        .onChange(of: extrasDemand) { _, _ in
            if extrasGeneration != nil { restartExtras() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            refreshVolumesIfNeeded()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            refreshVolumesIfNeeded()
        }
    }

    private func restartExtras() {
        extrasGeneration?.withLock { $0 = false }
        extrasGeneration = OSAllocatedUnfairLock(initialState: true)
        refreshBluetoothIfNeeded()
        refreshActiveNetworkIfNeeded()
        refreshVolumesIfNeeded()
    }

    private func refreshActiveNetworkIfNeeded() {
        guard let generation = extrasGeneration, extrasDemand.network else { return }
        let animate = !reduced
        overviewExtrasQueue.async {
            guard generation.withLock({ $0 }) else { return }
            let next = NetworkProvider.activeInterfaceInfo()
            DispatchQueue.main.async { [weak model] in
                guard generation.withLock({ $0 }), let model, model.activeNetwork != next else { return }
                withAnimation(PanelMotion.snappy(reduced: !animate)) {
                    model.activeNetwork = next
                }
            }
        }
    }

    private func refreshVolumesIfNeeded() {
        guard let generation = extrasGeneration, extrasDemand.volumes else { return }
        let animate = !reduced
        overviewExtrasQueue.async {
            guard generation.withLock({ $0 }) else { return }
            let list = OverviewExtras.mountedSecondaryVolumes()
            DispatchQueue.main.async { [weak model] in
                guard generation.withLock({ $0 }), let model, model.mountedVolumes != list else { return }
                withAnimation(PanelMotion.snappy(reduced: !animate)) {
                    model.mountedVolumes = list
                }
            }
        }
    }

    private func refreshBluetoothIfNeeded() {
        guard let generation = extrasGeneration else { return }
        guard extrasDemand.bluetooth else {
            if !bluetoothDevices.isEmpty {
                withAnimation(PanelMotion.snappy(reduced: reduced)) { bluetoothDevices = [] }
            }
            return
        }
        overviewExtrasQueue.async {
            guard generation.withLock({ $0 }) else { return }
            let list = OverviewExtras.scanBluetoothBatteries()
            DispatchQueue.main.async {
                guard generation.withLock({ $0 }), bluetoothDevices != list else { return }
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
                            bluetoothDeviceRow(device)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
            }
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
        let badge = (id == "thermal" || id == "cpu") ? thermalThrottleBadgeInfo(snapshot?.values["thermal.state"]) : nil
        return SurfaceCard(padding: 8, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
                MetricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed, badge: badge) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id) }
                }

                StagedDisclosure(isExpanded: !collapsed) {
                    VStack(alignment: .leading, spacing: 2) {
                        metricCardRows(id, value: value, heroColor: heroColor)
                    }
                }
            }
        }
    }

    private func show(_ key: String) -> Bool { !hiddenMetrics.contains(key) }

    @inline(never)
    private func miniCardBar(fraction: Double, tint: Color) -> AnyView {
        AnyView(MiniProgressBar(fraction: fraction, tint: tint, height: 4.5)
            .padding(.horizontal, 6)
            .padding(.bottom, 3))
    }

    @inline(never)
    private func metricCardRows(_ card: String, value: Double?, heroColor: Color) -> AnyView {
        switch card {
        case "cpu": return cpuCardRows(value: value, heroColor: heroColor)
        case "gpu":
            return AnyView(Group {
                if show("gpu.bar"), let usage = value { miniCardBar(fraction: usage / 100, tint: heroColor) }
                if show("gpu.usage") { metricRow("gpu.usage", label: L("图形占用"), percent: true, tint: heroColor) }
                if show("gpu.renderer") { detailRow("gpu.renderer", label: L("GPU 渲染占用")) }
                if show("gpu.tiler") { detailRow("gpu.tiler", label: L("GPU 分块占用")) }
                if show("gpu.mem.inUse"), let inUse = snapshot?.values["gpu.mem.inUse"] {
                    if show("gpu.mem.alloc"), let alloc = snapshot?.values["gpu.mem.alloc"], alloc > 0 {
                        SummaryMetricRow(
                            title: L("GPU 显存"),
                            trailingText: "\(MetricFormat.display("gpu.mem.inUse", inUse)) / \(MetricFormat.display("gpu.mem.alloc", alloc))",
                            helpText: L("点击查看「%@」历史曲线", L("GPU 显存"))
                        ) {
                            onInspectMetric("gpu.mem.inUse")
                        }
                    } else {
                        detailRow("gpu.mem.inUse", label: L("GPU 显存"))
                    }
                } else if show("gpu.mem.alloc") {
                    detailRow("gpu.mem.alloc", label: L("GPU 分配显存"))
                }
                if show("gpu.freq") { detailRow("gpu.freq", label: L("GPU 频率")) }
                if show("gpu.power") { metricRow("gpu.power", label: L("GPU 功耗"), tint: .purple, subtle: true) }
                if show("ane.power") { detailRow("ane.power", label: L("神经引擎功耗")) }
            })
        case "memory": return memoryCardRows(value: value, heroColor: heroColor)
        case "swap":
            return AnyView(Group {
                if show("swap.used") { metricRow("swap.used", label: L("已用交换"), tint: .indigo) }
                if show("swap.total") { detailRow("swap.total", label: L("交换总量")) }
            })
        case "network":
            return AnyView(Group {
                if show("net.down") { metricRow("net.down", label: L("下行速率"), tint: .cyan) }
                if show("net.up") { metricRow("net.up", label: L("上行速率"), tint: .blue) }
                detailRows("net.sessionDown=本次累计下行|net.sessionUp=本次累计上行")
                if show("net.interface") { ActiveNetworkRow(info: model.activeNetwork, tick: networkTick) }
            })
        case "thermal":
            return AnyView(Group {
                if show("temp.cpu") { metricRow("temp.cpu", label: L("CPU 芯片"), tint: heroColor) }
                if show("temp.gpu") { metricRow("temp.gpu", label: L("GPU 传感器"), tint: .orange) }
                detailRows("temp.soc=SoC 封装|temp.ane=神经引擎|power.total=总计算功耗|dram.power=DRAM 功耗")
                if show("thermal.sensors") {
                    overviewDivider().padding(.top, 2)
                    AllSensorsDisclosure(tick: Int((snapshot?.timestamp ?? 0) / 5))
                }
            })
        case "fan":
            return AnyView(Group {
                if show("fan.rpm") { metricRow("fan.rpm", label: L("当前转速"), tint: .mint) }
                detailRows("fan.target=目标转速|fan.min=最低转速|fan.max=最高转速")
            })
        case "disk":
            return AnyView(Group {
                if show("disk.bar"), let total = snapshot?.values["disk.total"], total > 0, let free = value {
                    miniCardBar(fraction: (total - free) / total, tint: heroColor)
                }
                if show("disk.free") { metricRow("disk.free", label: L("可用空间"), tint: heroColor) }
                if let purgeable = snapshot?.values["disk.purgeable"], purgeable >= 1_000_000 {
                    detailRows("disk.physicalFree=直接剩余|disk.purgeable=可释放空间")
                }
                detailRows("disk.read=读取速率|disk.write=写入速率")
                if show("disk.volumes") { MountedVolumesStrip(volumes: model.mountedVolumes) }
            })
        case "battery": return batteryCardRows(value: value, heroColor: heroColor)
        default: return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func cpuCardRows(value: Double?, heroColor: Color) -> AnyView {
        let coreKeys = model.coreKeys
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
                    cpuSummaryStrip(system: sys, user: user, uptimeSeconds: OverviewExtras.systemUptimeSeconds())
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)
                } else if let usage = value {
                    miniCardBar(fraction: usage / 100, tint: heroColor)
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
                SummaryMetricRow(
                    title: L("平均负载"),
                    trailingText: String(format: "%.2f · %.2f · %.2f", l1, l5, l15),
                    helpText: L("点击查看「%@」历史曲线", L("1 分钟负载"))
                ) {
                    onInspectMetric("cpu.load1")
                }
            }
            detailRows("cpu.freq.s=超级核频率|cpu.freq.p=性能核频率|cpu.freq.e=能效核频率|cpu.power=CPU 功耗")
            if show("cpu.cores"), !coreKeys.isEmpty {
                let percents = coreKeys.map { Int((snapshot?.values[$0] ?? 0).rounded()) }
                CoreGridCanvas(percents: percents)
                    .equatable()
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            if show("cpu.processes") {
                overviewDivider().padding(.top, 4)
                CardFooterActionRow(title: L("查看 CPU 占用排行"), icon: "list.bullet.indent") {
                    onInspectProcesses(.cpu)
                }
            }
        })
    }

    @inline(never)
    private func memoryCardRows(value: Double?, heroColor: Color) -> AnyView {
        AnyView(Group {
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
                    memoryLegendStrip()
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)
                } else if let pct = value {
                    miniCardBar(fraction: pct / 100, tint: heroColor)
                }
            }
            if show("mem.used") { metricRow("mem.used", label: L("已用内存"), tint: .teal) }
            detailRows("mem.app=应用内存|mem.wired=固定内存|mem.compressed=压缩内存")
            if show("mem.pressure"), let pressure = snapshot?.values["mem.pressure"] {
                let info = TickerMeta.pressureInfo(pressure)
                SummaryMetricRow(
                    title: L("内存压力"),
                    trailingText: info.label,
                    pillColor: info.color,
                    helpText: L("点击查看「内存压力」历史曲线")
                ) {
                    onInspectMetric("mem.pressure")
                }
            }
            if !cards.contains("swap"), show("swap.used") {
                metricRow("swap.used", label: L("交换空间"), tint: .indigo)
            }
            if show("mem.processes") {
                overviewDivider().padding(.top, 2)
                CardFooterActionRow(title: L("查看内存占用排行"), icon: "list.bullet.indent") {
                    onInspectProcesses(.memory)
                }
            }
        })
    }

    @inline(never)
    private func batteryCardRows(value: Double?, heroColor: Color) -> AnyView {
        AnyView(Group {
            if show("battery.bar"), let pct = value { miniCardBar(fraction: pct / 100, tint: heroColor) }
            if show("battery.status"), let state = snapshot?.values["battery.state"] {
                batteryStatusStrip(
                    state: Int(state.rounded()),
                    minutes: snapshot?.values["battery.time"],
                    adapterWatts: snapshot?.values["battery.adapter"]
                )
                .padding(.horizontal, 6)
            }
            if show("battery.pct") { metricRow("battery.pct", label: L("剩余电量"), percent: true, tint: heroColor) }
            detailRows("battery.inputPower=输入功率|battery.inputVoltage=输入电压|battery.inputCurrent=输入电流|battery.systemLoad=整机功耗|battery.watt=电池功率|battery.health=电池健康度|battery.cycles=循环次数|battery.temp=电池温度")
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
                .padding(horizontal: 6, vertical: 3.5)
            }
        })
    }

    @inline(never)
    private func metricRow(_ key: String, label: String, percent: Bool = false, tint: Color,
                           subtle: Bool = false, overlayKey: String? = nil, overlayTint: Color = .red) -> AnyView {
        AnyView(InteractiveMetricRow(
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
            expectsSparkline: true,
            onTap: { onInspectMetric(key) }
        )
        .equatable())
    }

    @MainActor private static var parsedDetailSpecs: [String: [(key: String, labelKey: String)]] = [:]

    @inline(never)
    private func detailRows(_ spec: String) -> AnyView {
        let parsed: [(key: String, labelKey: String)]
        if let cached = Self.parsedDetailSpecs[spec] {
            parsed = cached
        } else {
            let built: [(key: String, labelKey: String)] = spec.split(separator: "|").compactMap { entry in
                let kv = entry.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { return nil }
                return (String(kv[0]), String(kv[1]))
            }
            Self.parsedDetailSpecs[spec] = built
            parsed = built
        }
        let pairs: [(key: String, label: String)] = parsed.compactMap { entry in
            guard show(entry.key) else { return nil }
            return (entry.key, L10n.string(entry.labelKey))
        }
        return AnyView(ForEach(pairs, id: \.key) { metric in
            detailRow(metric.key, label: metric.label)
        })
    }

    @inline(never)
    private func detailRow(_ key: String, label: String) -> AnyView {
        guard let value = snapshot?.values[key] else { return AnyView(EmptyView()) }
        if MetricsStore.isStaticMetadataKey(key) {
            return AnyView(HStack(spacing: 6) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(MetricFormat.display(key, value))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(horizontal: 6, vertical: 3.5))
        }
        return AnyView(InteractiveMetricRow(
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
        .equatable())
    }
}

/// Preserves and restores the exact pixel scroll position of Overview's `NSScrollView`
/// when navigating into History or Activity and returning, without re-rendering SwiftUI on scroll.
private struct OverviewScrollKeeper: NSViewRepresentable {
    let model: PanelModel

    final class ProbeView: NSView {
        weak var model: PanelModel?
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?
        private var restored = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                attachIfNeeded()
                attemptRestore()
            } else {
                detach()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if superview != nil, window != nil {
                attachIfNeeded()
                attemptRestore()
            }
        }

        private func attachIfNeeded() {
            guard scrollView == nil else { return }
            var cursor = superview
            while let current = cursor {
                if let sv = current as? NSScrollView {
                    scrollView = sv
                    let clip = sv.contentView
                    clip.postsBoundsChangedNotifications = true
                    boundsObserver = NotificationCenter.default.addObserver(
                        forName: NSView.boundsDidChangeNotification,
                        object: clip,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.recordOffset() }
                    }
                    if let doc = sv.documentView {
                        doc.postsFrameChangedNotifications = true
                        frameObserver = NotificationCenter.default.addObserver(
                            forName: NSView.frameDidChangeNotification,
                            object: doc,
                            queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated {
                                guard let self, !self.restored else { return }
                                self.attemptRestore()
                            }
                        }
                    }
                    break
                }
                cursor = current.superview
            }
        }

        func attemptRestore() {
            guard !restored, let sv = scrollView, let model else { return }
            let target = model.scrollOffset
            guard target > 0.5 else {
                restored = true
                return
            }
            let clip = sv.contentView
            guard let doc = sv.documentView else { return }
            let maxY = doc.bounds.height - clip.bounds.height
            guard maxY > 0 else { return }
            let clamped = min(target, maxY)
            // Wait until document layout can actually reach the saved offset (or finish on next runloop tick).
            if maxY + 1 >= target {
                applyScroll(clamped, in: sv)
                restored = true
            } else {
                applyScroll(clamped, in: sv)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.restored, let sv = self.scrollView, let model = self.model,
                          let doc = sv.documentView else { return }
                    let finalMax = max(0, doc.bounds.height - sv.contentView.bounds.height)
                    self.applyScroll(min(model.scrollOffset, finalMax), in: sv)
                    self.restored = true
                }
            }
        }

        private func applyScroll(_ y: CGFloat, in sv: NSScrollView) {
            let clip = sv.contentView
            let origin = NSPoint(x: 0, y: y)
            if abs(clip.bounds.origin.y - y) > 0.5 || abs(clip.bounds.origin.x) > 0.01 {
                clip.scroll(to: origin)
                sv.reflectScrolledClipView(clip)
            }
        }

        private func recordOffset() {
            guard restored, let sv = scrollView, let model else { return }
            model.scrollOffset = max(0, sv.contentView.bounds.origin.y)
        }

        func detach() {
            if let obs = boundsObserver {
                NotificationCenter.default.removeObserver(obs)
                boundsObserver = nil
            }
            if let obs = frameObserver {
                NotificationCenter.default.removeObserver(obs)
                frameObserver = nil
            }
            scrollView = nil
            restored = false
        }

        deinit { detach() }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.model = model
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.model = model
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }
}
