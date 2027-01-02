import AppKit
import Combine
import os
import SwiftUI

struct PanelCardParam: Identifiable {
    let id: String
    let title: String
}

enum PanelCardCatalog {
    private static let spec = """
    cpu:cpu.freq=频率|cpu.busyMHz=CPU M|cpu.mPct=CPU 综合占用率|cpu.summary=系统/用户占比与运行时间|cpu.usage=总占用率|cpu.load=平均负载|cpu.freq.s=超级核频率|cpu.freq.p=性能核频率|cpu.freq.e=能效核频率|cpu.power=功耗|cpu.cores=单核负载网格|cpu.processes=CPU 占用排行入口
    gpu:gpu.busyMHz=GPU M|gpu.mPct=GPU 综合占用率|gpu.bar=占用进度条|gpu.usage=总占用率|gpu.renderer=渲染占用|gpu.tiler=分块占用|gpu.mem.inUse=已用显存|gpu.mem.alloc=分配显存|gpu.freq=频率|gpu.power=功耗|ane.power=神经引擎功耗
    power:watts.system=整机功耗|watts.compute=计算功耗|watts.cpu=CPU 功耗|watts.gpu=GPU 功耗|watts.ane=神经引擎功耗|watts.dram=内存功耗|watts.other=其他（估算）|watts.stats=一分钟平均与峰值
    memory:mem.bar=内存分布条|mem.used=已用内存|mem.app=应用内存|mem.wired=固定内存|mem.compressed=压缩内存|mem.pressure=内存压力|swap.used=交换空间|mem.processes=内存占用排行入口
    swap:swap.used=已用|swap.total=总量
    network:net.down=下载速率|net.up=上传速率|net.sessionDown=本次下载|net.sessionUp=本次上传|net.interface=网卡与本机 IP
    thermal:temp.cpu=CPU 温度|temp.gpu=GPU 温度|temp.soc=SoC 温度|temp.ane=神经引擎温度|power.total=计算功耗|dram.power=内存功耗|thermal.sensors=全部传感器列表
    fan:fan.rpm=当前转速|fan.target=目标转速|fan.min=最低转速|fan.max=最高转速
    disk:disk.bar=容量进度条|disk.free=可用空间|disk.physicalFree=直接剩余|disk.purgeable=可释放空间|disk.read=读取速率|disk.write=写入速率|disk.volumes=外接卷列表
    battery:battery.bar=电量进度条|battery.status=供电状态与充电器|battery.pct=剩余电量|battery.inputPower=输入功率|battery.inputVoltage=输入电压|battery.inputCurrent=输入电流|battery.systemLoad=整机功耗|battery.watt=电池功率|battery.health=健康度|battery.cycles=循环次数|battery.temp=温度|battery.capacity=最大容量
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

@Observable
final class OverviewProcesses {
    private(set) var rows: [ProcessRow] = []
    private(set) var column: ProcessSortColumn = .memory
    @ObservationIgnored private(set) var sample: [ProcessRow] = []
    @ObservationIgnored var inViewport = false
    @ObservationIgnored private var menuTracking = false
    @ObservationIgnored private var resumeCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var pending: [ProcessRow]?

    func setMenuTracking(_ value: Bool) {
        menuTracking = value
        guard !value, let pending else { return }
        resumeCooldownUntil = ProcessInfo.processInfo.systemUptime + ScrollSnapshotBuffer.menuResumeCooldown
        self.pending = nil
        self.sample = pending
        rank()
    }

    func select(_ next: ProcessSortColumn) {
        guard column != next else { return }
        column = next
        rank()
    }

    func update(_ sample: [ProcessRow]) {
        if menuTracking {
            pending = sample
            return
        }
        if ProcessInfo.processInfo.systemUptime < resumeCooldownUntil {
            return
        }
        self.sample = sample
        rank()
    }

    // Reuse the scanner's immutable snapshot for instant sorting and the detail jump.
    // Only rank the active column, using the activity list's tie breaks and precision.
    private func rank() {
        let column = self.column
        var best: [ProcessRow] = []
        best.reserveCapacity(6)
        for row in sample {
            ProcessesModel.insertTopRow(row, into: &best, limit: 5, column: column, ascending: false)
        }
        if rows != best { rows = best }
    }

    func releaseSample() {
        pending = nil
        sample = []
    }

    func clear() {
        inViewport = false
        releaseSample()
        if !rows.isEmpty { rows = [] }
    }
}

@Observable
final class OverviewPorts {
    private(set) var dev: [PortRow] = []
    private(set) var all: [PortRow] = []
    private(set) var loaded = false

    @ObservationIgnored var inViewport = false
    @ObservationIgnored private var menuTracking = false
    @ObservationIgnored private var resumeCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var pending: (dev: [PortRow], all: [PortRow])?

    func setMenuTracking(_ value: Bool) {
        menuTracking = value
        guard !value, let pending else { return }
        resumeCooldownUntil = ProcessInfo.processInfo.systemUptime + ScrollSnapshotBuffer.menuResumeCooldown
        publish(pending.dev, pending.all)
        self.pending = nil
    }

    func update(_ rows: [PortRow]) {
        if !menuTracking && ProcessInfo.processInfo.systemUptime < resumeCooldownUntil {
            return
        }
        var listeners: [PortRow] = []
        listeners.reserveCapacity(min(rows.count, 32))
        var seenPort = Set<Int>()
        for row in rows where row.state == "LISTEN" && row.transport.hasPrefix("TCP") && row.localPort > 0 {
            if seenPort.insert(row.localPort).inserted {
                listeners.append(row)
            }
        }
        tickerInsertionSort(&listeners) { a, b in a.localPort != b.localPort ? a.localPort < b.localPort : a.name < b.name }
        var topDev: [PortRow] = []
        topDev.reserveCapacity(6)
        for row in listeners where PortsModel.matchesDevService(row, isListener: true) {
            topDev.append(row)
            if topDev.count == 6 { break }
        }
        let topAll = Array(listeners.prefix(6))
        if menuTracking {
            pending = (topDev, topAll)
        } else {
            publish(topDev, topAll)
        }
    }

    private func publish(_ devRows: [PortRow], _ allRows: [PortRow]) {
        if !loaded { loaded = true }
        if dev != devRows { dev = devRows }
        if all != allRows { all = allRows }
    }

    func clear() {
        inViewport = false
        pending = nil
        if loaded { loaded = false }
        if !dev.isEmpty { dev = [] }
        if !all.isEmpty { all = [] }
    }
}

// Measure items in document coordinates. Scrolling moves only the clip.
// Keep each item's last sample for stable layout while it is offscreen.
@MainActor
final class OverviewViewport {
    nonisolated static let space = "overview.document"

    @MainActor @Observable
    final class Item {
        let id: String
        let usesSnapshot: Bool
        @ObservationIgnored var rect = CGRect.null
        @ObservationIgnored var needsRefresh = false
        @ObservationIgnored var valueKeys: [String]?
        var snapshot: PanelSnapshot?

        init(id: String, valueKeys: [String]?) {
            self.id = id
            self.valueKeys = valueKeys
            usesSnapshot = id != "processes" && id != "ports" && id != "bluetooth"
        }
    }

    private var bounds = CGRect.null
    private var items: [Item] = []
    private var scrolling = false

    func add(_ item: Item, model: PanelModel) {
        guard !items.contains(where: { $0 === item }) else { return }
        items.append(item)
        if item.usesSnapshot {
            item.snapshot = model.snapshot
            item.needsRefresh = false
        }
        update(item, model: model)
    }

    func remove(_ item: Item) {
        items.removeAll { $0 === item }
    }

    func place(_ item: Item, at rect: CGRect, model: PanelModel) {
        item.rect = rect
        update(item, model: model)
    }

    func move(to rect: CGRect, model: PanelModel) {
        guard rect != bounds else { return }
        bounds = rect
        for item in items where item.needsRefresh || !item.usesSnapshot {
            update(item, model: model)
        }
    }

    func setScrolling(_ value: Bool, model: PanelModel) {
        scrolling = value
        if !value {
            for item in items where !item.usesSnapshot { update(item, model: model) }
        }
    }

    private func update(_ item: Item, model: PanelModel) {
        guard !bounds.isNull, !item.rect.isNull else { return }
        let visible = bounds.intersects(item.rect)
        if item.usesSnapshot {
            if visible && item.needsRefresh {
                item.needsRefresh = false
                item.snapshot = model.snapshot
            }
            return
        }

        // Start immediately on entry. Keep the scanner's delta baseline if
        // the user crosses the same edge again during this gesture.
        guard visible || !scrolling else { return }
        switch item.id {
        case "processes":
            guard model.topProcesses.inViewport != visible else { return }
            model.topProcesses.inViewport = visible
            if !visible { model.topProcesses.releaseSample() }
        case "ports":
            guard model.topPorts.inViewport != visible else { return }
            model.topPorts.inViewport = visible
        default: return
        }
        model.onDemandChange?()
    }

    func publish(_ snapshot: PanelSnapshot) {
        for item in items where item.usesSnapshot {
            item.needsRefresh = !bounds.isNull && !item.rect.isNull && !bounds.intersects(item.rect)
            guard !item.needsRefresh else { continue }
            if let keys = item.valueKeys, let last = item.snapshot,
               keys.allSatisfy({ last.values[$0] == snapshot.values[$0] }) { continue }
            item.snapshot = snapshot
        }
    }
}

// Keep observation inside each cell, including closures used by expandable rows.
struct OverviewItem: View {
    let model: PanelModel
    let content: (PanelSnapshot) -> AnyView
    let valueKeys: [String]?
    @ViewState private var item: OverviewViewport.Item
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private static let empty = PanelSnapshot(timestamp: 0, values: [:], recent: [:])

    init(id: String, model: PanelModel, valueKeys: [String]? = nil, content: @escaping (PanelSnapshot) -> AnyView) {
        self.model = model
        self.content = content
        self.valueKeys = valueKeys
        _item = State(initialValue: OverviewViewport.Item(id: id, valueKeys: valueKeys))
    }

    var body: some View {
        let snapshot = item.usesSnapshot ? item.snapshot ?? model.snapshot : nil
        return content(snapshot ?? Self.empty)
            .onGeometryChange(for: CGRect.self) { geometry in
                voiceOver ? .infinite : geometry.frame(in: .named(OverviewViewport.space))
            } action: { rect in
                model.viewport.place(item, at: rect, model: model)
            }
            .onChange(of: valueKeys) { _, keys in
                item.valueKeys = keys
                item.snapshot = model.snapshot
            }
            .onAppear { model.viewport.add(item, model: model) }
            .onDisappear { model.viewport.remove(item) }
    }
}

@MainActor @Observable
final class PanelModel {
    private static let collapsedKey = "ticker.panel.collapsedCards"
    @ObservationIgnored var onDemandChange: (() -> Void)?
    // The overview depends on available hardware and the five-second clock for
    // peripheral refreshes. Only individual cells need the full sample.
    private(set) var availability = TileRow.Availability([:])
    private(set) var networkTick = 0
    let viewport = OverviewViewport()
    var snapshot: PanelSnapshot? {
        didSet {
            let next = TileRow.Availability(snapshot?.values ?? [:])
            if next != availability { availability = next }
            let tick = Int((snapshot?.timestamp ?? 0) / 5)
            if tick != networkTick { networkTick = tick }
            if coreKeys.isEmpty, let values = snapshot?.values {
                let ids = CoreKeyExtractor.sortedCoreIDs(from: values)
                if !ids.isEmpty { coreKeys = ids.map { "cpu.core.\($0)" } }
            }
            if let snapshot { viewport.publish(snapshot) }
        }
    }
    var collapsedCards: Set<String>
    var activeNetwork: ActiveNetworkInfo?
    var mountedVolumes: [MountedVolumeInfo] = []
    let topProcesses = OverviewProcesses()
    let topPorts = OverviewPorts()
    private(set) var coreKeys: [String] = []
    @ObservationIgnored var scrollOffset: CGFloat = 0
    @ObservationIgnored private var scrollBuffer = ScrollSnapshotBuffer()
    @ObservationIgnored private var requiredTrendKeys: [String] = []
    @ObservationIgnored private var trendKeysGeneration = 0
    @ObservationIgnored private var menuTrackingCancellable: AnyCancellable?
    let pageVisibleSubject = CurrentValueSubject<Bool, Never>(true)

    func setPageVisible(_ visible: Bool) {
        if pageVisibleSubject.value != visible {
            pageVisibleSubject.send(visible)
        }
    }

    @discardableResult
    func setRequiredTrendKeys(_ keys: [String]) -> Int? {
        guard requiredTrendKeys != keys else { return nil }
        requiredTrendKeys = keys
        trendKeysGeneration &+= 1
        return trendKeysGeneration
    }

    func freezeForDisclosure(reduced: Bool = false) {
        let duration = reduced ? 0 : PanelMotion.standardDuration + 0.06
        freezeForTransition(duration: duration)
    }

    func freezeForTransition(duration: TimeInterval) {
        guard duration > 0 else { return }
        scrollBuffer.freeze(for: duration) { [weak self] in
            guard let self, let pending = self.scrollBuffer.flushExpiredFreeze() else { return }
            self.snapshot = self.mergeMissingTrends(into: pending, from: self.snapshot)
        }
    }

    func setScrolling(_ scrolling: Bool) {
        if let flushed = scrollBuffer.setScrolling(scrolling) {
            snapshot = mergeMissingTrends(into: flushed, from: snapshot)
        }
    }

    func resetBuffer() {
        scrollBuffer.reset()
        topProcesses.clear()
        topPorts.clear()
    }

    func deliver(_ next: PanelSnapshot) {
        let merged = mergeMissingTrends(into: next, from: scrollBuffer.pending ?? snapshot)
        if let immediate = scrollBuffer.deliver(merged) {
            snapshot = immediate
        }
    }

    func backfillTrends(_ next: PanelSnapshot, generation: Int) {
        guard generation == trendKeysGeneration, !requiredTrendKeys.isEmpty else { return }
        func patch(_ target: PanelSnapshot) -> PanelSnapshot? {
            var recent = target.recent
            var patched = false
            for key in requiredTrendKeys where target.values[key] != nil && recent[key] == nil {
                if let series = next.recent[key], !series.isEmpty {
                    recent[key] = series
                    patched = true
                }
            }
            return patched ? PanelSnapshot(timestamp: target.timestamp, values: target.values, recent: recent, energy: target.energy, powerSampleTime: target.powerSampleTime, samplingCadence: target.samplingCadence) : nil
        }
        if scrollBuffer.isLocked {
            if scrollBuffer.pending != nil {
                scrollBuffer.patchPending(patch)
            } else if let current = snapshot, let updated = patch(current) {
                _ = scrollBuffer.deliver(updated)
            }
        } else {
            if let current = snapshot, let updated = patch(current) {
                snapshot = updated
            }
            scrollBuffer.patchPending(patch)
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
        return patched ? PanelSnapshot(timestamp: next.timestamp, values: next.values, recent: recent, energy: next.energy, powerSampleTime: next.powerSampleTime, samplingCadence: next.samplingCadence) : next
    }

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.collapsedKey) ?? []
        self.collapsedCards = Set(saved)
        self.menuTrackingCancellable = MenuTrackingMonitor.shared.isTrackingSubject
            .sink { [weak self] tracking in
                self?.setMenuTracking(tracking)
            }
    }

    private func setMenuTracking(_ tracking: Bool) {
        topProcesses.setMenuTracking(tracking)
        topPorts.setMenuTracking(tracking)
        if let pending = scrollBuffer.setMenuTracking(tracking) {
            snapshot = mergeMissingTrends(into: pending, from: snapshot)
        }
    }

    func toggleCollapsed(_ card: String, reduced: Bool = false) {
        freezeForDisclosure(reduced: reduced)
        if collapsedCards.contains(card) { collapsedCards.remove(card) }
        else { collapsedCards.insert(card) }
        UserDefaults.standard.set(Array(collapsedCards), forKey: Self.collapsedKey)
        onDemandChange?()
    }

    func activeTrendKeys(
        for cards: [String],
        hiddenMetrics: Set<String> = [],
        layout: PanelOverviewLayout = .list,
        tiles: [Config.Panel.Tile] = Config.Panel.Tile.defaults,
        compact: Bool = false
    ) -> [String] {
        if layout == .tiles {
            return TilePreviewDemand.trendKeys(for: tiles)
        }
        let hasDedicatedSwap = cards.contains("swap")
        var keys: [String] = []
        keys.reserveCapacity(13)
        for card in cards {
            if collapsedCards.contains(card) {
                if let key = Self.headlineKey(card, tiles: tiles, hidden: hiddenMetrics) { keys.append(key) }
                if card == "power", !hiddenMetrics.contains("watts.compute"), !hiddenMetrics.contains("watts.system") {
                    keys.append("power.total")
                }
                continue
            }
            if card == "cpu" || card == "gpu" {
                if let key = Self.headlineKey(card, tiles: tiles, hidden: hiddenMetrics) {
                    keys.append(key)
                    if key == "cpu.usage" { keys.append("cpu.system") }
                }
            }
            guard let cardTrends = MetricsStore.overviewTrendsByCard[card] else { continue }
            for k in cardTrends {
                if compact && k == "gpu.power" { continue }
                if card == "memory" && k == "swap.used" && hasDedicatedSwap { continue }
                if card == "power" {
                    if hiddenMetrics.contains(k == "power.total" ? "watts.compute" : "watts.system") { continue }
                } else if card == "fan" {
                    if hiddenMetrics.contains("fan.rpm") { continue }
                } else if hiddenMetrics.contains(k) { continue }
                keys.append(k)
            }
        }
        return keys
    }

    static func headlineKey(_ card: String, tiles: [Config.Panel.Tile], hidden: Set<String>) -> String? {
        switch card {
        case "cpu", "gpu":
            let mode = tiles.first { $0.id == card }?.primary ?? .loadM
            let key = mode.key(card)
            if !hidden.contains(key) { return key }
            return ProcessorDisplayMode.allCases.lazy.map { $0.key(card) }.first { !hidden.contains($0) }
        case "power":
            if !hidden.contains("watts.system") { return "battery.systemLoad" }
            return hidden.contains("watts.compute") ? nil : "power.total"
        case "memory": return "mem.pct"
        case "swap": return "swap.used"
        case "network": return "net.down"
        case "thermal": return "temp.cpu"
        case "fan":
            if !hidden.contains("fan.rpm") { return "fan.rpm" }
            if !hidden.contains("fan.target") { return "fan.target" }
            return nil
        case "disk": return "disk.free"
        case "battery": return "battery.pct"
        default: return nil
        }
    }
}

private struct MetricsExtrasTickObserver: View {
    let model: PanelModel
    let onNetworkTick: () -> Void
    let onExtrasTick: () -> Void
    let onVolumesTick: () -> Void

    var body: AnyView {
        let tick = model.networkTick
        return AnyView(Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: tick / 4) { _, _ in onExtrasTick() }
            .onChange(of: tick) { _, _ in onNetworkTick() }
            .onChange(of: tick / 3) { _, _ in onVolumesTick() })
    }
}

struct MetricsPanel: View {
    let model: PanelModel
    let overview: PanelOverviewState
    let metricNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    let onInspectPort: (PortRow?, Bool) -> Void
    let onMutateTiles: ([Config.Panel.Tile]) -> Void
    let onOpenTilesSettings: () -> Void
    let onOpenUpdates: () -> Void
    let onOpenSettings: () -> Void

    private var cards: [String] { overview.cards }
    private var hiddenMetrics: Set<String> { overview.hiddenMetrics }
    private var layout: PanelOverviewLayout { overview.layout }
    private var tiles: [Config.Panel.Tile] { overview.tiles }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) fileprivate var reduced
    @ViewState private var extrasGeneration: OSAllocatedUnfairLock<Bool>?
    private struct ExtrasDemand: Equatable {
        let network: Bool, volumes: Bool, bluetooth: Bool
        var sortByCharge = false
    }
    fileprivate var bluetoothNeedsAuth: Bool {
        OverviewExtras.needsBluetoothAuthorization(for: bluetoothAuthState)
    }
    private var tileRows: [TileRow] {
        guard layout == .tiles, model.availability.hasValues else { return [] }
        let availability = model.availability
        let hasBluetooth = !bluetoothDevices.isEmpty || bluetoothNeedsAuth
        return TileRow.pack(tiles) { availability.contains($0, hasBluetooth: hasBluetooth) }
    }

    private func extrasDemand(for rows: [TileRow]) -> ExtrasDemand {
        let visible = model.availability.hasValues
        if layout == .tiles {
            let network = rows.contains { $0.id == "network" || $0.lastID == "network" }
            var volumes = false
            // An enabled Bluetooth tile needs discovery even before the first device appears.
            var bluetooth = visible && tiles.contains { !$0.hidden && $0.id == "bluetooth" }
            for row in rows {
                guard let tile = row.wideTile else { continue }
                switch (tile.id, tile.resolvedStyle) {
                case ("disk", .bar), ("disk", .ring): volumes = true
                case ("battery", .ring): bluetooth = true
                default: break
                }
            }
            return ExtrasDemand(network: network, volumes: volumes, bluetooth: bluetooth, sortByCharge: bluetooth)
        }
        return ExtrasDemand(network: visible && cards.contains("network") && !model.collapsedCards.contains("network") && show("net.interface"),
                           volumes: visible && cards.contains("disk") && !model.collapsedCards.contains("disk") && show("disk.volumes"),
                           bluetooth: visible && cards.contains("bluetooth"))
    }
    @ViewState private var bluetoothDevices: [BluetoothDeviceBattery] = []
    @ViewState fileprivate var bluetoothAuthState: OverviewExtras.BluetoothAuthState = OverviewExtras.bluetoothAuthState
    @ViewState private var scrollTracker = ScrollRowHoverTracker()

    private func scrollContent(rows: [TileRow], viewport: CGSize) -> AnyView {
        let content = contentView(rows: rows)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.system(size: 12))
        return content.trackScrollActivity(
            scrollTracker,
            savedOffset: { [weak model] in model?.scrollOffset ?? 0 },
            onOffsetChanged: { [weak model] offset in
                guard let model else { return }
                model.scrollOffset = offset
                let bounds = CGRect(origin: CGPoint(x: 0, y: offset), size: viewport)
                model.viewport.move(to: bounds, model: model)
            }
        )
    }

    var body: some View {
        let rows = tileRows
        let demand = extrasDemand(for: rows)
        GeometryReader { geometry in
            let size = geometry.size
            let document = scrollContent(rows: rows, viewport: size)
                .coordinateSpace(name: OverviewViewport.space)
            Group {
                if layout == .tiles {
                    NativeDocumentScrollView(content: AnyView(document
                        .frame(width: size.width)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.colorScheme, colorScheme)
                        .focusEffectDisabled()
                    ))
                } else {
                    ScrollView { document }
                }
            }
            .onChange(of: size, initial: true) { _, size in
                let bounds = CGRect(origin: CGPoint(x: 0, y: model.scrollOffset), size: size)
                model.viewport.move(to: bounds, model: model)
            }
        }
        .background(MetricsExtrasTickObserver(
            model: model,
            onNetworkTick: { refreshActiveNetworkIfNeeded(demand) },
            onExtrasTick: { refreshBluetoothIfNeeded(demand) },
            onVolumesTick: { refreshVolumesIfNeeded(demand) }
        ))
        .onAppear { [model] in
            scrollTracker.onScrollingChanged = { [weak model] scrolling in
                guard let model else { return }
                model.setScrolling(scrolling)
                model.viewport.setScrolling(scrolling, model: model)
            }
            if model.pageVisibleSubject.value {
                restartExtras(demand)
            }
        }
        .onReceive(model.pageVisibleSubject.dropFirst().removeDuplicates()) { visible in
            if visible {
                if extrasGeneration == nil { restartExtras(demand) }
            } else {
                scrollTracker.reset()
                extrasGeneration?.withLock { $0 = false }
                extrasGeneration = nil
            }
        }
        .onDisappear {
            extrasGeneration?.withLock { $0 = false }
            extrasGeneration = nil
        }
        .onChange(of: demand) { _, next in
            if extrasGeneration != nil { restartExtras(next) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            refreshVolumesIfNeeded(demand)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            refreshVolumesIfNeeded(demand)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let nextAuth = OverviewExtras.bluetoothAuthState
            if bluetoothAuthState != nextAuth { bluetoothAuthState = nextAuth }
            refreshBluetoothIfNeeded(demand)
        }
    }

    private func restartExtras(_ demand: ExtrasDemand) {
        extrasGeneration?.withLock { $0 = false }
        extrasGeneration = OSAllocatedUnfairLock(initialState: true)
        refreshBluetoothIfNeeded(demand)
        refreshActiveNetworkIfNeeded(demand)
        refreshVolumesIfNeeded(demand)
    }

    private func refreshExtra<T: Equatable>(
        key: String,
        _ fetch: @escaping () -> T,
        isUnchanged: @escaping (T) -> Bool,
        apply: @escaping (T) -> Void
    ) {
        guard let generation = extrasGeneration else { return }
        let animation = PanelMotion.snappy(reduced: reduced)
        overviewExtrasQueue.async {
            guard generation.withLock({ $0 }) else { return }
            let next = fetch()
            DispatchQueue.main.async {
                MenuTrackingMonitor.shared.performAfterTracking(key: key) {
                    guard generation.withLock({ $0 }), !isUnchanged(next) else { return }
                    withAnimation(animation) { apply(next) }
                }
            }
        }
    }

    private func refreshActiveNetworkIfNeeded(_ demand: ExtrasDemand) {
        guard demand.network else { return }
        refreshExtra(
            key: "overview.network",
            NetworkProvider.activeInterfaceInfo,
            isUnchanged: { [weak model] in model == nil || model?.activeNetwork == $0 },
            apply: { [weak model] in model?.activeNetwork = $0 }
        )
    }

    private func refreshVolumesIfNeeded(_ demand: ExtrasDemand) {
        guard demand.volumes else { return }
        refreshExtra(
            key: "overview.volumes",
            OverviewExtras.mountedSecondaryVolumes,
            isUnchanged: { [weak model] in model == nil || model?.mountedVolumes == $0 },
            apply: { [weak model] in model?.mountedVolumes = $0 }
        )
    }

    private func refreshBluetoothIfNeeded(_ demand: ExtrasDemand) {
        let nextAuth = OverviewExtras.bluetoothAuthState
        if bluetoothAuthState != nextAuth { bluetoothAuthState = nextAuth }
        guard demand.bluetooth else {
            if !bluetoothDevices.isEmpty {
                withAnimation(PanelMotion.snappy(reduced: reduced)) { bluetoothDevices = [] }
            }
            return
        }
        let sortByCharge = demand.sortByCharge
        refreshExtra(
            key: "overview.bluetooth",
            {
                var devices = OverviewExtras.scanBluetoothBatteries()
                if sortByCharge { tickerInsertionSort(&devices) { $0.minPercent < $1.minPercent } }
                return devices
            },
            isUnchanged: { bluetoothDevices == $0 },
            apply: { bluetoothDevices = $0 }
        )
    }

    fileprivate func requestBluetoothAuthorization() {
        let current = OverviewExtras.bluetoothAuthState
        bluetoothAuthState = current
        if current == .notDetermined {
            guard let generation = extrasGeneration else { return }
            let sortByCharge = layout == .tiles
            overviewExtrasQueue.async {
                guard generation.withLock({ $0 }) else { return }
                var devices = OverviewExtras.scanBluetoothBatteries(requestPermission: true)
                if sortByCharge { tickerInsertionSort(&devices) { $0.minPercent < $1.minPercent } }
                let updatedAuth = OverviewExtras.bluetoothAuthState
                DispatchQueue.main.async {
                    guard generation.withLock({ $0 }) else { return }
                    bluetoothAuthState = updatedAuth
                    bluetoothDevices = devices
                }
            }
        } else if current != .allowed {
            OverviewExtras.openBluetoothPrivacySettings()
        }
    }

    private func contentView(rows: [TileRow]) -> AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            if !model.availability.hasValues {
                EmptyStateView(
                    icon: "waveform.path.ecg",
                    title: L("正在采集硬件数据…"),
                    detail: L("稍后显示实时指标")
                )
            } else if layout == .tiles {
                MetricsTilesView(
                    model: model,
                    bluetoothDevices: bluetoothDevices,
                    bluetoothAuthState: bluetoothAuthState,
                    onRequestBluetoothAuth: requestBluetoothAuthorization,
                    tiles: tiles,
                    rows: rows,
                    onInspectMetric: onInspectMetric,
                    onInspectProcesses: onInspectProcesses,
                    onInspectPort: onInspectPort,
                    onMutateTiles: onMutateTiles,
                    onOpenUpdates: onOpenUpdates,
                    onOpenTilesSettings: onOpenTilesSettings
                ).equatable()
            } else if cards.isEmpty {
                EmptyStateView(
                    icon: "square.grid.2x2",
                    title: L("暂无显示卡片"),
                    detail: L("在「设置 → 面板」中开启"),
                    actionTitle: L("前往设置"),
                    action: onOpenSettings
                )
            } else {
                erasedVStack(alignment: .leading, spacing: 8) {
                    ForEach(cards, id: \.self) { card in
                        if card == "bluetooth" {
                            if !bluetoothDevices.isEmpty || bluetoothNeedsAuth {
                                ListCard(panel: self, snapshot: nil).bluetoothCard(devices: bluetoothDevices)
                            }
                        } else if (card != "fan" && card != "battery") || model.availability.contains(card, hasBluetooth: false) {
                            OverviewItem(id: card, model: model) { sample in
                                ListCard(panel: self, snapshot: sample).render(card)
                            }
                        }
                    }
                }
            }
        })
    }

    private func show(_ key: String) -> Bool { !hiddenMetrics.contains(key) }
}

@MainActor
private struct ListCard {
    let panel: MetricsPanel
    let snapshot: PanelSnapshot?
    private var model: PanelModel { panel.model }
    private var overview: PanelOverviewState { panel.overview }
    private var hiddenMetrics: Set<String> { overview.hiddenMetrics }
    private var tiles: [Config.Panel.Tile] { overview.tiles }
    private var reduced: Bool { panel.reduced }

    @inline(never)
    func render(_ card: String) -> AnyView {
        guard let reading = headline(for: card) else { return AnyView(EmptyView()) }
        return AnyView(metricCard(card, value: reading.value, hero: reading.text, heroColor: reading.tint))
    }

    private func collapsibleCard(
        _ id: String,
        hero: String?,
        heroColor: Color,
        badge: ThermalThrottleBadge? = nil,
        @ErasedViewBuilder content: @escaping () -> AnyView
    ) -> SurfaceCard {
        let meta = TickerMeta.card(id)
        let collapsed = model.collapsedCards.contains(id)
        return SurfaceCard(padding: 8, cornerRadius: 10) {
            erasedVStack(alignment: .leading, spacing: collapsed ? 0 : 6) {
                let key = collapsed ? headlineMetric(id) : nil
                metricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed, badge: badge,
                                 trendKey: key, snapshot: collapsed ? snapshot : nil, reduced: reduced) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id, reduced: reduced) }
                }
                StagedDisclosure(isExpanded: !collapsed, content: content)
            }
        }
    }

    func bluetoothCard(devices: [BluetoothDeviceBattery]) -> SurfaceCard {
        let needsAuth = panel.bluetoothNeedsAuth
        let isDenied = panel.bluetoothAuthState == .denied || panel.bluetoothAuthState == .restricted
        let heroText: String
        let heroColor: Color
        if let minPct = devices.map(\.minPercent).min() {
            heroText = "\(minPct)%"
            heroColor = TickerMeta.batteryColor(percent: Double(minPct))
        } else {
            heroText = L("需要授权")
            heroColor = .orange
        }
        return collapsibleCard("bluetooth", hero: heroText, heroColor: heroColor) {
            erasedVStack(alignment: .leading, spacing: 6) {
                ForEach(devices) { device in
                    bluetoothDeviceRow(device)
                }
                if needsAuth {
                    erasedHStack(spacing: 8) {
                        uiText(
                            isDenied ? L("未开启蓝牙权限，无法读取耳机电量") : L("需要蓝牙权限以读取设备电量"),
                            size: 11,
                            style: .secondary,
                            lineLimit: 2
                        )
                        Spacer(minLength: 4)
                        ActionButton(
                            title: isDenied ? L("前往系统设置") : L("授权蓝牙"),
                            icon: isDenied ? "gearshape" : "dot.radiowaves.left.and.right",
                            mini: true,
                            action: panel.requestBluetoothAuthorization
                        )
                    }
                }
            }
            .padding(horizontal: 6, bottom: 2)
        }
    }

    private func headlineMetric(_ card: String) -> String? {
        if card == "power", snapshot?.values["battery.systemLoad"] == nil {
            return show("watts.compute") ? "power.total" : nil
        }
        return PanelModel.headlineKey(card, tiles: tiles, hidden: hiddenMetrics)
    }

    private func headline(for card: String) -> (value: Double?, text: String?, tint: Color)? {
        let key = headlineMetric(card)
        let value = key.flatMap { snapshot?.values[$0] }
        if card == "fan" {
            let v = snapshot?.values ?? [:]
            let hasFanHardware = v["fan.rpm"] != nil || v["fan.target"] != nil || v["fan.min"] != nil || v["fan.max"] != nil
            guard hasFanHardware else { return nil }
            let text = key.flatMap { k in value.map { MetricFormat.display(k, $0) } }
            return (value, text, TickerMeta.card("fan").tint)
        }
        if value == nil && card == "battery" { return nil }
        if card == "cpu" || card == "gpu" {
            let base = TickerMeta.card(card).tint
            let values = snapshot?.values ?? [:]
            let tile = tiles.first { $0.id == card }
            let secondary = tile?.secondary
            let mode = ProcessorDisplayMode.allCases.first { $0.key(card) == key }
            var text = mode.map { ($0 == .mPercent ? "M " : "") + ProcessorReading.text($0, value) }
            if let secondary, secondary != mode, show(secondary.key(card)), let v = values[secondary.key(card)] {
                text = (text ?? "—") + " · " + (secondary == .mPercent && mode != .loadM ? "M " : "") + ProcessorReading.text(secondary, v)
            }
            let percent = values[card + (mode == .usage ? ".usage" : ".mPct")]
            return (values[card + ".usage"], text, percent.map { TickerMeta.loadColor(percent: $0, base: base) } ?? base)
        }
        let tint: Color
        switch card {
        case "memory":
            tint = value.map { TickerMeta.loadColor(percent: $0, base: TickerMeta.card(card).tint) } ?? .secondary
        case "thermal": tint = value.map(TickerMeta.temperatureColor) ?? .orange
        case "battery": tint = TickerMeta.batteryColor(percent: value ?? 0)
        case "disk":
            if let total = snapshot?.values["disk.total"], total > 0, let free = value {
                tint = TickerMeta.diskUsageColor(fraction: min(max((total - free) / total, 0), 1))
            } else {
                tint = .secondary
            }
        default: tint = TickerMeta.card(card).tint
        }
        let text = key.flatMap { k in value.map { (card == "network" ? "↓ " : "") + MetricFormat.display(k, $0) } }
        return (value, text, tint)
    }

    private func metricCard(_ id: String, value: Double?, hero: String?, heroColor: Color) -> SurfaceCard {
        let badge = (id == "thermal" || id == "cpu") ? thermalThrottleBadgeInfo(snapshot?.values["thermal.state"]) : nil
        return collapsibleCard(id, hero: hero, heroColor: heroColor, badge: badge) {
            erasedVStack(alignment: .leading, spacing: 2) {
                metricCardRows(id, value: value, heroColor: heroColor)
            }
        }
    }

    private func show(_ key: String) -> Bool { !hiddenMetrics.contains(key) }

    @inline(never)
    private func miniCardBar(fraction: Double, tint: Color) -> AnyView {
        AnyView(MiniProgressBar(fraction: fraction, tint: tint, height: 4.5)
            .padding(horizontal: 6, bottom: 3))
    }

    @inline(never)
    private func metricCardRows(_ card: String, value: Double?, heroColor: Color) -> AnyView {
        switch card {
        case "power": return powerCardRows()
        case "cpu": return cpuCardRows(value: value, heroColor: heroColor)
        case "gpu":
            return erasedGroup {
                if show("gpu.bar"), let usage = value { miniCardBar(fraction: usage / 100, tint: heroColor) }
                processorRows("gpu", color: .purple)
                detailRows("gpu.renderer=渲染占用|gpu.tiler=分块占用")
                if show("gpu.mem.inUse"), let inUse = snapshot?.values["gpu.mem.inUse"] {
                    if show("gpu.mem.alloc"), let alloc = snapshot?.values["gpu.mem.alloc"], alloc > 0 {
                        summaryMetricRow(
                            title: L("显存"),
                            trailingText: "\(MetricFormat.display("gpu.mem.inUse", inUse)) / \(MetricFormat.display("gpu.mem.alloc", alloc))",
                            helpText: L("点击查看「%@」历史曲线", L("GPU 显存"))
                        ) {
                            panel.onInspectMetric("gpu.mem.inUse")
                        }
                    } else {
                        detailRow("gpu.mem.inUse", label: L("已用显存"))
                    }
                } else if show("gpu.mem.alloc") {
                    detailRow("gpu.mem.alloc", label: L("分配显存"))
                }
                if overview.compactList {
                    detailRows("gpu.power=功耗|ane.power=神经引擎功耗")
                } else {
                    if show("gpu.power") { metricRow("gpu.power", label: L("功耗"), tint: .purple, subtle: true) }
                    if show("ane.power") { detailRow("ane.power", label: L("神经引擎功耗")) }
                }
            }
        case "memory": return memoryCardRows(value: value, heroColor: heroColor)
        case "swap":
            return erasedGroup {
                if show("swap.used") { metricRow("swap.used", label: L("已用"), tint: .indigo) }
                if show("swap.total") { detailRow("swap.total", label: L("总量")) }
            }
        case "network":
            return erasedGroup {
                if show("net.down") { metricRow("net.down", label: L("下载速率"), tint: .cyan) }
                if show("net.up") { metricRow("net.up", label: L("上传速率"), tint: .blue) }
                detailRows("net.sessionDown=本次下载|net.sessionUp=本次上传|wifi.rate=Wi-Fi 速率|wifi.rssi=Wi-Fi 信号")
                if show("net.interface") { ActiveNetworkRow(info: model.activeNetwork, tick: model.networkTick) }
            }
        case "thermal":
            return erasedGroup {
                if show("temp.cpu") { metricRow("temp.cpu", label: L("CPU 温度"), tint: heroColor) }
                if show("temp.gpu") { metricRow("temp.gpu", label: L("GPU 温度"), tint: .orange) }
                detailRows("temp.soc=SoC 温度|temp.ane=神经引擎温度|power.total=计算功耗|dram.power=内存功耗")
                if show("thermal.sensors") {
                    overviewDivider().padding(.top, 2)
                    AllSensorsDisclosure(tick: Int((snapshot?.timestamp ?? 0) / 5), pageVisible: model.pageVisibleSubject)
                }
            }
        case "fan":
            return fanCardRows()
        case "disk":
            return erasedGroup {
                if show("disk.bar"), let total = snapshot?.values["disk.total"], total > 0, let free = value {
                    miniCardBar(fraction: (total - free) / total, tint: heroColor)
                }
                if show("disk.free") { metricRow("disk.free", label: L("可用空间"), tint: heroColor) }
                if let purgeable = snapshot?.values["disk.purgeable"], purgeable >= 1_000_000 {
                    detailRows("disk.physicalFree=直接剩余|disk.purgeable=可释放空间")
                }
                if snapshot?.values["disk.smart.warning"] == 1 {
                    uiText(L("SSD 存在 SMART 警告"), size: 11, weight: .semibold, color: .orange)
                }
                detailRows("disk.read=读取速率|disk.write=写入速率|disk.smart.health=SSD 健康度|disk.smart.tbw=SSD 累计写入|disk.smart.temp=SSD 温度")
                if show("disk.volumes") { mountedVolumesStrip(volumes: model.mountedVolumes) }
            }
        case "battery": return batteryCardRows(value: value, heroColor: heroColor)
        default: return AnyView(EmptyView())
        }
    }

    private func fanCardRows() -> AnyView {
        let vals = snapshot?.values ?? [:]
        let count = Int((vals["fan.count"] ?? 1).rounded())
        let anyManual = (vals["fan.anyManual"] ?? vals["fan.manual"] ?? 0) > 0.5
        let showRPM = show("fan.rpm")
        let showTarget = show("fan.target")
        let activeSlots = (0..<min(max(count, 0), FanMetricKeys.maxFans)).filter { vals[FanMetricKeys.slots[$0].rpm] != nil }
        let hasPerFan = count > 1 && !activeSlots.isEmpty
        let showMin = show("fan.min"), showMax = show("fan.max")
        let minVal = vals["fan.min"], maxVal = vals["fan.max"]
        let mergedRange = showMin && showMax && minVal != nil && maxVal != nil
        return erasedGroup {
            if hasPerFan {
                if showRPM {
                    ForEach(activeSlots, id: \.self) { idx in
                        let keys = FanMetricKeys.slots[idx]
                        if let rpm = vals[keys.rpm] {
                            let slotTarget = showTarget ? vals[keys.target] : nil
                            let slotManual = (vals[keys.manual] ?? 0) > 0.5
                            let valueText: String = {
                                if rpm < 1 {
                                    if let tgt = slotTarget, tgt >= 1 {
                                        return "\(L("停转")) → \(Int(tgt.rounded()))"
                                    }
                                    return L("停转")
                                }
                                if let tgt = slotTarget, abs(tgt - rpm) >= 50 {
                                    return "\(Int(rpm.rounded())) → \(Int(tgt.rounded()))"
                                }
                                return "\(Int(rpm.rounded())) RPM"
                            }()
                            let rowLabel = slotManual ? "\(L("风扇 %d", idx + 1)) · \(L("手动"))" : L("风扇 %d", idx + 1)
                            AnyView(InteractiveMetricRow(
                                metricKey: keys.rpm,
                                label: rowLabel,
                                value: valueText,
                                points: snapshot?.recent[keys.rpm],
                                end: snapshot?.timestamp ?? 0,
                                percent: false,
                                tint: slotManual ? .orange : HistoryPlot.subSeriesColor(for: keys.rpm, fallbackIndex: idx),
                                isMatched: false,
                                metricNamespace: panel.metricNamespace,
                                expectsSparkline: true,
                                onTap: { panel.onInspectMetric("fan.rpm") }
                            )
                            .equatable())
                        }
                    }
                } else if showTarget {
                    detailRow("fan.target", label: L("目标转速"))
                }
            } else {
                if showRPM { metricRow("fan.rpm", label: L("当前转速"), tint: .mint) }
                if anyManual {
                    erasedHStack(spacing: 6) {
                        Text(L("控制模式"))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        StatusPill(text: L("手动接管"), color: .orange)
                    }
                    .padding(horizontal: 6, vertical: 3.5)
                }
                if showTarget { detailRow("fan.target", label: L("目标转速")) }
            }
            if mergedRange, let minVal, let maxVal {
                overviewPair(L("转速范围"), "\(Int(minVal.rounded()))–\(Int(maxVal.rounded())) RPM")
                    .padding(horizontal: 6, vertical: 3)
            } else {
                if showMin { detailRow("fan.min", label: L("最低转速")) }
                if showMax { detailRow("fan.max", label: L("最高转速")) }
            }
        }
    }

    private var valuesHaveGroupFrequencies: Bool {
        let v = snapshot?.values
        return v?["cpu.freq.s"] != nil || v?["cpu.freq.p"] != nil || v?["cpu.freq.e"] != nil
    }

    private func processorRows(_ card: String, color: Color) -> AnyView {
        let primary = headlineMetric(card)
        let secondary = tiles.first(where: { $0.id == card })?.secondary?.key(card)
        let others = ProcessorDisplayMode.allCases.compactMap { mode -> (key: String, label: String)? in
            let key = mode.key(card)
            guard key != primary, show(key), snapshot?.values[key] != nil else { return nil }
            if overview.compactList, key == secondary { return nil }
            if card == "cpu", mode == .frequency, valuesHaveGroupFrequencies { return nil }
            return (key, mode == .usage ? L("总占用率") : MetricFormat.label(key).name)
        }
        return erasedGroup {
            if let primary {
                let split = primary == "cpu.usage"
                metricRow(primary, label: MetricFormat.label(primary).name,
                          percent: MetricFormat.formatKind(for: primary) == .percent,
                          tint: color, overlayKey: split ? "cpu.system" : nil)
            }
            if overview.compactList, card == "cpu", show("cpu.power") {
                pairedDetails(others + [(key: "cpu.power", label: L("功耗"))])
            } else { pairedDetails(others) }
        }
    }

    @inline(never)
    private func powerCardRows() -> AnyView {
        let v = snapshot?.values ?? [:]
        let key = headlineMetric("power")
        let components = [("cpu.power", "watts.cpu"), ("gpu.power", "watts.gpu"),
                          ("ane.power", "watts.ane"), ("dram.power", "watts.dram")]
        let details = components.compactMap { metric, toggle -> (key: String, label: String)? in
            show(toggle) ? (metric, MetricFormat.label(metric).name) : nil
        }
        return erasedGroup {
            if show("watts.system") { metricRow("battery.systemLoad", label: L("整机功耗"), tint: .orange) }
            if show("watts.compute") { metricRow("power.total", label: L("计算功耗"), tint: .blue) }
            if let key, let total = v[key], total > 0, !details.isEmpty {
                let segments = details.compactMap { item -> ProgressBarSegment? in
                    guard let power = v[item.key], item.key != "dram.power" || key != "power.total" else { return nil }
                    let tint: Color = switch item.key {
                    case "cpu.power": .blue
                    case "gpu.power": .purple
                    case "ane.power": .mint
                    default: .orange
                    }
                    return ProgressBarSegment(fraction: power / 1000 / total, color: tint)
                }
                SegmentedProgressBar(segments: segments, height: 4.5).padding(horizontal: 6, vertical: 4)
            }
            if show("watts.stats"), let key, let stats = snapshot?.powerSummary(key) {
                overviewPair(MetricFormat.label(key).name + " · " + L("最近一分钟"), stats).padding(horizontal: 6, vertical: 3)
            }
            pairedDetails(details, missing: true)
            if show("watts.other") {
                overviewPair(L("其他（估算）"), powerRemainder(v).map { MetricFormat.compactWatts($0) } ?? "—")
                    .padding(horizontal: 6, vertical: 3)
            }
        }
    }

    @inline(never)
    private func cpuCardRows(value: Double?, heroColor: Color) -> AnyView {
        let coreKeys = model.coreKeys
        return erasedGroup {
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
                        .padding(horizontal: 6, bottom: 2)
                } else if let usage = value {
                    miniCardBar(fraction: usage / 100, tint: heroColor)
                }
            }
            processorRows("cpu", color: .blue)
            if show("cpu.load"),
               let l1 = snapshot?.values["cpu.load1"],
               let l5 = snapshot?.values["cpu.load5"],
               let l15 = snapshot?.values["cpu.load15"] {
                summaryMetricRow(
                    title: L("平均负载"),
                    trailingText: String(format: "%.2f · %.2f · %.2f", l1, l5, l15),
                    helpText: L("点击查看「%@」历史曲线", L("1 分钟负载"))
                ) {
                    panel.onInspectMetric("cpu.load1")
                }
            }
            if !show("cpu.cores") || coreKeys.isEmpty {
                detailRows("cpu.freq.s=超级核频率|cpu.freq.p=性能核频率|cpu.freq.e=能效核频率")
            }
            if !overview.compactList && show("cpu.power") { detailRow("cpu.power", label: L("功耗")) }
            if show("cpu.cores"), !coreKeys.isEmpty {
                CoreGroups(keys: coreKeys, values: snapshot?.values ?? [:], display: overview.coreDisplay,
                           mode: tiles.first(where: { $0.id == "cpu" })?.primary ?? .loadM,
                           wide: true, interactive: true, inspect: panel.onInspectMetric, hidden: hiddenMetrics)
                    .padding(horizontal: 6, top: 4)
            }
            if show("cpu.processes") {
                overviewDivider().erasedPadding(.top, 4)
                cardFooterActionRow(title: L("查看 CPU 占用排行"), icon: "list.bullet.indent", reduced: reduced) {
                    panel.onInspectProcesses(.cpu, nil)
                }
            }
        }
    }

    @inline(never)
    private func memoryCardRows(value: Double?, heroColor: Color) -> AnyView {
        erasedGroup {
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
                        .padding(horizontal: 6, bottom: 2)
                } else if let pct = value {
                    miniCardBar(fraction: pct / 100, tint: heroColor)
                }
            }
            if show("mem.used") { metricRow("mem.used", label: L("已用内存"), tint: .teal) }
            detailRows("mem.app=应用内存|mem.wired=固定内存|mem.compressed=压缩内存")
            let pressure = snapshot?.values["mem.pressure"]
            let pressurePct = snapshot?.values["mem.pressurePct"]
            if show("mem.pressure"), pressure != nil || pressurePct != nil {
                let info = pressure.map { TickerMeta.pressureInfo($0) }
                let pctText = pressurePct.map { "\(Int($0.rounded()))%" }
                summaryMetricRow(
                    title: L("内存压力"),
                    trailingText: info?.label ?? L("未知"),
                    pillColor: info?.color ?? .secondary,
                    secondaryPillText: pctText,
                    helpText: L("点击查看「内存压力」历史曲线")
                ) {
                    panel.onInspectMetric(pressurePct != nil ? "mem.pressurePct" : "mem.pressure")
                }
            }
            if !overview.cards.contains("swap"), show("swap.used") {
                metricRow("swap.used", label: L("交换空间"), tint: .indigo)
            }
            if show("mem.processes") {
                overviewDivider().erasedPadding(.top, 2)
                cardFooterActionRow(title: L("查看内存占用排行"), icon: "list.bullet.indent", reduced: reduced) {
                    panel.onInspectProcesses(.memory, nil)
                }
            }
        }
    }

    @inline(never)
    private func batteryCardRows(value: Double?, heroColor: Color) -> AnyView {
        erasedGroup {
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
            detailRows("battery.inputPower=输入功率|battery.inputVoltage=输入电压|battery.inputCurrent=输入电流|battery.systemLoad=整机功耗|battery.watt=电池功率|battery.voltage=电池电压|battery.health=健康度|battery.cycles=循环次数|battery.temp=温度")
            if let sleepText = TimelineTracker.shared.latestSleepDrain?.summaryText {
                erasedHStack(spacing: 5) {
                    uiIcon("moon.zzz.fill", size: 9.5, color: .indigo)
                    uiText(sleepText, size: 11, style: .secondary, monospacedDigit: true, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                .padding(horizontal: 6, vertical: 3)
            }
            if show("battery.capacity"),
               let maxCap = snapshot?.values["battery.maxCap"],
               let designCap = snapshot?.values["battery.designCap"],
               maxCap > 0, designCap > 0 {
                erasedHStack(spacing: 6) {
                    Text(L("最大容量"))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    uiText("\(Int(maxCap.rounded())) / \(Int(designCap.rounded())) mAh", size: 11.5, style: .secondary, monospacedDigit: true)
                }
                .padding(horizontal: 6, vertical: 3.5)
            }
        }
    }

    @inline(never)
    private func metricRow(_ key: String, label: String, percent: Bool = false, tint: Color,
                           subtle: Bool = false, overlayKey: String? = nil, overlayTint: Color = .red) -> AnyView {
        AnyView(InteractiveMetricRow(
            metricKey: key,
            label: label,
            value: snapshot?.values[key].map { ProcessorReading.display(key, $0) },
            points: snapshot?.recent[key],
            overlayPoints: overlayKey.flatMap { snapshot?.recent[$0] },
            overlayTint: overlayTint,
            end: snapshot?.timestamp ?? 0,
            percent: percent,
            tint: tint,
            isMatched: overview.matchedMetric == key,
            metricNamespace: panel.metricNamespace,
            subtle: subtle,
            expectsSparkline: true,
            onTap: { panel.onInspectMetric(key) }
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
        return pairedDetails(pairs.filter { snapshot?.values[$0.key] != nil })
    }

    private func pairedDetails(_ pairs: [(key: String, label: String)], missing: Bool = false) -> AnyView {
        if !overview.compactList {
            return AnyView(ForEach(pairs, id: \.key) { metric in
                if missing && snapshot?.values[metric.key] == nil {
                    overviewPair(metric.label, "—").padding(horizontal: 6, vertical: 3)
                } else { detailRow(metric.key, label: metric.label) }
            })
        }
        return AnyView(ForEach(0..<((pairs.count + 1) / 2), id: \.self) { row in
            erasedHStack(spacing: 16) {
                ForEach(0..<2, id: \.self) { col in
                    let index = row * 2 + col
                    if index < pairs.count {
                        let pair = pairs[index]
                        let value = snapshot?.values[pair.key].map { ProcessorReading.display(pair.key, $0) }
                        tileMetricLink(overviewPair(pair.label, value ?? "—"), metric: pair.key,
                                       interactive: value != nil && !MetricsStore.isStaticMetadataKey(pair.key), inspect: panel.onInspectMetric)
                            .erasedFlexFrame(maxWidth: .infinity)
                    } else { Color.clear.frame(maxWidth: .infinity) }
                }
            }.padding(horizontal: 6, vertical: 3)
        })
    }

    @inline(never)
    private func detailRow(_ key: String, label: String) -> AnyView {
        guard let value = snapshot?.values[key] else { return AnyView(EmptyView()) }
        if MetricsStore.isStaticMetadataKey(key) {
            return erasedHStack(spacing: 6) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                uiText(MetricFormat.display(key, value), size: 12, weight: .medium, style: .secondary, monospacedDigit: true, lineLimit: 1)
            }
            .padding(horizontal: 6, vertical: 3.5)
        }
        return AnyView(InteractiveMetricRow(
            metricKey: key,
            label: label,
            value: ProcessorReading.display(key, value),
            points: nil,
            end: 0,
            percent: false,
            tint: TickerMeta.metricColor(for: key),
            isMatched: overview.matchedMetric == key,
            metricNamespace: panel.metricNamespace,
            subtle: true,
            onTap: { panel.onInspectMetric(key) }
        )
        .equatable())
    }
}
