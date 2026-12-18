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

@Observable
final class OverviewProcesses {
    private(set) var rows: [ProcessRow] = []
    private(set) var column: ProcessSortColumn = .memory
    @ObservationIgnored private(set) var sample: [ProcessRow] = []
    @ObservationIgnored private var scrolling = false
    @ObservationIgnored private var menuTracking = false
    @ObservationIgnored private var resumeCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var pending: [ProcessRow]?

    private var isSuspended: Bool { scrolling || menuTracking }

    func setScrolling(_ value: Bool) {
        scrolling = value
        flushIfReady()
    }

    func setMenuTracking(_ value: Bool) {
        menuTracking = value
        if !value, pending != nil {
            resumeCooldownUntil = ProcessInfo.processInfo.systemUptime + ScrollSnapshotBuffer.menuResumeCooldown
        }
        flushIfReady()
    }

    private func flushIfReady() {
        guard !isSuspended, let pending else { return }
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
        if isSuspended {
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

    func clear() {
        pending = nil
        sample = []
        if !rows.isEmpty { rows = [] }
    }
}

@Observable
final class OverviewPorts {
    private(set) var dev: [PortRow] = []
    private(set) var all: [PortRow] = []
    private(set) var loaded = false

    @ObservationIgnored private var scrolling = false
    @ObservationIgnored private var menuTracking = false
    @ObservationIgnored private var resumeCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var pending: (dev: [PortRow], all: [PortRow])?

    private var isSuspended: Bool { scrolling || menuTracking }

    func setScrolling(_ value: Bool) {
        scrolling = value
        flushIfReady()
    }

    func setMenuTracking(_ value: Bool) {
        menuTracking = value
        if !value, pending != nil {
            resumeCooldownUntil = ProcessInfo.processInfo.systemUptime + ScrollSnapshotBuffer.menuResumeCooldown
        }
        flushIfReady()
    }

    private func flushIfReady() {
        guard !isSuspended, let pending else { return }
        publish(pending.dev, pending.all)
        self.pending = nil
    }

    func update(_ rows: [PortRow]) {
        if !isSuspended && ProcessInfo.processInfo.systemUptime < resumeCooldownUntil {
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
        if isSuspended {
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
        pending = nil
        if loaded { loaded = false }
        if !dev.isEmpty { dev = [] }
        if !all.isEmpty { all = [] }
    }
}

@MainActor
final class PanelModel: ObservableObject {
    private static let collapsedKey = "ticker.panel.collapsedCards"
    var onCollapsedChange: (() -> Void)?
    @Published var snapshot: PanelSnapshot? {
        didSet {
            if coreKeys.isEmpty, let values = snapshot?.values {
                let ids = CoreKeyExtractor.sortedCoreIDs(from: values)
                if !ids.isEmpty { coreKeys = ids.map { "cpu.core.\($0)" } }
            }
        }
    }
    @Published var collapsedCards: Set<String>
    @Published var activeNetwork: ActiveNetworkInfo?
    @Published var mountedVolumes: [MountedVolumeInfo] = []
    let topProcesses = OverviewProcesses()
    let topPorts = OverviewPorts()
    private(set) var coreKeys: [String] = []
    var scrollOffset: CGFloat = 0
    private var scrollBuffer = ScrollSnapshotBuffer()
    private var requiredTrendKeys: [String] = []
    private var trendKeysGeneration = 0
    private var menuTrackingCancellable: AnyCancellable?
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

    func setScrolling(_ scrolling: Bool) {
        topProcesses.setScrolling(scrolling)
        topPorts.setScrolling(scrolling)
        if let pending = scrollBuffer.setScrolling(scrolling) {
            snapshot = mergeMissingTrends(into: pending, from: snapshot)
        }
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

    func resetBuffer() {
        scrollBuffer.reset()
        topProcesses.clear()
        topProcesses.setScrolling(false)
        topPorts.clear()
        topPorts.setScrolling(false)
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
            return patched ? PanelSnapshot(timestamp: target.timestamp, values: target.values, recent: recent) : nil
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
        return patched ? PanelSnapshot(timestamp: next.timestamp, values: next.values, recent: recent) : next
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
        onCollapsedChange?()
    }

    func activeTrendKeys(
        for cards: [String],
        hiddenMetrics: Set<String> = [],
        layout: PanelOverviewLayout = .list,
        tiles: [Config.Panel.Tile] = Config.Panel.Tile.defaults
    ) -> [String] {
        if layout == .tiles {
            var keys: [String] = []
            keys.reserveCapacity(8)
            for tile in tiles where !tile.hidden {
                let style = tile.resolvedStyle
                switch (tile.id, style) {
                case ("cpu", .sparkline):
                    keys.append("cpu.usage")
                    keys.append("cpu.system")
                case ("gpu", .sparkline):
                    keys.append("gpu.usage")
                case ("memory", .pressure):
                    keys.append("mem.pressure")
                case ("disk", .pulse):
                    keys.append("disk.read")
                    keys.append("disk.write")
                case ("network", .sparkline), ("network", .duplex):
                    keys.append("net.down")
                    keys.append("net.up")
                case ("thermal", .sparkline):
                    keys.append("temp.cpu")
                case ("power", .sparkline):
                    keys.append("battery.systemLoad")
                    keys.append("power.total")
                case ("battery", .sparkline):
                    keys.append("battery.pct")
                case ("fan", .sparkline):
                    keys.append("fan.rpm")
                case ("swap", .sparkline):
                    keys.append("swap.used")
                default: break
                }
            }
            return keys
        }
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
    private var matchedMetric: String? { overview.matchedMetric }

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var extrasGeneration: OSAllocatedUnfairLock<Bool>?
    private struct ExtrasDemand: Equatable {
        let network: Bool, volumes: Bool, bluetooth: Bool
        var sortByCharge = false
    }
    private var bluetoothNeedsAuth: Bool {
        OverviewExtras.needsBluetoothAuthorization(for: bluetoothAuthState)
    }
    private var tileRows: [TileRow] {
        guard layout == .tiles, let snapshot, !snapshot.values.isEmpty else { return [] }
        return TileRow.pack(tiles) { id in
            TileRow.isAvailable(id, values: snapshot.values, hasBluetooth: !bluetoothDevices.isEmpty || bluetoothNeedsAuth)
        }
    }

    private func extrasDemand(for rows: [TileRow]) -> ExtrasDemand {
        let visible = snapshot?.values.isEmpty == false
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
    @State private var bluetoothDevices: [BluetoothDeviceBattery] = []
    @State private var bluetoothAuthState: OverviewExtras.BluetoothAuthState = OverviewExtras.bluetoothAuthState
    @State private var scrollTracker = ScrollRowHoverTracker()
    private var snapshot: PanelSnapshot? { model.snapshot }
    private var extrasTick: Int { Int((snapshot?.timestamp ?? 0) / 20) }
    private var networkTick: Int { Int((snapshot?.timestamp ?? 0) / 5) }
    private var volumesTick: Int { Int((snapshot?.timestamp ?? 0) / 15) }

    var body: some View {
        let rows = tileRows
        let demand = extrasDemand(for: rows)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                contentView(rows: rows)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .trackScrollActivity(
                scrollTracker,
                savedOffset: { [weak model] in model?.scrollOffset ?? 0 },
                onOffsetChanged: { [weak model] in model?.scrollOffset = $0 }
            )
        }
        .font(.system(size: 12))
        .onAppear {
            scrollTracker.onScrollingChanged = { [weak model] scrolling in
                model?.setScrolling(scrolling)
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
        .onChange(of: extrasTick) { _, _ in refreshBluetoothIfNeeded(demand) }
        .onChange(of: networkTick) { _, _ in refreshActiveNetworkIfNeeded(demand) }
        .onChange(of: volumesTick) { _, _ in refreshVolumesIfNeeded(demand) }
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

    private func requestBluetoothAuthorization() {
        let current = OverviewExtras.bluetoothAuthState
        bluetoothAuthState = current
        if current == .notDetermined {
            let sortByCharge = layout == .tiles
            overviewExtrasQueue.async {
                var devices = OverviewExtras.scanBluetoothBatteries(requestPermission: true)
                if sortByCharge { tickerInsertionSort(&devices) { $0.minPercent < $1.minPercent } }
                let updatedAuth = OverviewExtras.bluetoothAuthState
                DispatchQueue.main.async {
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
            if snapshot?.values.isEmpty != false {
                EmptyStateView(
                    icon: "waveform.path.ecg",
                    title: L("正在采集硬件数据…"),
                    detail: L("首次数据通常在 1 秒内就绪")
                )
            } else if layout == .tiles, let snap = snapshot {
                MetricsTilesView(
                    snapshot: snap,
                    coreKeys: model.coreKeys,
                    activeNetwork: model.activeNetwork,
                    mountedVolumes: model.mountedVolumes,
                    bluetoothDevices: bluetoothDevices,
                    bluetoothAuthState: bluetoothAuthState,
                    onRequestBluetoothAuth: requestBluetoothAuthorization,
                    topProcesses: model.topProcesses,
                    topPorts: model.topPorts,
                    tiles: tiles,
                    rows: rows,
                    onInspectMetric: onInspectMetric,
                    onInspectProcesses: onInspectProcesses,
                    onInspectPort: onInspectPort,
                    onMutateTiles: onMutateTiles,
                    onOpenUpdates: onOpenUpdates,
                    onOpenTilesSettings: onOpenTilesSettings
                )
            } else if cards.isEmpty {
                EmptyStateView(
                    icon: "square.grid.2x2",
                    title: L("尚未选择概览卡片"),
                    detail: L("前往「设置 → 面板」勾选需要监控的卡片"),
                    actionTitle: L("前往设置"),
                    action: onOpenSettings
                )
            } else {
                erasedVStack(alignment: .leading, spacing: 8) {
                    ForEach(cards, id: \.self) { card in
                        if let view = cardView(card) { view }
                    }
                }
            }
        })
    }

    @inline(never)
    private func cardView(_ card: String) -> SurfaceCard? {
        if card == "bluetooth" {
            return (bluetoothDevices.isEmpty && !bluetoothNeedsAuth) ? nil : bluetoothCard(devices: bluetoothDevices)
        }
        guard let reading = headline(for: card) else { return nil }
        return metricCard(card, value: reading.value, hero: reading.text, heroColor: reading.tint)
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
                metricCardHeader(meta: meta, hero: hero, heroColor: heroColor, collapsed: collapsed, badge: badge, reduced: reduced) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.toggleCollapsed(id, reduced: reduced) }
                }
                StagedDisclosure(isExpanded: !collapsed, content: content)
            }
        }
    }

    private func bluetoothCard(devices: [BluetoothDeviceBattery]) -> SurfaceCard {
        let needsAuth = bluetoothNeedsAuth
        let isDenied = bluetoothAuthState == .denied || bluetoothAuthState == .restricted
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
                            action: requestBluetoothAuthorization
                        )
                    }
                }
            }
            .padding(horizontal: 6, bottom: 2)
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
        case "battery": tint = TickerMeta.batteryColor(percent: value ?? 0)
        case "disk":
            if let total = snapshot?.values["disk.total"], total > 0, let free = value {
                tint = TickerMeta.diskUsageColor(fraction: min(max((total - free) / total, 0), 1))
            } else {
                tint = .secondary
            }
        default: tint = TickerMeta.card(card).tint
        }
        let text = value.map { (card == "network" ? "↓ " : "") + MetricFormat.display(key, $0) }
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
        case "cpu": return cpuCardRows(value: value, heroColor: heroColor)
        case "gpu":
            return erasedGroup {
                if show("gpu.bar"), let usage = value { miniCardBar(fraction: usage / 100, tint: heroColor) }
                if show("gpu.usage") { metricRow("gpu.usage", label: L("图形占用"), percent: true, tint: heroColor) }
                if show("gpu.renderer") { detailRow("gpu.renderer", label: L("GPU 渲染占用")) }
                if show("gpu.tiler") { detailRow("gpu.tiler", label: L("GPU 分块占用")) }
                if show("gpu.mem.inUse"), let inUse = snapshot?.values["gpu.mem.inUse"] {
                    if show("gpu.mem.alloc"), let alloc = snapshot?.values["gpu.mem.alloc"], alloc > 0 {
                        summaryMetricRow(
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
            }
        case "memory": return memoryCardRows(value: value, heroColor: heroColor)
        case "swap":
            return erasedGroup {
                if show("swap.used") { metricRow("swap.used", label: L("已用交换"), tint: .indigo) }
                if show("swap.total") { detailRow("swap.total", label: L("交换总量")) }
            }
        case "network":
            return erasedGroup {
                if show("net.down") { metricRow("net.down", label: L("下行速率"), tint: .cyan) }
                if show("net.up") { metricRow("net.up", label: L("上行速率"), tint: .blue) }
                detailRows("net.sessionDown=本次累计下行|net.sessionUp=本次累计上行")
                if show("net.interface") { ActiveNetworkRow(info: model.activeNetwork, tick: networkTick) }
            }
        case "thermal":
            return erasedGroup {
                if show("temp.cpu") { metricRow("temp.cpu", label: L("CPU 芯片"), tint: heroColor) }
                if show("temp.gpu") { metricRow("temp.gpu", label: L("GPU 传感器"), tint: .orange) }
                detailRows("temp.soc=SoC 封装|temp.ane=神经引擎|power.total=总计算功耗|dram.power=DRAM 功耗")
                if show("thermal.sensors") {
                    overviewDivider().padding(.top, 2)
                    AllSensorsDisclosure(tick: Int((snapshot?.timestamp ?? 0) / 5))
                }
            }
        case "fan":
            return erasedGroup {
                if show("fan.rpm") { metricRow("fan.rpm", label: L("当前转速"), tint: .mint) }
                detailRows("fan.target=目标转速|fan.min=最低转速|fan.max=最高转速")
            }
        case "disk":
            return erasedGroup {
                if show("disk.bar"), let total = snapshot?.values["disk.total"], total > 0, let free = value {
                    miniCardBar(fraction: (total - free) / total, tint: heroColor)
                }
                if show("disk.free") { metricRow("disk.free", label: L("可用空间"), tint: heroColor) }
                if let purgeable = snapshot?.values["disk.purgeable"], purgeable >= 1_000_000 {
                    detailRows("disk.physicalFree=直接剩余|disk.purgeable=可释放空间")
                }
                detailRows("disk.read=读取速率|disk.write=写入速率")
                if show("disk.volumes") { mountedVolumesStrip(volumes: model.mountedVolumes) }
            }
        case "battery": return batteryCardRows(value: value, heroColor: heroColor)
        default: return AnyView(EmptyView())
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
            if show("cpu.usage") {
                metricRow("cpu.usage", label: L("总占用率"), percent: true,
                          tint: snapshot?.recent["cpu.system"]?.isEmpty == false ? .blue : heroColor,
                          overlayKey: "cpu.system", overlayTint: .red)
            }
            if show("cpu.load"),
               let l1 = snapshot?.values["cpu.load1"],
               let l5 = snapshot?.values["cpu.load5"],
               let l15 = snapshot?.values["cpu.load15"] {
                summaryMetricRow(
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
                    .padding(horizontal: 6, top: 4)
            }
            if show("cpu.processes") {
                overviewDivider().erasedPadding(.top, 4)
                cardFooterActionRow(title: L("查看 CPU 占用排行"), icon: "list.bullet.indent", reduced: reduced) {
                    onInspectProcesses(.cpu, nil)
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
                    onInspectMetric(pressurePct != nil ? "mem.pressurePct" : "mem.pressure")
                }
            }
            if !cards.contains("swap"), show("swap.used") {
                metricRow("swap.used", label: L("交换空间"), tint: .indigo)
            }
            if show("mem.processes") {
                overviewDivider().erasedPadding(.top, 2)
                cardFooterActionRow(title: L("查看内存占用排行"), icon: "list.bullet.indent", reduced: reduced) {
                    onInspectProcesses(.memory, nil)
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
            detailRows("battery.inputPower=输入功率|battery.inputVoltage=输入电压|battery.inputCurrent=输入电流|battery.systemLoad=整机功耗|battery.watt=电池功率|battery.health=电池健康度|battery.cycles=循环次数|battery.temp=电池温度")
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
