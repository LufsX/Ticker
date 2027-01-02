import AppKit
import SwiftUI

// MARK: - Overview Layout Mode Bar (List / Tiles Switcher)

struct OverviewLayoutSegmentedPicker: View {
    let layout: PanelOverviewLayout
    let onSelectLayout: (PanelOverviewLayout) -> Void
    @ViewState private var hoveredMode: PanelOverviewLayout?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(erasedHStack(spacing: 2) {
            ForEach(PanelOverviewLayout.allCases) { mode in
                let active = layout == mode
                let isHovered = hoveredMode == mode && !active
                erasedPlainButton {
                    guard layout != mode else { return }
                    onSelectLayout(mode)
                } label: {
                    erasedHStack(spacing: 4) {
                        uiIcon(mode.icon, size: 10, weight: active ? .semibold : .regular, color: active ? .accentColor : (isHovered ? .primary : .secondary))
                        uiText(mode.title, size: 11, weight: active ? .semibold : .medium, color: active ? .primary : (isHovered ? primaryInk(0.85) : .secondary), lineLimit: 1)
                    }
                    .animation(nil, value: layout)
                    .erasedFrame(width: 58, height: 21)
                    .background {
                        if isHovered {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(primaryInk(0.045))
                        }
                    }
                    .erasedAnimation(active ? nil : PanelMotion.quick(reduced: reduced), value: isHovered)
                    .erasedContentRect()
                }
                .erasedOnHover { over in
                    hoveredMode = over ? mode : (hoveredMode == mode ? nil : hoveredMode)
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .background {
            SlidingTrackHighlight(count: 2, selectedIndex: layout == .tiles ? 1 : 0, spacing: 2)
        }
        .erasedPadding(2)
        .background(SegmentSurface(radius: 7.5)))
    }
}

private extension PanelMotion {
    // The exit transition can outlive the Reduce Motion setting at insertion.
    private struct SlideOffset: ViewModifier {
        let distance: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduced

        func body(content: Content) -> some View {
            content.offset(x: reduced ? 0 : distance)
        }
    }

    static func overviewSlide(for layout: PanelOverviewLayout) -> AnyTransition {
        let distance: CGFloat = layout == .tiles ? 14 : -14
        let identity = SlideOffset(distance: 0)
        return .opacity.combined(with: .asymmetric(
            insertion: .modifier(active: SlideOffset(distance: distance), identity: identity),
            removal: .modifier(active: SlideOffset(distance: distance * 0.45), identity: identity)
        ))
    }
}

// SwiftUI keeps the outgoing page's original transition. Each layout
// enters and leaves on its own side, even when a switch is interrupted.
@MainActor @inline(never)
func overviewLayoutStage(
    _ layout: PanelOverviewLayout,
    reduced: Bool,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    let slide = PanelMotion.overviewSlide(for: layout)
    return erasedZStack(alignment: .topLeading) {
        content().id(layout).erasedTransition(slide)
    }
    .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
    .erasedPadding(3)
    .erasedClipped()
    .erasedPadding(-3)
    .erasedMotion(.stage, reduced: reduced, value: layout)
}

// MARK: - Tiles Grid Overview

enum TileRow: Identifiable, Equatable {
    case full(Config.Panel.Tile)
    case pair(Config.Panel.Tile, Config.Panel.Tile?)

    var id: String {
        switch self {
        case .full(let tile), .pair(let tile, _): return tile.id
        }
    }

    var wideTile: Config.Panel.Tile? {
        if case .full(let tile) = self { return tile }
        return nil
    }

    var lastID: String {
        if case .pair(_, let right?) = self { return right.id }
        return id
    }

    struct Availability: Equatable {
        let hasValues: Bool
        private let battery: Bool
        private let fan: Bool
        private let swap: Bool
        private let power: Bool

        init(_ values: [String: Double]) {
            hasValues = !values.isEmpty
            battery = values["battery.pct"] != nil
            fan = values["fan.rpm"] != nil
            swap = values["swap.used"] != nil || values["swap.total"] != nil
            power = values["battery.systemLoad"] != nil || values["power.total"] != nil
                || values["battery.inputPower"] != nil || values["cpu.power"] != nil || values["gpu.power"] != nil
        }

        func contains(_ id: String, hasBluetooth: Bool) -> Bool {
            switch id {
            case "battery": return battery
            case "fan": return fan
            case "bluetooth": return hasBluetooth
            case "swap": return swap
            case "power": return power
            default: return true
            }
        }
    }

    static func pack(_ tiles: [Config.Panel.Tile], available: (String) -> Bool = { _ in true }) -> [TileRow] {
        var rows: [TileRow] = []
        rows.reserveCapacity(tiles.count)
        var pendingHalf: Config.Panel.Tile?
        for tile in tiles where !tile.hidden && available(tile.id) {
            if tile.span == 2 {
                if let left = pendingHalf {
                    rows.append(.pair(left, nil))
                    pendingHalf = nil
                }
                rows.append(.full(tile))
            } else if let left = pendingHalf {
                rows.append(.pair(left, tile))
                pendingHalf = nil
            } else {
                pendingHalf = tile
            }
        }
        if let left = pendingHalf {
            rows.append(.pair(left, nil))
        }
        return rows
    }
}

struct TileLayoutMenu: View {
    let tile: Config.Panel.Tile
    let canMoveEarlier: Bool
    let canMoveLater: Bool
    var onInspect: ((String) -> Void)? = nil
    let onEdit: (Config.Panel.Tile) -> Void
    let onSelectStyle: (PanelTileStyle) -> Void
    let onSelectSpan: (Int) -> Void
    let onMoveEarlier: () -> Void
    let onMoveLater: () -> Void
    let onHide: () -> Void

    @inline(never)
    var body: AnyView {
        let styles = PanelTileStyle.supported(for: tile.id)
        return AnyView(Group {
            if tile.isProcessor {
                let detailKey = tile.id == "cpu" ? "temp.cpu" : "gpu.mem.inUse"
                if let onInspect {
                    Button(L("查看%@历史", MetricFormat.label(detailKey).name)) { onInspect(detailKey) }
                }
                ForEach([true, false], id: \.self) { primary in
                    Menu(primary ? L("主指标") : L("副指标")) {
                        ForEach(ProcessorDisplayMode.allCases, id: \.self) { mode in
                            if primary || mode != tile.primary {
                                Button {
                                    var next = tile
                                    next.choose(mode, primary: primary)
                                    onEdit(next)
                                } label: {
                                    if (primary ? tile.primary : tile.secondary) == mode { Label(mode.title, systemImage: "checkmark") }
                                    else { Text(mode.title) }
                                }
                            }
                        }
                        if !primary {
                            Button(L("无")) {
                                var next = tile
                                next.secondary = nil
                                onEdit(next)
                            }
                        }
                    }
                }
            }
            if styles.count > 1 {
                Menu(L("切换图表样式")) {
                    ForEach(styles) { candidate in
                        Button {
                            onSelectStyle(candidate)
                        } label: {
                            Label(candidate.title, systemImage: tile.resolvedStyle == candidate ? "checkmark" : candidate.icon)
                        }
                    }
                }
            }
            if Config.Panel.Tile.allowsHalfWidth(tile.id) {
                Button(tile.span == 2 ? L("切换为半宽") : L("切换为通栏")) {
                    onSelectSpan(tile.span == 2 ? 1 : 2)
                }
            }
            if canMoveEarlier || canMoveLater {
                Button(L("前移"), action: onMoveEarlier).disabled(!canMoveEarlier)
                Button(L("后移"), action: onMoveLater).disabled(!canMoveLater)
            }
            Button(L("隐藏此磁贴"), action: onHide)
        })
    }
}

struct MetricsTilesView: View, Equatable {
    let model: PanelModel
    let bluetoothDevices: [BluetoothDeviceBattery]
    let bluetoothAuthState: OverviewExtras.BluetoothAuthState
    let onRequestBluetoothAuth: () -> Void
    let tiles: [Config.Panel.Tile]
    let rows: [TileRow]
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    let onInspectPort: (PortRow?, Bool) -> Void
    let onMutateTiles: ([Config.Panel.Tile]) -> Void
    let onOpenUpdates: () -> Void
    let onOpenTilesSettings: () -> Void
    private let language = L10n.resolved

    @ViewState private var dropTargetTileID: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Samples update LiveTile directly. Rebuild menus and drop targets only
    // when their layout or the panel's other inputs change.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.language == rhs.language &&
            lhs.tiles == rhs.tiles && lhs.rows == rhs.rows &&
            lhs.bluetoothDevices == rhs.bluetoothDevices && lhs.bluetoothAuthState == rhs.bluetoothAuthState
    }

    @inline(never)
    var body: AnyView {
        if rows.isEmpty {
            return AnyView(EmptyStateView(
                icon: "square.grid.2x2",
                title: L("暂无显示磁贴"),
                detail: L("在「设置 → 面板」中开启"),
                actionTitle: L("前往设置"),
                action: onOpenTilesSettings
            ))
        }

        // Capture the current drag target separately from the equatable grid.
        let targetID = dropTargetTileID
        let reduced = self.reduced
        return AnyView(VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                switch row {
                case .full(let tile):
                    renderTile(tile, wide: true, targeted: targetID == tile.id, reduced: reduced)
                        .fixedSize(horizontal: false, vertical: true)
                case .pair(let left, let right):
                    EqualColumnLayout(gap: 8) {
                        renderTile(left, wide: false, targeted: targetID == left.id, reduced: reduced)
                        if let right {
                            renderTile(right, wide: false, targeted: targetID == right.id, reduced: reduced)
                                .id(right.id)
                        } else {
                            emptyLiveHalfSlot(after: left, targetID: targetID, reduced: reduced)
                        }
                    }
                }
            }
        }
        .erasedMotion(.quick, reduced: reduced, value: targetID))
    }

    private struct LiveTile: View {
        let grid: MetricsTilesView
        let tile: Config.Panel.Tile
        let wide: Bool
        @Environment(\.accessibilityReduceMotion) private var reducedMotion

        // A chart, clock or running total can change even if its latest reading
        // is identical. Only plain value tiles can skip a frame on equality.
        private var valueKeys: [String]? {
            switch (tile.id, tile.resolvedStyle) {
            case (_, .sparkline), (_, .pressure), (_, .pulse), (_, .duplex): return nil
            case ("disk", _):
                return ["disk.free", "disk.total", "disk.purgeable", "disk.physicalFree", "disk.read", "disk.write",
                        "disk.smart.health", "disk.smart.temp", "disk.smart.tbw", "disk.smart.hours", "disk.smart.warning"]
            case ("memory", _):
                return ["mem.pct", "mem.pressure", "mem.pressurePct", "mem.used", "mem.total",
                        "mem.app", "mem.wired", "mem.compressed", "swap.used"]
            case ("thermal", _):
                return ["thermal.state", "temp.cpu", "temp.gpu", "temp.soc", "temp.ane", "battery.temp"]
            case ("fan", _): return FanMetricKeys.tileWatchKeys
            case ("battery", _):
                return ["battery.pct", "battery.state", "battery.chargeReason", "battery.cycles", "battery.health",
                        "battery.watt", "battery.voltage", "battery.inputPower", "battery.time", "battery.temp"]
            case ("swap", _): return ["swap.used", "swap.total"]
            case ("load", _), ("pressure", _), ("cooling", _): return tile.summaryKeys
            default: return tile.isCustom ? tile.metrics : nil
            }
        }

        var body: some View {
            OverviewItem(id: tile.id, model: grid.model, valueKeys: valueKeys, content: content)
                .animation(PanelMotion.standard(reduced: reducedMotion), value: tile)
        }

        @inline(never)
        private func content(_ snapshot: PanelSnapshot) -> AnyView {
            let model = grid.model
            return TileContent(
                snapshot: snapshot,
                coreKeys: tile.id == "cpu" ? model.coreKeys : [],
                activeNetwork: tile.id == "network" ? model.activeNetwork : nil,
                mountedVolumes: tile.id == "disk" ? model.mountedVolumes : [],
                bluetoothDevices: grid.bluetoothDevices,
                bluetoothAuthState: grid.bluetoothAuthState,
                onRequestBluetoothAuth: grid.onRequestBluetoothAuth,
                topProcesses: model.topProcesses,
                topPorts: model.topPorts,
                onInspectMetric: grid.onInspectMetric,
                onInspectProcesses: grid.onInspectProcesses,
                onInspectPort: grid.onInspectPort,
                onOpenUpdates: grid.onOpenUpdates,
                interactive: true,
                hasDedicatedBluetoothTile: tile.id == "battery" && grid.tiles.contains { $0.id == "bluetooth" && !$0.hidden }
            ).render(tile, wide: wide)
        }
    }

    @inline(never)
    private func renderTile(_ tile: Config.Panel.Tile, wide: Bool, targeted: Bool, reduced: Bool) -> AnyView {
        let view = AnyView(LiveTile(grid: self, tile: tile, wide: wide))
        let withMenu = attachTileContextMenu(view, tile: tile)
        return attachTileLiveDrag(withMenu, tile: tile, targeted: targeted, reduced: reduced)
    }

    @inline(never)
    private func emptyLiveHalfSlot(after left: Config.Panel.Tile, targetID: String?, reduced: Bool) -> AnyView {
        let slotID = "empty:\(left.id)"
        let targeted = targetID == slotID
        let tiles = self.tiles
        return AnyView(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(targeted ? accentInk(0.08) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: targeted ? 1.2 : 0, dash: [4, 4]))
                        .foregroundStyle(targeted ? accentInk(0.75) : Color.clear)
                )
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { items, _ in
                    dropTargetTileID = nil
                    guard let dragged = items.first,
                          dragged != left.id,
                          Config.Panel.Tile.allowsHalfWidth(dragged),
                          let src = tiles.firstIndex(where: { $0.id == dragged }) else { return false }
                    var next = tiles
                    var item = next.remove(at: src)
                    guard let anchor = next.firstIndex(where: { $0.id == left.id }) else { return false }
                    item.hidden = false
                    item.span = 1
                    next.insert(item, at: anchor + 1)
                    withAnimation(PanelMotion.reorder(reduced: reduced)) {
                        onMutateTiles(next)
                    }
                    return true
                } isTargeted: { inside in
                    if inside {
                        dropTargetTileID = slotID
                    } else if dropTargetTileID == slotID {
                        dropTargetTileID = nil
                    }
                }
        )
    }

    @inline(never)
    private func attachTileLiveDrag(_ content: AnyView, tile: Config.Panel.Tile, targeted: Bool, reduced: Bool) -> AnyView {
        let meta = TickerMeta.card(tile.id)
        let tiles = self.tiles
        return AnyView(content
            .tileOutline(targeted ? accentInk(0.85) : nil, width: 1.5, animated: true)
            .zIndex(targeted ? 2 : 0)
            .draggable(tile.id) { settingsDragPill(meta.title, icon: meta.icon) }
            .dropDestination(for: String.self) { items, _ in
                dropTargetTileID = nil
                guard let dragged = items.first,
                      let src = tiles.firstIndex(where: { $0.id == dragged }),
                      let dst = tiles.firstIndex(where: { $0.id == tile.id }),
                      src != dst else { return false }
                var next = tiles
                let item = next.remove(at: src)
                next.insert(item, at: dst)
                withAnimation(PanelMotion.reorder(reduced: reduced)) {
                    onMutateTiles(next)
                }
                return true
            } isTargeted: { inside in
                if inside {
                    dropTargetTileID = tile.id
                } else if dropTargetTileID == tile.id {
                    dropTargetTileID = nil
                }
            })
    }

    @inline(never)
    private func attachTileContextMenu(_ content: AnyView, tile: Config.Panel.Tile) -> AnyView {
        let tiles = self.tiles
        let rows = self.rows
        let onOpenTilesSettings = self.onOpenTilesSettings
        func change(_ edit: (inout Config.Panel.Tile) -> Void) {
            var next = tiles
            guard let index = next.firstIndex(where: { $0.id == tile.id }) else { return }
            edit(&next[index])
            onMutateTiles(next)
        }
        func move(_ step: Int) {
            guard let source = tiles.firstIndex(where: { $0.id == tile.id }) else { return }
            var target = source + step
            while tiles.indices.contains(target) {
                let id = tiles[target].id
                if rows.contains(where: { $0.id == id || $0.lastID == id }) {
                    var next = tiles
                    next.swapAt(source, target)
                    onMutateTiles(next)
                    return
                }
                target += step
            }
        }
        return AnyView(content.contextMenu {
            TileLayoutMenu(
                tile: tile,
                canMoveEarlier: rows.first?.id != tile.id,
                canMoveLater: rows.last?.lastID != tile.id,
                onInspect: onInspectMetric,
                onEdit: { edited in change { $0 = edited } },
                onSelectStyle: { style in
                    change { $0.style = style == PanelTileStyle.supported(for: tile.id).first ? nil : style }
                },
                onSelectSpan: { span in change { $0.span = span } },
                onMoveEarlier: { move(-1) },
                onMoveLater: { move(1) },
                onHide: { change { $0.hidden = true } }
            )
            Divider()
            Button(L("自定义布局…"), action: onOpenTilesSettings)
        })
    }
}

@MainActor
private struct TileContent {
    let snapshot: PanelSnapshot
    let coreKeys: [String]
    let activeNetwork: ActiveNetworkInfo?
    let mountedVolumes: [MountedVolumeInfo]
    let bluetoothDevices: [BluetoothDeviceBattery]
    let bluetoothAuthState: OverviewExtras.BluetoothAuthState
    var onRequestBluetoothAuth: (() -> Void)? = nil
    let topProcesses: OverviewProcesses
    let topPorts: OverviewPorts
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    let onInspectPort: (PortRow?, Bool) -> Void
    let onOpenUpdates: () -> Void
    let interactive: Bool
    let hasDedicatedBluetoothTile: Bool

    @inline(never)
    func render(_ tile: Config.Panel.Tile, wide: Bool) -> AnyView {
        let style = tile.resolvedStyle
        let view: AnyView
        switch tile.id {
        case "system": view = systemTile()
        case "cpu", "gpu": view = processorTile(tile, wide: wide)
        case "load", "pressure", "cooling", "energy": view = summaryTile(tile, wide: wide)
        case _ where tile.isCustom: view = summaryTile(tile, wide: wide)
        case "memory": view = memoryTile(wide: wide, style: style)
        case "disk": view = diskTile(wide: wide, style: style)
        case "network": view = networkTile(wide: wide, style: style)
        case "thermal": view = thermalTile(wide: wide, style: style)
        case "power":
            if snapshot.values["power.total"] == nil {
                view = tileCard(id: tile.id, icon: "bolt.fill", iconTint: .yellow, title: L("功耗"),
                                metric: snapshot.values["battery.systemLoad"] == nil ? nil : "battery.systemLoad") {
                    ForEach(["battery.systemLoad", "cpu.power", "gpu.power", "ane.power", "dram.power"], id: \.self) { key in
                        let reading = snapshot.values[key].map { MetricFormat.display(key, $0) }
                        tileMetricLink(overviewPair(MetricFormat.label(key).name, reading ?? "—"), metric: key,
                                       interactive: interactive && reading != nil, inspect: onInspectMetric)
                    }
                }
            } else { view = powerTile(wide: wide, style: style) }
        case "battery": view = batteryTile(wide: wide, style: style)
        case "processes":
            view = AnyView(ProcessesTile(model: topProcesses, interactive: interactive, onInspectProcesses: onInspectProcesses).equatable())
        case "ports":
            view = AnyView(PortsTile(model: topPorts, wide: wide, interactive: interactive, onInspectPort: onInspectPort).equatable())
        case "fan": view = fanTile(wide: wide, style: style)
        case "swap": view = swapTile(wide: wide, style: style)
        case "bluetooth": view = bluetoothTile(wide: wide)
        default: return AnyView(EmptyView())
        }
        return view
    }

    // MARK: - Shared Tile Chrome

    @inline(__always)
    private func tileCard(
        id: String,
        icon: String,
        iconTint: Color,
        title: String,
        subtitle: String? = nil,
        badge: (text: String, color: Color)? = nil,
        customBadge: AnyView? = nil,
        badgeHelp: String? = nil,
        badgeMetric: String? = nil,
        alertTint: Color? = nil,
        metric: String? = nil,
        @ErasedViewBuilder content: () -> AnyView
    ) -> AnyView {
        let header = TileHeader(
            icon: icon, iconTint: iconTint, title: title, subtitle: subtitle,
            badge: badge, badgeHelp: badgeHelp, badgeMetric: interactive ? badgeMetric : nil,
            onInspectMetric: onInspectMetric
        )
        return tileSurface(
            id: id, header: header, customBadge: customBadge,
            alertTint: alertTint, metric: metric, content: content()
        )
    }

    private struct TileHeader: View, Equatable {
        let icon: String
        let iconTint: Color
        let title: String
        let subtitle: String?
        let badge: (text: String, color: Color)?
        let badgeHelp: String?
        let badgeMetric: String?
        let onInspectMetric: (String) -> Void

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.icon == rhs.icon && lhs.iconTint == rhs.iconTint &&
                lhs.title == rhs.title && lhs.subtitle == rhs.subtitle &&
                lhs.badge?.text == rhs.badge?.text && lhs.badge?.color == rhs.badge?.color &&
                lhs.badgeHelp == rhs.badgeHelp && lhs.badgeMetric == rhs.badgeMetric
        }

        var body: AnyView { row(customBadge: nil) }

        @inline(never)
        func row(customBadge: AnyView?) -> AnyView {
            erasedHStack(spacing: 4.5) {
                uiIcon(icon, size: 11, weight: .semibold, color: iconTint)
                uiText(title, size: 11.5, weight: .semibold, style: .secondary, lineLimit: 1, minScale: 0.88)
                    .layoutPriority(1)
                if let subtitle, !subtitle.isEmpty {
                    uiText(subtitle, size: 10.5, style: .tertiary, lineLimit: 1)
                }
                Spacer(minLength: 2)
                if let customBadge {
                    customBadge
                } else if let badge {
                    let pill = AnyView(StatusPill(text: badge.text, color: badge.color, compact: true))
                    if let badgeMetric {
                        _erasedPlainButton(label: pill) { [onInspectMetric] in
                            onInspectMetric(badgeMetric)
                        }
                        .erasedHelp(badgeHelp ?? "")
                    } else {
                        pill
                    }
                }
            }
        }
    }

    @inline(never)
    private func tileSurface(
        id: String,
        header: TileHeader,
        customBadge: AnyView?,
        alertTint: Color?,
        metric: String?,
        content: AnyView
    ) -> AnyView {
        let card = SurfaceCard(padding: 10, cornerRadius: 11) {
            erasedVStack(alignment: .leading, spacing: 5.5) {
                if let customBadge {
                    header.row(customBadge: customBadge)
                } else {
                    header.equatable()
                }
                content
            }
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        let decorated = AnyView(card).tileOutline(alertTint?.opacity(0.45), animated: true)
        guard interactive, let metric else { return decorated }
        return AnyView(TileTapWrapper(hoverID: "tile:\(id)", action: { [onInspectMetric] in
            onInspectMetric(metric)
        }, content: decorated))
    }

    @inline(never)
    private func heroValue(_ number: String, unit: String = "", color: Color = .primary) -> AnyView {
        AnyView(HeroValue(number: number, unit: unit, color: color).equatable())
    }

    private struct HeroValue: View, Equatable {
        let number: String
        let unit: String
        let color: Color

        var body: AnyView {
            erasedHStack(alignment: .firstTextBaseline, spacing: 2.5) {
                uiText(number, size: 23, weight: .bold, design: .rounded, color: color, monospacedDigit: true, lineLimit: 1, minScale: 0.7)
                if !unit.isEmpty {
                    uiText(unit, size: 11.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.8)
                }
            }
        }
    }

    @inline(never)
    private func tileFooter(_ text: String) -> AnyView {
        uiText(text, size: 10.5, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
    }

    @inline(never)
    private func legendItem(color: Color, label: String, value: String, dimmed: Bool = false) -> AnyView {
        AnyView(LegendItem(color: color, label: label, value: value, dimmed: dimmed).equatable())
    }

    private struct LegendItem: View, Equatable {
        let color: Color
        let label: String
        let value: String
        let dimmed: Bool

        var body: AnyView {
            erasedHStack(spacing: 3) {
                uiDot(color, size: 5.5)
                uiText(label, size: 10, style: .secondary, lineLimit: 1, minScale: 0.82)
                uiText(value, size: 10, weight: .medium, color: primaryInk(0.85), monospacedDigit: true, lineLimit: 1, minScale: 0.82)
            }
            .erasedOpacity(dimmed ? 0.45 : 1)
        }
    }

    @inline(never)
    private func tileBody(
        center: Bool = false,
        gap: CGFloat = 5.5,
        content: AnyView,
        footer: AnyView
    ) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 0) {
            if center { Spacer(minLength: 0) }
            content
            Spacer(minLength: gap)
            footer
        }
    }

    @inline(never)
    private func tileMiniBar(fraction: Double, tint: Color, vPad: CGFloat = 7) -> AnyView {
        MiniProgressBar(fraction: fraction, tint: tint, height: 6).erasedPadding(.vertical, vPad)
    }

    @inline(never)
    private func tileSegBar(segments: [ProgressBarSegment], vPad: CGFloat = 7) -> AnyView {
        SegmentedProgressBar(segments: segments, height: 6).erasedPadding(.vertical, vPad)
    }

    @inline(never)
    private func tileSparkline(
        key: String,
        points: [MetricPoint],
        overlayPoints: [MetricPoint]? = nil,
        overlayTint: Color = .red,
        percentage: Bool,
        banded: Bool = false,
        tint: Color
    ) -> AnyView {
        AreaSparkline(
            metricKey: interactive ? key : nil,
            points: points,
            overlayPoints: overlayPoints,
            overlayTint: overlayTint,
            end: snapshot.timestamp,
            percentage: percentage,
            banded: banded,
            tint: tint
        )
        .equatable()
        .erasedFrame(height: 22)
    }

    private func compactFreq(_ mhz: Double) -> String {
        if mhz >= 1000 {
            return MetricFormat.parts(kind: .freq, mhz, displayUnit: "GHz").0 + " GHz"
        }
        return "\(Int(mhz.rounded())) MHz"
    }

    // MARK: - 1. System Summary Strip (No arbitrary score — pure hardware metadata)

    private static let osText: String = {
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        return osVer.patchVersion > 0
            ? "macOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
            : "macOS \(osVer.majorVersion).\(osVer.minorVersion)"
    }()

    private static let coreTopologyText: String? = {
        var s = 0, p = 0, e = 0
        for kind in CPUProvider.clusterKinds {
            switch kind {
            case 3: s += 1
            case 2: p += 1
            case 1: e += 1
            default: break
            }
        }
        var parts: [String] = []
        parts.reserveCapacity(3)
        if s > 0 { parts.append("\(s)S") }
        if p > 0 { parts.append("\(p)P") }
        if e > 0 { parts.append("\(e)E") }
        if !parts.isEmpty { return parts.joined(separator: "+") }
        let total = ChipProfile.current.totalCores
        return total > 0 ? "\(total)C" : nil
    }()

    @inline(never)
    private func systemTile() -> AnyView {
        let uptimeText = L("已运行 %@", L10n.duration(OverviewExtras.systemUptimeSeconds()))
        let updateVersion: String? = {
            guard AppUpdater.isInitialized else { return nil }
            switch AppUpdater.shared.state {
            case .available(let info): return info.version
            case .readyToRelaunch(let ver): return ver
            default: return nil
            }
        }()

        let v = snapshot.values
        let thermalState = Int((v["thermal.state"] ?? 0).rounded())
        let memPressure = Int((v["mem.pressure"] ?? 0).rounded())
        let batState = Int((v["battery.state"] ?? 0).rounded())
        let isDeficit = ((v["battery.inputPower"] ?? 0) > 0.5 || batState > 0) && (v["battery.watt"] ?? 0) < -0.4

        return AnyView(SystemTile(
            uptimeText: uptimeText, updateVersion: updateVersion,
            thermalState: thermalState, memPressure: memPressure, isDeficit: isDeficit,
            interactive: interactive, onInspectMetric: onInspectMetric, onOpenUpdates: onOpenUpdates
        ).equatable())
    }

    private struct SystemTile: View, Equatable {
        let uptimeText: String
        let updateVersion: String?
        let thermalState: Int
        let memPressure: Int
        let isDeficit: Bool
        let interactive: Bool
        let onInspectMetric: (String) -> Void
        let onOpenUpdates: () -> Void
        private let language = L10n.resolved

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.uptimeText == rhs.uptimeText && lhs.updateVersion == rhs.updateVersion &&
                lhs.thermalState == rhs.thermalState && lhs.memPressure == rhs.memPressure &&
                lhs.isDeficit == rhs.isDeficit && lhs.interactive == rhs.interactive && lhs.language == rhs.language
        }

        var body: AnyView {
            let chip = ChipProfile.current
            return FlowChipRow(spacing: 5) {
                uiText(chip.shortBrand, size: 10.5, weight: .semibold, color: .accentColor)
                    .padding(horizontal: 7.5, vertical: 2.5)
                    .erasedRoundedFill(accentInk(0.13), radius: 5.5)
                if let coreBadge = TileContent.coreTopologyText { systemChip(coreBadge) }
                if chip.memoryGB > 0 { systemChip("\(chip.memoryGB) GB") }
                if let display = OverviewExtras.displaySummary() { systemChip(display) }
                systemChip(TileContent.osText)
                systemChip(uptimeText)
                if thermalState >= 2 {
                    systemAlertChip(L("热节流"), color: .red, metric: "thermal.state")
                }
                if memPressure >= 2 {
                    systemAlertChip(L("内存压力"), color: memPressure >= 4 ? .red : .orange, metric: "mem.pressure")
                }
                if isDeficit {
                    systemAlertChip(L("供电不足"), color: .orange, metric: "battery.watt")
                }
                if let ver = updateVersion {
                    erasedPlainButton(action: onOpenUpdates) {
                        uiText(L("更新 %@", ver), size: 10.5, weight: .semibold, color: .green)
                            .padding(horizontal: 7, vertical: 2.5)
                            .erasedRoundedFill(Color.green.opacity(0.15), radius: 5.5)
                    }
                }
            }
            .erasedPadding(.horizontal, 1)
        }

        @inline(never)
        private func systemAlertChip(_ text: String, color: Color, metric: String) -> AnyView {
            let pill = erasedHStack(spacing: 3.5) {
                uiDot(color, size: 5)
                uiText(text, size: 10, weight: .semibold, color: color)
            }
            .padding(horizontal: 6.5, vertical: 2.5)
            .erasedRoundedFill(color.opacity(0.14), radius: 5.5)
            return tileMetricLink(pill, metric: metric, interactive: interactive, inspect: onInspectMetric)
        }

        @inline(never)
        private func systemChip(_ text: String) -> AnyView {
            uiText(text, size: 10.5, weight: .medium, style: .secondary, monospacedDigit: true)
                .padding(horizontal: 7, vertical: 2.5)
                .erasedRoundedFill(primaryInk(0.065), radius: 5.5)
        }
    }

    @inline(never)
    private func ringSplitBody(
        number: String,
        unit: String,
        footer: String,
        segments: [ProgressBarSegment],
        centerText: String? = nil,
        centerIcon: String? = nil,
        ringSize: CGFloat = 46
    ) -> AnyView {
        tileBody(
            center: true,
            gap: 5.5,
            content: erasedHStack(alignment: .center, spacing: 5) {
                heroValue(number, unit: unit)
                Spacer(minLength: 2)
                TileRingGauge(
                    segments: segments,
                    centerText: centerText,
                    centerIcon: centerIcon,
                    size: ringSize,
                    lineWidth: 4.5
                )
            },
            footer: tileFooter(footer)
        )
    }

    @inline(never)
    private func arcGaugeBody(
        fraction: Double,
        tint: Color,
        number: String,
        unit: String,
        footer: String
    ) -> AnyView {
        tileBody(
            center: true,
            gap: 4,
            content: TileArcGauge(fraction: fraction, tint: tint, valueText: number, unitText: unit)
                .erasedFrame(height: 52),
            footer: tileFooter(footer)
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        )
    }

    @inline(never)
    private func chartBody(
        number: String, unit: String, footer: String, fraction: Double, tint: Color,
        trend: String? = nil, overlayTrend: String? = nil, overlayTint: Color = .red
    ) -> AnyView {
        tileBody(
            content: erasedVStack(alignment: .leading, spacing: 5.5) {
                heroValue(number, unit: unit)
                if let trend, let points = snapshot.recent[trend], !points.isEmpty {
                    let isPercent = MetricFormat.formatKind(for: trend) == .percent
                    let isBanded = trend == "temp.cpu" || trend == "swap.used"
                    let resolvedOverlay = overlayTrend.flatMap { snapshot.recent[$0] }
                        ?? (trend == "cpu.usage" ? snapshot.recent["cpu.system"] : nil)
                    tileSparkline(
                        key: trend, points: points,
                        overlayPoints: resolvedOverlay,
                        overlayTint: overlayTint,
                        percentage: isPercent,
                        banded: isBanded,
                        tint: tint
                    )
                } else {
                    tileMiniBar(fraction: fraction, tint: tint)
                }
            },
            footer: tileFooter(footer)
        )
    }

    // MARK: - Processor tiles

    @inline(never)
    private func processorTile(_ tile: Config.Panel.Tile, wide: Bool) -> AnyView {
        let v = snapshot.values
        let cpu = tile.id == "cpu"
        let style = tile.resolvedStyle
        let color: Color = cpu ? .blue : .purple
        let reading = ProcessorReading(tile: tile, values: v)
        let tint = TickerMeta.loadColor(percent: reading.fraction * 100, base: color)
        let meta = TickerMeta.card(tile.id)
        let secondary = tile.secondary?.key(tile.id)
        let badge = reading.secondaryText.map { ((tile.secondary == .mPercent && tile.primary != .loadM ? "M " : "") + $0, color) }
        var footer: [String] = []
        if tile.primary != .usage && tile.secondary != .usage, let usage = v[tile.id + ".usage"] {
            footer.append("\(Int(usage.rounded()))%")
        }
        let showFrequency = style == .combined && (!wide || !cpu) && tile.primary != .frequency && tile.secondary != .frequency && v[tile.id + ".freq"] != nil
        if showFrequency, let frequency = v[tile.id + ".freq"] {
            let prefix: String
            if !cpu { prefix = "" }
            else if v["cpu.freq.s"] != nil { prefix = "S " }
            else if v["cpu.freq.p"] != nil { prefix = "P " }
            else if v["cpu.freq.e"] != nil { prefix = "E " }
            else { prefix = "" }
            footer.append(prefix + compactFreq(frequency))
        }
        if wide || !showFrequency, let temp = v["temp." + tile.id] { footer.append("\(Int(temp.rounded()))°C") }
        if let power = v[tile.id + ".power"] { footer.append(MetricFormat.compactWatts(power / 1000)) }
        if wide, cpu, let l1 = v["cpu.load1"], let l5 = v["cpu.load5"], let l15 = v["cpu.load15"] {
            footer.append(L("平均负载") + " " + [l1, l5, l15].map { MetricFormat.decimal($0, digits: 2) }.joined(separator: " · "))
        } else if wide, !cpu, style != .matrix, style != .combined, let r = v["gpu.renderer"], let t = v["gpu.tiler"] {
            footer.append(L("渲染 %d%% · 分块 %d%%", Int(r.rounded()), Int(t.rounded())))
        }
        let footerText = footer.isEmpty ? "—" : footer.joined(separator: " · ")
        let userSplit = cpu && tile.primary == .usage
        func segments() -> [ProgressBarSegment] {
            if userSplit, let user = v["cpu.user"], let sys = v["cpu.system"] {
                return [ProgressBarSegment(fraction: sys / 100, color: .red),
                        ProgressBarSegment(fraction: user / 100, color: .blue)]
            }
            return [ProgressBarSegment(fraction: reading.fraction, color: tint)]
        }
        return tileCard(
            id: tile.id, icon: meta.icon, iconTint: color, title: meta.title, subtitle: tile.primary == .mPercent ? "M%" : nil,
            badge: badge, badgeHelp: secondary.map { MetricFormat.label($0).name },
            badgeMetric: secondary, metric: reading.key
        ) {
            switch style {
            case .ring:
                ringSplitBody(number: reading.number, unit: reading.unit, footer: footerText,
                              segments: segments(), centerIcon: meta.icon)
            case .gauge:
                arcGaugeBody(fraction: reading.fraction, tint: tint, number: reading.number, unit: reading.unit, footer: footerText)
            case .sparkline:
                chartBody(number: reading.number, unit: reading.unit, footer: footerText,
                          fraction: reading.fraction, tint: color, trend: reading.key)
            default:
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5) {
                        heroValue(reading.number, unit: reading.unit)
                        if style == .bar {
                            tileSegBar(segments: segments())
                        } else if cpu && !coreKeys.isEmpty && (style != .combined || wide) {
                            CoreGroups(keys: coreKeys, values: v, display: style == .matrix ? .matrix : .compact,
                                       mode: tile.primary, wide: wide, interactive: interactive, inspect: onInspectMetric)
                        } else if !cpu && (style == .matrix || (style == .combined && wide)) {
                            GPUPipelineMatrixView(rows: buildGPUPipelineRows(values: v, wide: wide),
                                                  wide: wide, interactive: interactive, onInspectMetric: onInspectMetric).equatable()
                        } else if style != .combined {
                            tileMiniBar(fraction: reading.fraction, tint: tint)
                        }
                        if style == .combined {
                            tileSparkline(key: reading.key, points: snapshot.recent[reading.key] ?? [],
                                          overlayPoints: userSplit ? snapshot.recent["cpu.system"] : nil,
                                          percentage: tile.primary.isPercent, tint: color)
                        }
                    }, footer: tileFooter(footerText)
                )
            }
        }
    }

    @inline(never)
    private func summaryTile(_ tile: Config.Panel.Tile, wide: Bool) -> AnyView {
        let meta = TickerMeta.card(tile.id)
        return tileCard(id: tile.id, icon: meta.icon, iconTint: meta.tint, title: meta.title) {
            if tile.id == "energy" {
                let energy = snapshot.energy
                heroValue(energy.map { MetricFormat.decimal($0.wattHours, digits: 2) } ?? "—", unit: energy == nil ? "" : "Wh")
                if let energy {
                    tileFooter(L("本次运行 · 已测 %@", L10n.duration(Int(energy.duration))))
                    tileFooter(L("平均功耗 %@", MetricFormat.compactWatts(energy.wattHours * 3600 / energy.duration)))
                } else { tileFooter(interactive ? L("等待整机功耗数据") : L("本次运行的整机耗电量")) }
            } else {
                let keys = tile.summaryKeys
                let columns = wide ? 2 : 1
                ForEach(0..<((keys.count + columns - 1) / columns), id: \.self) { index in
                    erasedHStack(spacing: 10) {
                        ForEach(0..<columns, id: \.self) { col in
                            let offset = index * columns + col
                            if offset < keys.count {
                                let key = keys[offset]
                                let label = key.contains(".mPct") ? MetricFormat.label(key).caption : MetricFormat.label(key).name
                                let cell = overviewPair(label, snapshot.values[key].map { ProcessorReading.display(key, $0) } ?? "—")
                                tileMetricLink(cell, metric: key, interactive: interactive && !MetricsStore.isStaticMetadataKey(key),
                                               inspect: onInspectMetric)
                            } else { Color.clear.frame(maxWidth: .infinity) }
                        }
                    }
                }
            }
        }
    }

    private func buildGPUPipelineRows(values v: [String: Double], wide: Bool) -> [GPUPipelineRowData] {
        var rows: [GPUPipelineRowData] = []
        rows.reserveCapacity(4)
        if let r = v["gpu.renderer"] {
            rows.append(GPUPipelineRowData(label: L("渲染"), metricKey: "gpu.renderer", fraction: r / 100, valueText: "\(Int(r.rounded()))%", tint: .purple))
        }
        if let t = v["gpu.tiler"] {
            rows.append(GPUPipelineRowData(label: L("分块"), metricKey: "gpu.tiler", fraction: t / 100, valueText: "\(Int(t.rounded()))%", tint: .indigo))
        }
        if let inUse = v["gpu.mem.inUse"], inUse > 0 {
            let alloc = max(v["gpu.mem.alloc"] ?? 0, inUse)
            let memTotal = max(v["mem.total"] ?? alloc, alloc, 1)
            let denom = alloc > inUse * 1.02 ? alloc : memTotal
            let val = wide && alloc > inUse * 1.02
                ? "\(MetricFormat.display("gpu.mem.inUse", inUse)) / \(MetricFormat.display("gpu.mem.alloc", alloc))"
                : MetricFormat.display("gpu.mem.inUse", inUse)
            rows.append(GPUPipelineRowData(label: L("显存"), metricKey: "gpu.mem.inUse", fraction: inUse / denom, valueText: val, tint: .pink))
        }
        if (wide || rows.count < 3), let ane = v["ane.power"] {
            let aneW = max(0, ane / 1000.0)
            // Show the ANE share of measured compute power.
            let computeW = v["power.total"] ?? (aneW + ((v["cpu.power"] ?? 0) + (v["gpu.power"] ?? 0)) / 1000)
            rows.append(GPUPipelineRowData(label: "ANE", metricKey: "ane.power", fraction: computeW > 0 ? aneW / computeW : 0, valueText: MetricFormat.compactWatts(aneW), tint: .mint))
        }
        return rows
    }

    // MARK: - 4. Memory Tile

    @inline(never)
    private func memoryTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let rawPct = v["mem.pct"]
        let pct = rawPct ?? 0
        let rawPressure = v["mem.pressure"]
        let pressureLevel = Int((rawPressure ?? 0).rounded())
        let pressureInfo = rawPressure.map(TickerMeta.pressureInfo)
        let alertTint: Color? = pressureLevel >= 4 ? .red : (pressureLevel >= 2 ? .orange : nil)
        let usedStr = v["mem.used"].map { MetricFormat.display("mem.used", $0) }
        let totalStr = v["mem.total"].map { MetricFormat.display("mem.total", $0) }
        let footer: String = {
            if let u = usedStr, let t = totalStr { return "\(u) / \(t)" }
            return usedStr ?? "—"
        }()
        let badge: (String, Color)? = {
            if style == .pressure {
                return usedStr != nil ? (footer, .secondary) : nil
            }
            return pressureInfo.map { info in
                if let pp = v["mem.pressurePct"] {
                    return ("\(info.label) \(Int(pp.rounded()))%", info.color)
                }
                return (info.label, info.color)
            }
        }()
        let total = v["mem.total"] ?? 0
        let hasBreakdown = style != .gauge && style != .pressure && total > 0
            && (v["mem.app"] != nil || v["mem.wired"] != nil || v["mem.compressed"] != nil)
        let segments: [ProgressBarSegment] = (style == .gauge || style == .pressure) ? [] : hasBreakdown
            ? [
                ProgressBarSegment(fraction: (v["mem.app"] ?? 0) / total, color: .teal),
                ProgressBarSegment(fraction: (v["mem.wired"] ?? 0) / total, color: .orange),
                ProgressBarSegment(fraction: (v["mem.compressed"] ?? 0) / total, color: .purple)
            ]
            : [ProgressBarSegment(fraction: pct / 100, color: TickerMeta.loadColor(percent: pct, base: .teal))]
        let numText = rawPct.map { "\(Int($0.rounded()))" } ?? "—"
        let unitText = rawPct != nil ? "%" : ""

        return tileCard(
            id: "memory",
            icon: "memorychip",
            iconTint: .teal,
            title: L("内存"),
            badge: badge,
            badgeMetric: style != .pressure && rawPressure != nil ? "mem.pressure" : nil,
            alertTint: alertTint,
            metric: style == .pressure ? "mem.pressure" : "mem.pct"
        ) {
            switch style {
            case .pressure:
                let pInfo = pressureInfo ?? (label: "—", color: Color.secondary)
                let bins = bucketMemoryPressure(snapshot.recent["mem.pressure"], current: rawPressure, end: snapshot.timestamp, count: wide ? 20 : 12)
                let compStr = v["mem.compressed"].map { MetricFormat.display("mem.compressed", $0) }
                let swapVal = v["swap.used"]
                let swapStr = swapVal.map { MetricFormat.display("swap.used", $0) }
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        erasedHStack(alignment: .firstTextBaseline, spacing: 6) {
                            uiDot(pInfo.color, size: 8)
                            uiText(pInfo.label, size: 19, weight: .bold, design: .rounded, lineLimit: 1)
                            if let pp = v["mem.pressurePct"] {
                                uiText("\(Int(pp.rounded()))%", size: 11, weight: .medium, style: .secondary, monospacedDigit: true)
                            }
                            Spacer(minLength: 2)
                            if wide && rawPct != nil {
                                uiText("\(numText)%", size: 12, weight: .semibold, design: .rounded, style: .secondary, monospacedDigit: true)
                            }
                        }
                        MemoryPressureStripCanvas(levels: bins)
                            .equatable()
                            .erasedFrame(height: 16)
                    },
                    footer: erasedHStack(spacing: 6) {
                        if let compStr {
                            tileFooter(L("压缩 %@", compStr))
                        }
                        Spacer(minLength: 4)
                        if let swapStr {
                            tileMetricLink(tileFooter(L("交换 %@", swapStr)), metric: "swap.used",
                                           interactive: interactive, inspect: onInspectMetric)
                        }
                    }
                )
            case .ring:
                if wide {
                    erasedHStack(alignment: .center, spacing: 10) {
                        erasedVStack(alignment: .leading, spacing: 5) {
                            heroValue(numText, unit: unitText)
                            tileFooter(footer)
                            if hasBreakdown {
                                FlowChipRow(spacing: 8) {
                                    legendItem(color: .teal, label: L("应用"), value: MetricFormat.display("mem.app", v["mem.app"] ?? 0))
                                    legendItem(color: .orange, label: L("固定"), value: MetricFormat.display("mem.wired", v["mem.wired"] ?? 0))
                                    legendItem(color: .purple, label: L("压缩"), value: MetricFormat.display("mem.compressed", v["mem.compressed"] ?? 0))
                                }
                            }
                        }
                        Spacer(minLength: 4)
                        TileRingGauge(segments: segments, centerIcon: "memorychip", size: 54)
                    }
                } else {
                    ringSplitBody(number: numText, unit: unitText, footer: footer, segments: segments, centerIcon: "memorychip")
                }
            case .gauge:
                arcGaugeBody(
                    fraction: pct / 100,
                    tint: TickerMeta.loadColor(percent: pct, base: .teal),
                    number: numText,
                    unit: unitText,
                    footer: footer
                )
            default:
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        heroValue(numText, unit: unitText)
                        if hasBreakdown {
                            tileSegBar(segments: segments)
                        } else {
                            tileMiniBar(fraction: pct / 100, tint: TickerMeta.loadColor(percent: pct, base: .teal))
                        }
                    },
                    footer: wide
                        ? erasedHStack(spacing: 6) {
                            tileFooter(footer)
                            Spacer(minLength: 4)
                            if let swap = v["swap.used"], swap > 1_000_000 {
                                tileFooter(L("交换空间") + " " + MetricFormat.display("swap.used", swap))
                            }
                        }
                        : tileFooter(footer)
                )
            }
        }
    }

    private func bucketMemoryPressure(_ points: [MetricPoint]?, current: Double?, end: Double, count: Int) -> [UInt8] {
        var bins = [UInt8](repeating: 0, count: count)
        if let points, !points.isEmpty {
            let start = end - 60.0
            let span = 60.0 / Double(count)
            for pt in points where pt.timestamp >= start && pt.timestamp <= end {
                let idx = min(count - 1, max(0, Int((pt.timestamp - start) / span)))
                let lvl = UInt8(min(4, max(0, Int(pt.value.rounded()))))
                if lvl > bins[idx] { bins[idx] = lvl }
            }
        }
        if let current, count > 0, bins[count - 1] == 0 {
            bins[count - 1] = UInt8(min(4, max(0, Int(current.rounded()))))
        }
        return bins
    }

    // MARK: - 5. Disk Tile

    @inline(never)
    private func diskTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let rawFree = v["disk.free"]
        let free = rawFree ?? 0
        let total = v["disk.total"] ?? 0
        let purgeable = v["disk.purgeable"] ?? 0
        let (freeNum, freeUnit) = rawFree != nil ? MetricFormat.parts("disk.free", free) : ("—", "")
        let badge: (String, Color)? = total > 0 ? (MetricFormat.display("disk.total", total), .secondary) : nil
        let usedFrac = total > 0 ? min(max((total - free) / total, 0), 1) : 0
        let purgeFrac = total > 0 && purgeable > 0 ? min(max(purgeable / total, 0), max(0, 1 - usedFrac)) : 0
        let tint = TickerMeta.diskUsageColor(fraction: usedFrac)
        let readRate = v["disk.read"] ?? 0
        let writeRate = v["disk.write"] ?? 0
        let readStr = formatCompactRate(readRate)
        let writeStr = formatCompactRate(writeRate)
        let footer = L("读 %@ · 写 %@", readStr, writeStr)
        let diskHelp: String? = {
            var lines: [String] = []
            if total > 0, let phys = v["disk.physicalFree"], purgeable >= 1_000_000_000 {
                lines.append(L("直接剩余 %@ · 可释放 %@", MetricFormat.display("disk.physicalFree", phys), MetricFormat.display("disk.purgeable", purgeable)))
            }
            if v["disk.smart.health"] != nil, let smart = StoragePowerProvider.latestSmartInfo {
                if smart.hasWarning { lines.append(L("SSD 存在 SMART 警告")) }
                lines.append(L("SSD 健康 %d%% · 写入 %@ · %d°C · 通电 %llu 小时",
                               smart.healthPercent, MetricFormat.display("disk.smart.tbw", smart.bytesWritten),
                               smart.temperatureC, smart.powerOnHours))
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }()
        let smartSummary: String? = {
            guard let h = v["disk.smart.health"] else { return nil }
            var parts = [v["disk.smart.warning"] == 1 ? L("SSD 存在 SMART 警告") : L("SSD %d%%", Int(h.rounded()))]
            if let tbw = v["disk.smart.tbw"], tbw > 0 {
                parts.append("TBW \(MetricFormat.display("disk.smart.tbw", tbw))")
            }
            if let t = v["disk.smart.temp"], t > 0 {
                parts.append("\(Int(t.rounded()))°C")
            }
            return parts.joined(separator: " · ")
        }()

        return tileCard(
            id: "disk",
            icon: "internaldrive",
            iconTint: .gray,
            title: style == .pulse ? L("磁盘 I/O") : L("可用空间"),
            badge: style == .pulse ? (rawFree != nil ? ("\(freeNum) \(freeUnit)", .secondary) : nil) : badge,
            metric: style == .pulse ? "disk.write" : "disk.free"
        ) {
            switch style {
            case .pulse:
                let binCount = wide ? 24 : 12
                let rBins = DiskPulseHeatmapCanvas.binRates(snapshot.recent["disk.read"], end: snapshot.timestamp, count: binCount)
                let wBins = DiskPulseHeatmapCanvas.binRates(snapshot.recent["disk.write"], end: snapshot.timestamp, count: binCount)
                let totalIO = readRate + writeRate
                let (ioNum, ioUnit) = totalIO < 1000 ? ("<1", "KB/s") : MetricFormat.parts("disk.read", totalIO)
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        heroValue(ioNum, unit: ioUnit)
                            .erasedHelp(diskHelp ?? "")
                        DiskPulseHeatmapCanvas(readBins: rBins, writeBins: wBins)
                            .equatable()
                            .erasedFrame(height: 22)
                            .erasedHelp(diskHelp ?? "")
                    },
                    footer: erasedVStack(alignment: .leading, spacing: 4) {
                        erasedHStack(spacing: 6) {
                            tileMetricLink(legendItem(color: .cyan, label: L("读"), value: readStr),
                                           metric: "disk.read", interactive: interactive, inspect: onInspectMetric)
                            Spacer(minLength: 4)
                            tileMetricLink(legendItem(color: .orange, label: L("写"), value: writeStr),
                                           metric: "disk.write", interactive: interactive, inspect: onInspectMetric)
                        }
                        if wide, let smartSummary {
                            tileMetricLink(tileFooter(smartSummary), metric: "disk.smart.temp", interactive: interactive, inspect: onInspectMetric)
                                .erasedHelp(diskHelp ?? "")
                        }
                    }
                )
            case .ring:
                let ringSegs = purgeFrac > 0.01
                    ? [
                        ProgressBarSegment(fraction: usedFrac, color: tint),
                        ProgressBarSegment(fraction: purgeFrac, color: .secondary.opacity(0.32)),
                    ]
                    : [ProgressBarSegment(fraction: usedFrac, color: tint)]
                if wide {
                    erasedVStack(alignment: .leading, spacing: 6) {
                        erasedHStack(alignment: .center, spacing: 10) {
                            erasedVStack(alignment: .leading, spacing: 5) {
                                heroValue(freeNum, unit: freeUnit)
                                    .erasedHelp(diskHelp ?? "")
                                if let phys = v["disk.physicalFree"], purgeable >= 1_000_000_000 {
                                    FlowChipRow(spacing: 8) {
                                        legendItem(color: tint, label: L("直接剩余"), value: MetricFormat.display("disk.physicalFree", phys))
                                        legendItem(color: .secondary.opacity(0.55), label: L("可释放"), value: MetricFormat.display("disk.purgeable", purgeable))
                                    }
                                }
                                tileFooter(footer)
                                if let smartSummary {
                                    tileMetricLink(tileFooter(smartSummary), metric: "disk.smart.temp", interactive: interactive, inspect: onInspectMetric)
                                        .erasedHelp(diskHelp ?? "")
                                }
                            }
                            Spacer(minLength: 4)
                            TileRingGauge(
                                segments: ringSegs,
                                centerText: total > 0 ? "\(Int((usedFrac * 100).rounded()))%" : nil,
                                size: 54
                            )
                        }
                        mountedVolumeChips()
                    }
                } else {
                    ringSplitBody(
                        number: freeNum,
                        unit: freeUnit,
                        footer: footer,
                        segments: ringSegs,
                        centerText: total > 0 ? "\(Int((usedFrac * 100).rounded()))%" : nil
                    )
                }
            case .gauge:
                arcGaugeBody(fraction: usedFrac, tint: tint, number: freeNum, unit: freeUnit, footer: footer)
            default:
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        heroValue(freeNum, unit: freeUnit)
                            .erasedHelp(diskHelp ?? "")
                        if purgeFrac > 0.01 {
                            tileSegBar(segments: [
                                ProgressBarSegment(fraction: usedFrac, color: tint),
                                ProgressBarSegment(fraction: purgeFrac, color: .secondary.opacity(0.32)),
                            ])
                            .erasedHelp(diskHelp ?? "")
                        } else {
                            tileMiniBar(fraction: usedFrac, tint: tint)
                        }
                    },
                    footer: erasedVStack(alignment: .leading, spacing: 5.5) {
                        if wide, let smartSummary {
                            erasedHStack(spacing: 6) {
                                tileFooter(footer)
                                Spacer(minLength: 4)
                                tileMetricLink(tileFooter(smartSummary), metric: "disk.smart.temp", interactive: interactive, inspect: onInspectMetric)
                                    .erasedHelp(diskHelp ?? "")
                            }
                        } else if wide, purgeable >= 1_000_000_000 {
                            erasedHStack(spacing: 6) {
                                tileFooter(footer)
                                Spacer(minLength: 4)
                                tileFooter(L("可释放 %@", MetricFormat.display("disk.purgeable", purgeable)))
                            }
                        } else {
                            tileFooter(footer)
                        }
                        if wide { mountedVolumeChips() }
                    }
                )
            }
        }
    }

    @inline(never)
    private func mountedVolumeChips() -> AnyView {
        guard !mountedVolumes.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(FlowChipRow(spacing: 6) {
            ForEach(mountedVolumes.prefix(3)) { vol in
                let volColor = TickerMeta.diskUsageColor(fraction: vol.usedFraction)
                let pill = erasedHStack(spacing: 4) {
                    uiDot(volColor, size: 5)
                    uiText("\(vol.name) \(MetricFormat.display("disk.free", vol.available))", size: 9.5, weight: .medium, style: .secondary, monospacedDigit: true, lineLimit: 1)
                }
                .padding(horizontal: 6, vertical: 2)
                .erasedCapsuleSurface(fill: primaryInk(0.055))
                if interactive {
                    _erasedPlainButton(label: pill) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: vol.path))
                    }
                    .erasedHelp(L("在访达中打开 %@", vol.name))
                } else {
                    pill
                }
            }
        })
    }

    private func formatCompactRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1000 { return "<1 KB/s" }
        return MetricFormat.display("disk.read", bytesPerSec)
    }

    // MARK: - 6. Network Tile

    @inline(never)
    private func networkTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let down = v["net.down"] ?? 0
        let up = v["net.up"] ?? 0
        let (downNum, downUnit) = MetricFormat.parts("net.down", down)
        let customBadge: AnyView? = activeNetwork.map { net in
            let prefix = net.vpnActive ? "VPN · \(net.interface)" : net.interface
            let label = (wide && !net.ip.isEmpty) ? "\(prefix) · \(net.ip)" : prefix
            return AnyView(NetworkCopyBadge(
                label: label,
                ip: net.ip,
                tint: net.vpnActive ? .blue : .cyan,
                timestamp: snapshot.timestamp,
                interactive: interactive
            ))
        }
        let upDisplay = MetricFormat.display("net.up", up)
        let upText = L("上传 %@", upDisplay)
        let totalRate = max(down + up, 1)
        return tileCard(
            id: "network",
            icon: "network",
            iconTint: .cyan,
            title: L("网络"),
            customBadge: customBadge,
            metric: "net.down"
        ) {
            tileBody(
                content: erasedVStack(alignment: .leading, spacing: 5.5) {
                    if wide {
                        erasedHStack(alignment: .firstTextBaseline, spacing: 6) {
                            heroValue(downNum, unit: downUnit)
                            Spacer(minLength: 4)
                            let upPill = erasedHStack(spacing: 3) {
                                uiIcon("arrow.up", size: 9.5, weight: .bold, color: .blue)
                                uiText(upDisplay, size: 12, weight: .semibold, design: .rounded, color: primaryInk(0.85), monospacedDigit: true)
                            }
                            tileMetricLink(upPill, metric: "net.up", interactive: interactive, inspect: onInspectMetric)
                        }
                    } else {
                        heroValue(downNum, unit: downUnit)
                    }
                    if style == .duplex {
                        DuplexWaveformCanvas(
                            down: snapshot.recent["net.down"],
                            up: snapshot.recent["net.up"],
                            end: snapshot.timestamp
                        )
                            .equatable()
                            .erasedFrame(height: 24)
                            .overlay {
                                if interactive {
                                    OverviewPlotCursor(key: "net.down", points: snapshot.recent["net.down"] ?? [],
                                                       end: snapshot.timestamp, lower: snapshot.recent["net.up"] ?? [])
                                }
                            }
                    } else if style == .sparkline, let downPts = snapshot.recent["net.down"], !downPts.isEmpty {
                        tileSparkline(
                            key: "net.down", points: downPts,
                            overlayPoints: snapshot.recent["net.up"],
                            overlayTint: .blue,
                            percentage: false,
                            tint: .cyan
                        )
                    } else {
                        tileSegBar(segments: [
                            ProgressBarSegment(fraction: down > 100 ? down / totalRate : 0, color: .cyan),
                            ProgressBarSegment(fraction: up > 100 ? up / totalRate : 0, color: .blue)
                        ])
                    }
                },
                footer: {
                    let wifiLine: String? = {
                        if let activeNetwork { return activeNetwork.wifi?.compactSummary }
                        if let rate = v["wifi.rate"], let rssi = v["wifi.rssi"] {
                            return "Wi-Fi · \(Int(rate.rounded())) Mbps · \(Int(rssi.rounded())) dBm"
                        }
                        return nil
                    }()
                    if wide {
                        return erasedVStack(alignment: .leading, spacing: 3.5) {
                            if let sessDown = v["net.sessionDown"], let sessUp = v["net.sessionUp"] {
                                erasedHStack(spacing: 6) {
                                    tileMetricLink(tileFooter("Σ ↓\(MetricFormat.display("net.sessionDown", sessDown))"), metric: "net.sessionDown", interactive: interactive, inspect: onInspectMetric)
                                    Spacer(minLength: 4)
                                    tileMetricLink(tileFooter("Σ ↑\(MetricFormat.display("net.sessionUp", sessUp))"), metric: "net.sessionUp", interactive: interactive, inspect: onInspectMetric)
                                }
                            }
                            if let wifiLine {
                                tileMetricLink(tileFooter(wifiLine), metric: "wifi.rssi", interactive: interactive, inspect: onInspectMetric)
                            }
                        }
                    }
                    return tileMetricLink(tileFooter(upText), metric: "net.up", interactive: interactive, inspect: onInspectMetric)
                        .erasedHelp(wifiLine ?? "")
                }()
            )
        }
    }

    // MARK: - 7. Thermal Tile

    @inline(never)
    private func thermalTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let cpuT = v["temp.cpu"]
        let state = Int((v["thermal.state"] ?? 0).rounded())
        let stateLabel = MetricFormat.display("thermal.state", Double(state))
        let stateColor: Color = state == 0 ? .green : (state == 1 ? .orange : .red)
        let alertTint: Color? = state >= 2 ? .red : (state == 1 ? .orange : nil)
        let fraction = cpuT.map { min(max(($0 - 30) / 70, 0.05), 1.0) } ?? 0
        let tint = cpuT.map(TickerMeta.temperatureColor) ?? .green
        let tempNum = cpuT.map { "\(Int($0.rounded()))" } ?? "—"

        let footer: String = {
            guard style != .matrix else { return "" }
            var parts: [String] = []
            parts.reserveCapacity(3)
            if let gpuT = v["temp.gpu"] { parts.append("GPU \(Int(gpuT.rounded()))°C") }
            if let socT = v["temp.soc"] { parts.append("SoC \(Int(socT.rounded()))°C") }
            if wide, let aneT = v["temp.ane"] { parts.append("ANE \(Int(aneT.rounded()))°C") }
            return parts.isEmpty ? ChipProfile.current.shortBrand : parts.joined(separator: " · ")
        }()

        return tileCard(
            id: "thermal",
            icon: "thermometer.medium",
            iconTint: tint,
            title: L("温度"),
            badge: (stateLabel, stateColor),
            alertTint: alertTint,
            metric: "temp.cpu"
        ) {
            switch style {
            case .matrix:
                let zones = buildThermalZones(values: v, wide: wide)
                let hottest = zones.max(by: { $0.temp < $1.temp })?.metricKey
                if zones.isEmpty {
                    tileFooter("—")
                } else {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        ThermalZoneMatrixView(
                            zones: zones,
                            hottestKey: hottest,
                            interactive: interactive,
                            onInspectMetric: onInspectMetric
                        )
                        .equatable()
                        Spacer(minLength: 0)
                    }
                }
            case .sparkline:
                chartBody(number: cpuT != nil ? "\(tempNum)°C" : "—", unit: "", footer: footer,
                          fraction: fraction, tint: tint, trend: "temp.cpu")
            case .gauge:
                arcGaugeBody(fraction: fraction, tint: tint, number: tempNum, unit: cpuT != nil ? "°C" : "", footer: footer)
            case .ring:
                ringSplitBody(
                    number: tempNum,
                    unit: cpuT != nil ? "°C" : "",
                    footer: footer,
                    segments: [ProgressBarSegment(fraction: fraction, color: tint)],
                    centerIcon: "thermometer.medium"
                )
            default:
                chartBody(number: cpuT != nil ? "\(tempNum)°C" : "—", unit: "", footer: footer,
                          fraction: fraction, tint: tint)
            }
        }
    }

    private func buildThermalZones(values v: [String: Double], wide: Bool) -> [ThermalZoneEntry] {
        var zones: [ThermalZoneEntry] = []
        zones.reserveCapacity(5)
        if let t = v["temp.cpu"] { zones.append(ThermalZoneEntry(label: "CPU", metricKey: "temp.cpu", temp: t)) }
        if let t = v["temp.gpu"] { zones.append(ThermalZoneEntry(label: "GPU", metricKey: "temp.gpu", temp: t)) }
        if let t = v["temp.soc"] { zones.append(ThermalZoneEntry(label: "SoC", metricKey: "temp.soc", temp: t)) }
        if let t = v["temp.ane"] { zones.append(ThermalZoneEntry(label: "ANE", metricKey: "temp.ane", temp: t)) }
        if wide, let t = v["battery.temp"] { zones.append(ThermalZoneEntry(label: L("电池"), metricKey: "battery.temp", temp: t)) }
        return zones
    }

    // MARK: - 8. Signature Power Telemetry Tile (Adapter Input / System Load / Compute / Other)

    @inline(never)
    private func powerTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let sysW = v["battery.systemLoad"]
        let inputW = v["battery.inputPower"]
        let inputV = v["battery.inputVoltage"]
        let inputA = v["battery.inputCurrent"]
        let adapterW = v["battery.adapter"]
        let batW = v["battery.watt"]

        let cpuW = max(0, (v["cpu.power"] ?? 0) / 1000.0)
        let gpuW = max(0, (v["gpu.power"] ?? 0) / 1000.0)
        let aneW = max(0, (v["ane.power"] ?? 0) / 1000.0)
        let dramW = max(0, (v["dram.power"] ?? 0) / 1000.0)
        let computeW = max(0, v["power.total"] ?? (cpuW + gpuW + aneW))
        let otherW = powerRemainder(v)
        let primaryW = sysW ?? computeW
        let denom = max(primaryW, computeW, 0.1)

        let batState = Int((v["battery.state"] ?? 0).rounded())
        let hasExternal = (inputW ?? 0) > 0.5 || batState > 0
        let powerTime = snapshot.powerSampleTime.isFinite ? snapshot.powerSampleTime : snapshot.timestamp
        let flowState = PowerFlowHysteresis.shared.resolve(
            sampleTime: powerTime,
            cadence: snapshot.samplingCadence,
            hasExternal: hasExternal,
            batteryWatts: batW,
            live: interactive
        )
        let isDeficit = flowState.deficit
        let isCharging = flowState.charging

        let inputDetail: String? = {
            if wide, let iv = inputV, let ia = inputA, iv > 1, ia > 0.05 {
                return "\(MetricFormat.decimal(iv, digits: 1))V · \(MetricFormat.decimal(ia, digits: 2))A"
            }
            return nil
        }()
        let badge: (String, Color) = {
            if isDeficit && !wide { return (L("供电不足"), .orange) }
            if let inputDetail { return (inputDetail, .green) }
            if style == .flow, !wide, let adp = adapterW, adp > 0, hasExternal {
                return (L("适配器 %@", MetricFormat.display("battery.adapter", adp)), .green)
            }
            if let inp = inputW, inp > 0.5 {
                return (L("输入 %@", MetricFormat.compactWatts(inp)), .green)
            }
            if let adp = adapterW, adp > 0, batState > 0 {
                return (L("适配器 %@", MetricFormat.display("battery.adapter", adp)), .blue)
            }
            return sysW != nil ? (L("整机功耗"), .yellow) : (L("计算功耗"), .orange)
        }()

        let chargeReason = BatteryChargeReason(rawValue: Int((v["battery.chargeReason"] ?? 0).rounded())) ?? .normal
        let adapterPDHelp: String? = {
            guard hasExternal, let pd = StoragePowerProvider.latestAdapterPDInfo else { return nil }
            var lines: [String] = []
            let kind = pd.isWireless ? L("无线充电") : (pd.description.isEmpty ? "USB-PD" : pd.description.uppercased())
            if let nv = pd.negotiatedVoltageV, let na = pd.negotiatedCurrentA {
                lines.append("\(kind) · \(MetricFormat.decimal(nv, digits: 1))V · \(MetricFormat.decimal(na, digits: 2))A")
            } else if pd.watts > 0 {
                lines.append("\(kind) · \(Int(pd.watts.rounded()))W")
            }
            if let pdo = pd.pdoSummary {
                lines.append(L("支持档位：%@", pdo))
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }()
        let subtitle: String? = {
            guard wide else { return nil }
            if let adp = adapterW, adp > 0, batState > 0 {
                return L("适配器 %@", MetricFormat.display("battery.adapter", adp))
            }
            return nil
        }()

        let segments = style == .flow ? [] : [
            ProgressBarSegment(fraction: cpuW / denom, color: .blue),
            ProgressBarSegment(fraction: gpuW / denom, color: .purple),
            ProgressBarSegment(fraction: aneW / denom, color: .mint),
            ProgressBarSegment(fraction: sysW == nil ? 0 : dramW / denom, color: .orange),
            ProgressBarSegment(fraction: (otherW ?? 0) > 0.05 ? (otherW ?? 0) / denom : 0, color: .secondary.opacity(0.65)),
        ]
        let (primaryNum, primaryUnit) = style == .flow ? ("", "") : MetricFormat.wattParts(primaryW)
        let halfFooter = wide ? "" : otherW.map { L("计算 %@ · 其他 %@", MetricFormat.compactWatts(computeW), MetricFormat.compactWatts($0)) }
            ?? "CPU \(MetricFormat.compactWatts(cpuW)) · GPU \(MetricFormat.compactWatts(gpuW))"

        return tileCard(
            id: "power",
            icon: "bolt.fill",
            iconTint: .yellow,
            title: L("功耗"),
            subtitle: subtitle,
            badge: badge,
            badgeMetric: inputW != nil ? "battery.inputPower" : nil,
            alertTint: isDeficit ? .orange : nil,
            metric: sysW != nil ? "battery.systemLoad" : "power.total"
        ) {
            if style == .flow {
                let diagram = AnyView(PowerFlowDiagram(
                    wide: wide,
                    adapterWatts: adapterW,
                    inputWatts: inputW,
                    systemWatts: sysW,
                    computeWatts: computeW,
                    cpuWatts: cpuW,
                    gpuWatts: gpuW,
                    aneWatts: v["ane.power"] != nil ? aneW : nil,
                    dramWatts: v["dram.power"] != nil ? dramW : nil,
                    batteryWatts: batW,
                    batteryState: batState,
                    chargeReason: chargeReason,
                    adapterPDHelp: adapterPDHelp,
                    isDeficit: isDeficit,
                    isCharging: isCharging,
                    interactive: interactive,
                    onInspectMetric: onInspectMetric
                ).equatable())
                if wide {
                    diagram
                } else {
                    tileBody(
                        center: true,
                        gap: 5.5,
                        content: diagram,
                        footer: tileFooter(halfFooter)
                    )
                }
            } else if style == .sparkline {
                let primaryKey = sysW != nil ? "battery.systemLoad" : "power.total"
                let mainPts = snapshot.recent[primaryKey] ?? []
                let overlayPts = sysW != nil ? snapshot.recent["power.total"] : nil
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        erasedHStack(alignment: .firstTextBaseline, spacing: 6) {
                            heroValue(primaryNum, unit: primaryUnit)
                            if wide {
                                Spacer(minLength: 4)
                                uiText(sysW != nil ? L("整机功耗") : L("计算功耗"), size: 10, style: .tertiary, lineLimit: 1)
                            }
                        }
                        if !mainPts.isEmpty {
                            tileSparkline(
                                key: primaryKey, points: mainPts,
                                overlayPoints: overlayPts,
                                overlayTint: .blue,
                                percentage: false,
                                tint: isDeficit ? .orange : .yellow
                            )
                        } else {
                            tileSegBar(segments: segments)
                        }
                    },
                    footer: wide
                        ? powerLegendRow(
                            cpuW: cpuW,
                            gpuW: gpuW,
                            aneW: v["ane.power"] != nil ? aneW : nil,
                            dramW: v["dram.power"] != nil ? dramW : nil,
                            otherW: otherW
                        )
                        : tileFooter(halfFooter)
                )
            } else if wide {
                erasedVStack(alignment: .leading, spacing: 8) {
                    erasedHStack(alignment: .center, spacing: 8) {
                        if style == .ring {
                            TileRingGauge(segments: segments, centerText: MetricFormat.compactWatts(primaryW), size: 48, lineWidth: 5)
                        }
                        erasedVStack(alignment: .leading, spacing: 2) {
                            heroValue(primaryNum, unit: primaryUnit)
                            uiText(sysW != nil ? L("整机功耗") : L("计算功耗"), size: 10, style: .tertiary, lineLimit: 1)
                        }
                        Spacer(minLength: 4)
                        FlowChipRow(spacing: 9) {
                            if let inp = inputW, inp > 0.5 {
                                powerStatPill(label: L("适配器输入"), value: MetricFormat.compactWatts(inp), tint: .green)
                            }
                            if sysW != nil {
                                powerStatPill(label: L("计算功耗"), value: MetricFormat.compactWatts(computeW), tint: .blue)
                            }
                            if let otherW {
                                powerStatPill(label: L("其他功耗"), value: MetricFormat.compactWatts(otherW), tint: .secondary)
                            } else if let batW, abs(batW) > 0.3 {
                                let sign = batW > 0 ? "+" : "−"
                                powerStatPill(label: L("电池功率"), value: sign + MetricFormat.compactWatts(abs(batW)), tint: batW > 0 ? .green : .orange)
                            }
                        }
                    }
                    if style == .bar { SegmentedProgressBar(segments: segments, height: 6) }
                    powerLegendRow(
                        cpuW: cpuW,
                        gpuW: gpuW,
                        aneW: v["ane.power"] != nil ? aneW : nil,
                        dramW: v["dram.power"] != nil ? dramW : nil,
                        otherW: otherW
                    )
                }
            } else if style == .ring {
                ringSplitBody(number: primaryNum, unit: primaryUnit, footer: halfFooter, segments: segments, centerIcon: "bolt.fill")
            } else {
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        heroValue(primaryNum, unit: primaryUnit)
                        tileSegBar(segments: segments)
                    },
                    footer: tileFooter(halfFooter)
                )
            }
        }
    }

    @inline(never)
    private func powerLegendRow(
        cpuW: Double,
        gpuW: Double,
        aneW: Double?,
        dramW: Double?,
        otherW: Double?
    ) -> AnyView {
        var entries: [(color: Color, label: String, watts: Double, metric: String)] = []
        if snapshot.values["cpu.power"] != nil { entries.append((.blue, "CPU", cpuW, "cpu.power")) }
        if snapshot.values["gpu.power"] != nil { entries.append((.purple, "GPU", gpuW, "gpu.power")) }
        if let aneW { entries.append((.mint, "ANE", aneW, "ane.power")) }
        if let dramW { entries.append((.orange, "DRAM", dramW, "dram.power")) }
        if let otherW { entries.append((.secondary.opacity(0.65), L("其他（估算）"), otherW, "battery.systemLoad")) }

        return AnyView(FlowChipRow(spacing: 7) {
            ForEach(entries.indices, id: \.self) { idx in
                let item = entries[idx]
                tileMetricLink(
                    legendItem(
                        color: item.color,
                        label: item.label,
                        value: MetricFormat.compactWatts(item.watts),
                        dimmed: item.watts < 0.05
                    ),
                    metric: item.metric,
                    interactive: interactive,
                    inspect: onInspectMetric
                )
            }
        })
    }

    @inline(never)
    private func powerStatPill(label: String, value: String, tint: Color) -> AnyView {
        erasedVStack(alignment: .trailing, spacing: 1.5) {
            uiText(label, size: 9.5, style: .tertiary, lineLimit: 1, minScale: 0.8)
            uiText(value, size: 12, weight: .semibold, design: .rounded, color: tint == .secondary ? primaryInk(0.85) : tint, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
        }
    }

    // MARK: - 9. Battery Tile (Wide with Device Rings / Half Ring or Bar)

    @inline(never)
    private func batteryTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let rawPct = v["battery.pct"]
        let pct = rawPct ?? 0
        let state = Int((v["battery.state"] ?? 0).rounded())
        let cycles = wide ? v["battery.cycles"].map { L("循环 %d 次", Int($0.rounded())) } : nil
        let healthBadge: (String, Color)? = v["battery.health"].map { h in
            (L("健康 %d%%", Int(h.rounded())), h >= 80 ? .green : .orange)
        }
        let tint = TickerMeta.batteryColor(percent: pct)
        let alertTint: Color? = (rawPct != nil && state == 0 && pct <= 20) ? (pct <= 10 ? .red : .orange) : nil
        let power: (text: String, metric: String)? = {
            if let watt = v["battery.watt"], abs(watt) > 0.3 {
                let sign = watt > 0 ? "+" : "−"
                return (sign + MetricFormat.compactWatts(abs(watt)), "battery.watt")
            }
            if let input = v["battery.inputPower"], input > 0.5 {
                return (MetricFormat.compactWatts(input), "battery.inputPower")
            }
            return nil
        }()
        let chargeReason = BatteryChargeReason(rawValue: Int((v["battery.chargeReason"] ?? 0).rounded())) ?? .normal
        let shortState: String = {
            if state == 2, let label = chargeReason.shortLabel { return label }
            if state == 1, chargeReason == .slowCharger { return L("慢速充电") }
            if state == 2 && pct >= 99 { return L("已充满") }
            return TickerMeta.batteryStateInfo(state).label
        }()
        let statusText: String = {
            var base: String
            if state == 2 && (pct >= 99 || chargeReason == .optimizedHold || chargeReason == .fullMaintain) {
                base = shortState
            } else if let mins = v["battery.time"], mins > 0 {
                let dur = L10n.duration(Int(mins.rounded()) * 60)
                base = state == 1 ? L("%@ · 约 %@ 充满", shortState, dur) : L("%@ · 约可用 %@", shortState, dur)
            } else {
                base = shortState
            }
            if wide, let bt = v["battery.temp"], bt > 0 {
                base += " · \(Int(bt.rounded()))°C"
            }
            if wide, let bv = v["battery.voltage"], bv > 0 {
                base += " · \(MetricFormat.decimal(bv, digits: 2))V"
            }
            return base
        }()
        let pctText = rawPct.map { "\(Int($0.rounded()))" } ?? "—"
        let halfFooter = wide ? "" : power.map { "\(shortState) · \($0.text)" } ?? statusText

        func inlineChargeHeader() -> AnyView {
            erasedHStack(alignment: .firstTextBaseline, spacing: 7) {
                heroValue(rawPct != nil ? "\(pctText)%" : "—", color: .primary)
                if let power {
                    let pill = erasedHStack(spacing: 2) {
                        uiIcon("bolt.fill", size: 10.5, color: state > 0 ? .green : .secondary)
                        uiText(power.text, size: 12.5, weight: .semibold, style: .secondary, monospacedDigit: true)
                    }
                    tileMetricLink(pill, metric: power.metric, interactive: interactive, inspect: onInspectMetric)
                }
            }
        }

        return tileCard(
            id: "battery",
            icon: state == 1 ? "battery.100percent.bolt" : "battery.75percent",
            iconTint: tint,
            title: L("电池"),
            subtitle: cycles,
            badge: healthBadge,
            badgeMetric: healthBadge != nil ? "battery.health" : nil,
            alertTint: alertTint,
            metric: "battery.pct"
        ) {
            if style == .sparkline {
                if wide {
                    erasedVStack(alignment: .leading, spacing: 7) {
                        erasedHStack(alignment: .firstTextBaseline, spacing: 7) {
                            inlineChargeHeader().erasedFixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
                            tileFooter(statusText)
                        }
                        if let pts = snapshot.recent["battery.pct"], !pts.isEmpty {
                            tileSparkline(key: "battery.pct", points: pts, percentage: true, tint: tint)
                        } else {
                            tileMiniBar(fraction: pct / 100, tint: tint)
                        }
                    }
                } else {
                    chartBody(number: pctText, unit: rawPct != nil ? "%" : "", footer: halfFooter,
                              fraction: pct / 100, tint: tint, trend: "battery.pct")
                }
            } else if wide {
                let charge = inlineChargeHeader()
                if style == .bar {
                    erasedVStack(alignment: .leading, spacing: 7) {
                        erasedHStack(alignment: .firstTextBaseline, spacing: 7) {
                            charge.erasedFixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
                            tileFooter(statusText)
                        }
                        MiniProgressBar(fraction: pct / 100, tint: tint, height: 6)
                    }
                } else {
                    erasedHStack(alignment: .center, spacing: 10) {
                        erasedVStack(alignment: .leading, spacing: 4) {
                            charge
                            tileFooter(statusText)
                            if let sleepText = TimelineTracker.shared.latestSleepDrain?.summaryText {
                                tileFooter(sleepText)
                            }
                        }
                        Spacer(minLength: 4)
                        erasedHStack(spacing: 8) {
                            batteryRingBadge(percent: pct, icon: "laptopcomputer", tint: tint)
                                .erasedHelp(L("本机电池 %d%%", Int(pct.rounded())))
                            if !hasDedicatedBluetoothTile {
                                ForEach(bluetoothDevices.prefix(2)) { dev in
                                    let devPct = Double(dev.minPercent)
                                    batteryRingBadge(
                                        percent: devPct,
                                        icon: dev.icon,
                                        tint: TickerMeta.batteryColor(percent: devPct)
                                    )
                                    .erasedHelp("\(dev.name) \(dev.minPercent)%")
                                }
                            }
                        }
                    }
                }
            } else if style == .ring {
                ringSplitBody(
                    number: pctText,
                    unit: rawPct != nil ? "%" : "",
                    footer: halfFooter,
                    segments: [ProgressBarSegment(fraction: pct / 100, color: tint)],
                    centerIcon: state == 1 ? "bolt.fill" : "laptopcomputer"
                )
            } else {
                tileBody(
                    content: erasedVStack(alignment: .leading, spacing: 5.5) {
                        heroValue(pctText, unit: rawPct != nil ? "%" : "")
                        tileMiniBar(fraction: pct / 100, tint: tint)
                    },
                    footer: tileFooter(halfFooter)
                )
            }
        }
    }

    // MARK: - 11. Fan Tile

    @inline(never)
    private func fanTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let rawRpm = v["fan.rpm"]
        let rpm = rawRpm ?? 0
        let minR = v["fan.min"] ?? 0
        let maxR = v["fan.max"] ?? 6000
        let frac = maxR > minR ? min(max((rpm - minR) / (maxR - minR), 0), 1) : 0
        let fanCount = Int((v["fan.count"] ?? 1).rounded())
        let slots = min(max(fanCount, 0), FanMetricKeys.maxFans)
        let primaryManual = (v["fan.manual"] ?? 0) > 0.5
        let anyManual = primaryManual || (v["fan.anyManual"] ?? 0) > 0.5
        let targetBadge: (String, Color)? = {
            if primaryManual {
                if let tgt = v["fan.target"] {
                    return (L("手动 · %d", Int(tgt.rounded())), .orange)
                }
                return (L("手动"), .orange)
            }
            if anyManual {
                for idx in 0..<slots {
                    let keys = FanMetricKeys.slots[idx]
                    if (v[keys.manual] ?? 0) > 0.5 {
                        if let tgt = v[keys.target] {
                            return (L("手动 · %d", Int(tgt.rounded())), .orange)
                        }
                        return (L("手动"), .orange)
                    }
                }
                return (L("手动"), .orange)
            }
            return v["fan.target"].map { tgt in
                let diff = tgt - rpm
                let arrow = abs(diff) >= 100 ? (diff > 0 ? " ↑" : " ↓") : ""
                return (L("目标 %d", Int(tgt.rounded())) + arrow, .mint)
            }
        }()
        let stopped = rawRpm != nil && rpm < 1
        let multiFanFooter: String? = {
            guard fanCount > 1 else { return nil }
            let parts: [String] = (0..<slots).compactMap { idx in
                guard let val = v[FanMetricKeys.slots[idx].rpm] else { return nil }
                return val < 1 ? "F\(idx + 1) \(L("停转"))" : "F\(idx + 1) \(Int(val.rounded()))"
            }
            return parts.count > 1 ? parts.joined(separator: " · ") : nil
        }()
        let footer = multiFanFooter ?? (wide
            ? L("范围 %d–%d RPM", Int(minR.rounded()), Int(maxR.rounded()))
            : (stopped ? L("静音停转 · 最高 %d", Int(maxR.rounded())) : L("%d%% · 最高 %d RPM", Int((frac * 100).rounded()), Int(maxR.rounded()))))
        let rpmNum = rawRpm == nil ? "—" : (stopped ? L("停转") : "\(Int(rpm.rounded()))")
        let rpmUnit = (rawRpm != nil && !stopped) ? "RPM" : ""
        return tileCard(
            id: "fan",
            icon: "fan",
            iconTint: .mint,
            title: L("风扇"),
            badge: targetBadge,
            metric: "fan.rpm"
        ) {
            let gaugeFrac = max(frac, rpm > 0 ? 0.06 : 0)
            switch style {
            case .sparkline:
                if fanCount > 1, snapshot.recent["fan.0.rpm"]?.isEmpty == false {
                    chartBody(number: rpmNum, unit: rpmUnit, footer: footer, fraction: frac, tint: .mint,
                              trend: "fan.0.rpm", overlayTrend: "fan.1.rpm", overlayTint: HistoryPlot.subSeriesColor(index: 1))
                } else {
                    chartBody(number: rpmNum, unit: rpmUnit, footer: footer, fraction: frac, tint: .mint, trend: "fan.rpm")
                }
            case .gauge:
                if wide {
                    erasedHStack(alignment: .center, spacing: 10) {
                        erasedVStack(alignment: .leading, spacing: 5) {
                            heroValue(rpmNum, unit: rpmUnit)
                            tileFooter(stopped ? L("静音停转 · 最高 %d", Int(maxR.rounded())) : "\(Int((frac * 100).rounded()))% · \(footer)")
                        }
                        Spacer(minLength: 4)
                        TileArcGauge(fraction: gaugeFrac, tint: .mint, valueText: "\(Int((frac * 100).rounded()))", unitText: "%")
                            .erasedFrame(width: 96, height: 52)
                    }
                } else {
                    arcGaugeBody(fraction: gaugeFrac, tint: .mint, number: rpmNum, unit: rpmUnit, footer: footer)
                }
            case .ring:
                if wide {
                    erasedHStack(alignment: .center, spacing: 10) {
                        erasedVStack(alignment: .leading, spacing: 5) {
                            heroValue(rpmNum, unit: rpmUnit)
                            tileFooter(stopped ? L("静音停转 · 最高 %d", Int(maxR.rounded())) : "\(Int((frac * 100).rounded()))% · \(footer)")
                        }
                        Spacer(minLength: 4)
                        TileRingGauge(segments: [ProgressBarSegment(fraction: gaugeFrac, color: .mint)], centerIcon: "fan", size: 52)
                    }
                } else {
                    ringSplitBody(
                        number: rpmNum,
                        unit: rpmUnit,
                        footer: footer,
                        segments: [ProgressBarSegment(fraction: gaugeFrac, color: .mint)],
                        centerIcon: "fan"
                    )
                }
            default:
                chartBody(number: rpmNum, unit: rpmUnit, footer: footer, fraction: frac, tint: .mint)
            }
        }
    }

    // MARK: - 12. Swap Tile

    @inline(never)
    private func swapTile(wide: Bool, style: PanelTileStyle) -> AnyView {
        let v = snapshot.values
        let used = v["swap.used"] ?? 0
        let total = v["swap.total"] ?? 0
        let (num, unit) = MetricFormat.parts("swap.used", used)
        let totalText = total > 0 ? MetricFormat.display("swap.total", total) : nil
        let badge = totalText.map { ($0, Color.indigo) }
        let frac = total > 0 ? min(max(used / total, 0), 1) : 0
        let footer = totalText.map { "\(num) \(unit) / \($0)" } ?? L("虚拟内存交换")
        return tileCard(
            id: "swap",
            icon: "arrow.left.arrow.right.square",
            iconTint: .indigo,
            title: L("交换空间"),
            badge: badge,
            metric: "swap.used"
        ) {
            switch style {
            case .ring:
                ringSplitBody(
                    number: num,
                    unit: unit,
                    footer: footer,
                    segments: [ProgressBarSegment(fraction: frac, color: .indigo)],
                    centerText: total > 0 ? "\(Int((frac * 100).rounded()))%" : nil,
                    centerIcon: total > 0 ? nil : "arrow.left.arrow.right.square"
                )
            default:
                chartBody(number: num, unit: unit, footer: footer, fraction: frac,
                          tint: .indigo, trend: style == .sparkline ? "swap.used" : nil)
            }
        }
    }

    // MARK: - 13. Bluetooth Tile (Per-Part Battery Dock)

    @inline(never)
    private func bluetoothTile(wide: Bool) -> AnyView {
        let minPct = bluetoothDevices.first?.minPercent ?? 100
        let displayDevices = bluetoothDevices.prefix(wide ? 3 : 1)
        let overflow = max(0, bluetoothDevices.count - displayDevices.count)
        let needsAuth = OverviewExtras.needsBluetoothAuthorization(for: bluetoothAuthState)
        let isDenied = bluetoothAuthState == .denied || bluetoothAuthState == .restricted
        let badge: (String, Color)? = {
            if !bluetoothDevices.isEmpty {
                return ("\(minPct)%", TickerMeta.batteryColor(percent: Double(minPct)))
            }
            if needsAuth {
                return (L("需要授权"), .orange)
            }
            return nil
        }()

        return tileCard(
            id: "bluetooth",
            icon: "dot.radiowaves.left.and.right",
            iconTint: .blue,
            title: L("蓝牙外设"),
            badge: badge,
            alertTint: ((!bluetoothDevices.isEmpty && minPct <= 15) || needsAuth) ? .orange : nil
        ) {
            if needsAuth && bluetoothDevices.isEmpty {
                erasedVStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    uiText(
                        isDenied ? L("未开启蓝牙权限，无法读取耳机电量") : L("需要蓝牙权限以读取设备电量"),
                        size: 11,
                        style: .secondary,
                        lineLimit: 2
                    )
                    if interactive, let onRequestBluetoothAuth {
                        ActionButton(
                            title: isDenied ? L("前往系统设置") : L("授权蓝牙"),
                            icon: isDenied ? "gearshape" : "dot.radiowaves.left.and.right",
                            mini: true,
                            action: onRequestBluetoothAuth
                        )
                    } else {
                        Color.clear.erasedFrame(height: 22)
                    }
                    Spacer(minLength: 0)
                }
            } else if bluetoothDevices.isEmpty {
                erasedVStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 4)
                    tileFooter(L("暂无已连接外设"))
                    Spacer(minLength: 4)
                }
            } else if !wide, let first = displayDevices.first {
                if needsAuth {
                    tileBody(
                        center: true,
                        gap: 5.5,
                        content: bluetoothDeviceView(first),
                        footer: bluetoothInlineAuthRow(isDenied: isDenied)
                    )
                } else if overflow > 0 {
                    tileBody(
                        center: true,
                        gap: 5.5,
                        content: bluetoothDeviceView(first),
                        footer: tileFooter(L("另有 %d 台已连接设备", overflow))
                    )
                } else {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        bluetoothDeviceView(first)
                        Spacer(minLength: 0)
                    }
                }
            } else {
                erasedVStack(alignment: .leading, spacing: 6) {
                    FlowChipRow(spacing: 10, constrainWidth: true) {
                        ForEach(displayDevices) { dev in
                            bluetoothDeviceView(dev)
                        }
                    }
                    if needsAuth {
                        bluetoothInlineAuthRow(isDenied: isDenied)
                    } else if overflow > 0 {
                        tileFooter(L("另有 %d 台已连接设备", overflow))
                    }
                }
            }
        }
    }

    @inline(never)
    private func bluetoothInlineAuthRow(isDenied: Bool) -> AnyView {
        if interactive, let onRequestBluetoothAuth {
            return erasedHStack(spacing: 6) {
                uiText(isDenied ? L("蓝牙权限未开启") : L("需要蓝牙权限"), size: 10, color: .orange, lineLimit: 1)
                Spacer(minLength: 4)
                ActionButton(
                    title: isDenied ? L("前往系统设置") : L("授权蓝牙"),
                    mini: true,
                    action: onRequestBluetoothAuth
                )
            }
        }
        return erasedHStack(spacing: 6) {
            Color.clear.erasedFrame(height: 22)
        }
    }

    @inline(never)
    private func bluetoothDeviceView(_ dev: BluetoothDeviceBattery) -> AnyView {
        let devPct = Double(dev.minPercent)
        if dev.parts.count > 1 {
            return erasedVStack(alignment: .leading, spacing: 3) {
                erasedHStack(spacing: 4) {
                    uiIcon(dev.icon, size: 10.5, weight: .medium, style: .secondary)
                    uiText(dev.name, size: 11, weight: .medium, lineLimit: 1)
                }
                FlowChipRow(spacing: 5, constrainWidth: true) {
                    ForEach(dev.parts.indices, id: \.self) { index in
                        let part = dev.parts[index]
                        let pColor = TickerMeta.batteryColor(percent: Double(part.percent))
                        let isLow = part.percent <= 20
                        erasedHStack(spacing: 2.5) {
                            if let lbl = part.label, !lbl.isEmpty {
                                uiText(lbl, size: 9.5, style: .secondary)
                            }
                            uiText("\(part.percent)%", size: 10, weight: isLow ? .bold : .semibold, design: .rounded, color: isLow ? pColor : primaryInk(0.88), monospacedDigit: true)
                        }
                        .padding(horizontal: 5, vertical: 2)
                        .erasedRoundedFill(isLow ? pColor.opacity(0.14) : primaryInk(0.055), radius: 5)
                    }
                }
            }
        }
        let isLow = dev.minPercent <= 20
        let devColor = TickerMeta.batteryColor(percent: devPct)
        return erasedHStack(spacing: 6) {
            batteryRingBadge(
                percent: devPct,
                icon: dev.icon,
                tint: devColor,
                size: 28
            )
            erasedVStack(alignment: .leading, spacing: 1) {
                uiText(dev.name, size: 11, weight: .medium, lineLimit: 1)
                uiText("\(dev.minPercent)%", size: 10, weight: isLow ? .semibold : .regular, color: isLow ? devColor : .secondary, monospacedDigit: true)
            }
        }
    }
}

// MARK: - Tile Sub-Components

private struct ProcessesTile: View, Equatable {
    let model: OverviewProcesses
    let interactive: Bool
    private let language = L10n.resolved

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.interactive == rhs.interactive && lhs.language == rhs.language
    }

    let onInspectProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    @ViewState private var cardHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let rows = model.rows
        let column = model.column
        let peak = max(rows.first.map { value($0, column) } ?? 0, column == .cpu ? 20 : 0.5)
        return SurfaceCard(padding: 10, cornerRadius: 11) {
            erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 5) {
                    erasedPlainButton {
                        onInspectProcesses(column, nil)
                    } label: {
                        erasedHStack(spacing: 4) {
                            uiIcon("list.bullet.rectangle.portrait", size: 11, weight: .semibold, color: .indigo)
                            uiText(L("高占用进程"), size: 11.5, weight: .semibold, style: .secondary, lineLimit: 1, minScale: 0.85)
                            uiIcon("chevron.right", size: 9.5, weight: .semibold, style: .secondary)
                        }
                        .erasedContentRect()
                    }
                    .erasedHelp(L("打开完整进程列表"))
                    Spacer(minLength: 0)
                    columnButton(.memory, width: 59)
                    columnButton(.cpu, width: 40)
                    columnButton(.diskIO, width: 70)
                    columnButton(.wakeups, width: 48)
                }
                .erasedPadding(.horizontal, 5)

                if rows.isEmpty {
                    // Reserve the five rows while the first visible scan is in flight.
                    uiText(L("正在读取进程…"), size: 11, style: .tertiary)
                        .erasedFrame(height: 5 * 21 + 4 * 2)
                } else {
                    erasedVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { proc in
                            processRow(proc, column: column, peak: peak)
                        }
                    }
                }
            }
        }
        .activityTileHover(interactive: interactive, hovered: $cardHovered, reduced: reduced)
    }

    private func value(_ row: ProcessRow, _ column: ProcessSortColumn) -> Double {
        switch column {
        case .memory: return Double(row.memoryBytes)
        case .diskIO:
            let rate = row.diskReadPerSec + row.diskWritePerSec
            return rate >= 1 ? rate : 0
        case .wakeups: return row.wakeupsPerSec >= 0.5 ? row.wakeupsPerSec : 0
        default: return row.cpuPercent
        }
    }

    @inline(never)
    private func processRow(_ row: ProcessRow, column: ProcessSortColumn, peak: Double) -> AnyView {
        let share = min(value(row, column) / peak, 1)
        let tint: Color = switch column {
        case .memory: .indigo
        case .diskIO: .teal
        case .wakeups: .orange
        default: row.cpuPercent >= 50 ? .orange : .blue
        }
        return AnyView(ScrollHoverRowButton(hoverID: "tile-proc:\(row.pid)", hPad: 5) {
            onInspectProcesses(column, row)
        } label: { _ in
            erasedHStack(spacing: 5) {
                uiText(row.name, size: 11.5, weight: .medium, lineLimit: 1, truncation: .middle)
                    .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
                cell(MetricFormat.display("mem.used", Double(row.memoryBytes)), active: column == .memory, width: 59)
                cell(MetricFormat.decimal(row.cpuPercent, digits: 1), active: column == .cpu, width: 40)
                cell(formatProcessDiskRate(row.diskReadPerSec + row.diskWritePerSec), active: column == .diskIO, width: 70)
                cell(formatProcessWakeups(row.wakeupsPerSec), active: column == .wakeups, width: 48)
            }
            .background(
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tint.opacity(0.1))
                        .frame(width: share > 0 ? max(3, geo.size.width * share) : 0)
                }
                .allowsHitTesting(false)
            )
        })
    }

    @inline(never)
    private func cell(_ text: String, active: Bool, width: CGFloat) -> AnyView {
        uiText(text, size: 11, color: active ? .primary : .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
            .erasedFrame(width: width, alignment: .trailing)
    }

    @inline(never)
    private func columnButton(_ target: ProcessSortColumn, width: CGFloat) -> AnyView {
        let active = model.column == target
        return erasedPlainButton {
            withAnimation(PanelMotion.quick(reduced: reduced)) { model.select(target) }
        } label: {
            uiText(target == .cpu ? "% CPU" : target.compactTitle, size: 10.5, weight: active ? .semibold : .regular, color: active ? .accentColor : .secondary, lineLimit: 1)
                .erasedFrame(width: width, height: 16, alignment: .trailing)
                .erasedContentRect()
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .erasedHelp(L("按%@排序", target.title))
    }
}

private struct TileTapWrapper: View {
    let hoverID: String
    let action: () -> Void
    let content: AnyView

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(content
            .tileOutline(hovered ? accentInk(0.35) : nil)
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .onEnvironmentScrollHover(id: hoverID, isHovered: $hovered))
    }
}

/// Compact per-core vertical bar visualizer for the CPU tile.
struct TileCoreBarsCanvas: View, Equatable {
    let percents: [Int]

    var body: some View {
        Canvas { context, size in
            let count = percents.count
            guard count > 0, size.width > 0, size.height > 0 else { return }
            let pitch = size.width / CGFloat(count)
            let gap = min(pitch * 0.45, count > 16 ? 2 : (count > 10 ? 3 : 4))
            let barW = pitch - gap + gap / CGFloat(count)
            let radius = min(3.5, barW * 0.35)
            for (i, raw) in percents.enumerated() {
                let pct = min(max(raw, 0), 100)
                let x = CGFloat(i) * (barW + gap)
                let minH: CGFloat = 3
                let fillH = max(minH, size.height * CGFloat(pct) / 100.0)
                let rect = CGRect(x: x, y: size.height - fillH, width: barW, height: fillH)
                let color: Color
                if pct >= 85 {
                    color = .red
                } else if pct >= 55 {
                    color = .orange
                } else if pct >= 25 {
                    color = .blue
                } else {
                    color = .green
                }
                let trackRect = CGRect(x: x, y: 0, width: barW, height: size.height)
                context.fill(
                    Path(roundedRect: trackRect, cornerRadius: radius),
                    with: .color(primaryInk(0.055))
                )
                if raw < 0 { continue }
                context.fill(
                    Path(roundedRect: rect, cornerRadius: radius),
                    with: .color(color.opacity(pct > 2 ? 0.9 : 0.45))
                )
            }
        }
        .accessibilityHidden(true)
    }
}

/// Core Animation GPU-interpolated ring / open-arc dial matching `MiniProgressBar` smoothness.
private struct TileDial: NSViewRepresentable, Equatable {
    let segments: [ProgressBarSegment]
    let lineWidth: CGFloat
    var openArc = false

    private static let minVisibleFraction: CGFloat = 0.005

    private static func displayFraction(_ raw: Double) -> CGFloat {
        let clamped = min(max(raw, 0), 1)
        let q = CGFloat((clamped * 200).rounded() / 200)
        return q >= minVisibleFraction ? q : 0
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lineWidth == rhs.lineWidth && lhs.openArc == rhs.openArc &&
            lhs.segments.elementsEqual(rhs.segments) {
                $0.color == $1.color && displayFraction($0.fraction) == displayFraction($1.fraction)
            }
    }

    final class DialView: NonInteractiveLayerView {
        private let trackLayer = CAShapeLayer()
        private var segmentLayers: [CAShapeLayer] = []
        private var fractions: [CGFloat] = []
        private var colors: [NSColor] = []
        private var lineWidth: CGFloat = 5
        private var openArc = false
        private var hasBaseline = false
        private var lastBoundsSize: CGSize = .zero
        private var lastPathLineWidth: CGFloat = -1
        private var lastPathOpenArc = false

        func setup() {
            trackLayer.fillColor = nil
            trackLayer.lineCap = .round
            trackLayer.actions = disabledLayerActions
            layer?.addSublayer(trackLayer)
        }

        private func currentScale() -> CGFloat {
            window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = currentScale()
            CATransaction.withoutActions {
                trackLayer.contentsScale = scale
                for seg in segmentLayers { seg.contentsScale = scale }
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        override func layout() {
            super.layout()
            updatePathsIfNeeded()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.withoutActions {
                    trackLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
                    for (idx, seg) in segmentLayers.enumerated() where idx < colors.count {
                        seg.strokeColor = colors[idx].cgColor
                    }
                }
            }
        }

        private func updatePathsIfNeeded() {
            guard bounds.width > 1, bounds.height > 1 else { return }
            let needRebuild = bounds.size != lastBoundsSize || lineWidth != lastPathLineWidth || openArc != lastPathOpenArc
            guard needRebuild else { return }
            lastBoundsSize = bounds.size
            lastPathLineWidth = lineWidth
            lastPathOpenArc = openArc

            // Non-flipped AppKit coordinates (Y-up): 12 o'clock is +90°, clockwise is decreasing angle.
            let center = CGPoint(x: bounds.width / 2, y: bounds.height * (openArc ? 0.40 : 0.5))
            let outer = openArc ? min(bounds.width * 0.42, bounds.height * 0.58) : min(bounds.width, bounds.height) / 2
            let radius = max(1, outer - lineWidth / 2)
            let start: CGFloat = openArc ? (7 * .pi / 6) : (.pi / 2)
            let end: CGFloat = openArc ? (-.pi / 6) : (.pi / 2 - 2 * .pi)
            let path = CGMutablePath()
            path.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)

            let scale = currentScale()
            CATransaction.withoutActions {
                trackLayer.frame = bounds
                trackLayer.lineWidth = lineWidth
                trackLayer.contentsScale = scale
                trackLayer.path = path
                for seg in segmentLayers {
                    seg.frame = bounds
                    seg.lineWidth = lineWidth
                    seg.contentsScale = scale
                    seg.path = path
                }
            }
        }

        private func applyStrokes(_ values: [CGFloat]) {
            let sweep: CGFloat = openArc ? 240 : 360
            var activeCount = 0
            var total: CGFloat = 0
            for v in values where v > 0 {
                activeCount += 1
                total += v
            }
            let scale: CGFloat = total > 1 ? 1 / total : 1
            let gapFrac: CGFloat = activeCount > 1 ? (6.0 / sweep) : 0
            let minSpan: CGFloat = 2.0 / sweep
            let cap: CAShapeLayerLineCap = activeCount > 1 ? .butt : .round

            var cursor: CGFloat = 0
            for (idx, seg) in segmentLayers.enumerated() {
                seg.lineCap = cap
                let v = idx < values.count ? values[idx] : 0
                if v > 0 {
                    let span = v * scale
                    let fill = activeCount > 1 ? min(span, max(min(minSpan, span), span - gapFrac)) : span
                    seg.strokeStart = cursor
                    seg.strokeEnd = min(1, cursor + fill)
                    seg.opacity = 1
                    cursor = min(1, cursor + span)
                } else {
                    seg.strokeStart = cursor
                    seg.strokeEnd = cursor
                    seg.opacity = 0
                }
            }
        }

        func update(segments: [ProgressBarSegment], lineWidth: CGFloat, openArc: Bool, reduced: Bool) {
            let geomChanged = self.lineWidth != lineWidth || self.openArc != openArc
            self.lineWidth = lineWidth
            self.openArc = openArc

            let count = segments.count
            var addedLayer = false
            if segmentLayers.count != count {
                let scale = currentScale()
                while segmentLayers.count < count {
                    let seg = CAShapeLayer()
                    seg.fillColor = nil
                    seg.lineWidth = lineWidth
                    seg.contentsScale = scale
                    seg.frame = bounds
                    seg.path = trackLayer.path
                    seg.strokeStart = 0
                    seg.strokeEnd = 0
                    seg.opacity = 0
                    seg.actions = disabledLayerActions
                    layer?.addSublayer(seg)
                    segmentLayers.append(seg)
                    addedLayer = true
                }
                while segmentLayers.count > count {
                    segmentLayers.removeLast().removeFromSuperlayer()
                }
            }

            if geomChanged || addedLayer {
                if geomChanged { lastPathLineWidth = -1 }
                updatePathsIfNeeded()
            }

            var colorsChanged = colors.count != count
            var fractionsChanged = !hasBaseline || fractions.count != count || geomChanged
            for i in 0..<count {
                let q = TileDial.displayFraction(segments[i].fraction)
                if !fractionsChanged && fractions[i] != q { fractionsChanged = true }
                let nsColor = NSColor(segments[i].color)
                if !colorsChanged && colors[i] != nsColor { colorsChanged = true }
            }

            if colorsChanged || !hasBaseline {
                colors.removeAll(keepingCapacity: true)
                colors.reserveCapacity(count)
                for seg in segments { colors.append(NSColor(seg.color)) }
                updateColors()
            }

            if reduced {
                for seg in segmentLayers { seg.removeAllAnimations() }
            }

            guard fractionsChanged else { return }
            let animate = hasBaseline && window != nil && bounds.width > 1 && !reduced
            fractions.removeAll(keepingCapacity: true)
            fractions.reserveCapacity(count)
            for seg in segments {
                fractions.append(TileDial.displayFraction(seg.fraction))
            }
            hasBaseline = true
            CATransaction.animateBar(animated: animate) {
                applyStrokes(fractions)
            }
        }
    }

    func makeNSView(context: Context) -> DialView {
        let view = DialView(frame: .zero)
        view.setup()
        return view
    }

    func updateNSView(_ view: DialView, context: Context) {
        view.update(segments: segments, lineWidth: lineWidth, openArc: openArc,
                    reduced: context.environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DialView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 52, height: 52))
    }
}

@MainActor
@inline(never)
private func TileRingGauge(
    segments: [ProgressBarSegment],
    centerText: String? = nil,
    centerIcon: String? = nil,
    size: CGFloat = 52,
    lineWidth: CGFloat = 5.5
) -> AnyView {
    erasedZStack {
        TileDial(segments: segments, lineWidth: lineWidth).equatable()
        if let centerText, !centerText.isEmpty {
            uiText(centerText, size: size * 0.21, weight: .semibold, design: .rounded, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.7)
        } else if let centerIcon {
            uiIcon(centerIcon, size: size * 0.29, weight: .medium, style: .secondary)
        }
    }
    .erasedFrame(width: size, height: size)
}

@MainActor
@inline(never)
private func TileArcGauge(
    fraction: Double,
    tint: Color,
    valueText: String,
    unitText: String = ""
) -> AnyView {
    let segment = ProgressBarSegment(fraction: fraction, color: tint)
    return erasedZStack {
        TileDial(segments: [segment], lineWidth: 5, openArc: true).equatable()
        erasedVStack(spacing: 0) {
            uiText(valueText, size: 14.5, weight: .bold, design: .rounded, monospacedDigit: true, lineLimit: 1, minScale: 0.68)
            if !unitText.isEmpty {
                uiText(unitText, size: 8.5, weight: .medium, style: .secondary, lineLimit: 1)
            }
        }
        .erasedPadding(.horizontal, 12)
        .offset(y: 5.5)
    }
    .erasedFlexFrame(maxWidth: .infinity)
}

@MainActor
@inline(never)
private func batteryRingBadge(percent: Double, icon: String, tint: Color, size: CGFloat = 34) -> AnyView {
    let segment = ProgressBarSegment(fraction: percent / 100, color: tint)
    return TileRingGauge(segments: [segment], centerIcon: icon, size: size, lineWidth: 2.8)
}

/// Cached realistic telemetry fixture for rendering real Tiles inside Settings live preview.
@MainActor
final class TilePreviewFixture {
    private static var _shared: TilePreviewFixture?
    static var shared: TilePreviewFixture {
        if let existing = _shared { return existing }
        let created = TilePreviewFixture()
        _shared = created
        return created
    }

    static func release() {
        _shared = nil
    }

    let snapshot: PanelSnapshot
    let coreKeys: [String]
    let activeNetwork: ActiveNetworkInfo
    let topProcesses = OverviewProcesses()
    let topPorts = OverviewPorts()

    private var bluetoothDevices: [BluetoothDeviceBattery] {
        [
            BluetoothDeviceBattery(id: "ap", name: "AirPods Pro", icon: "airpodspro", parts: [
                BluetoothBatteryPart(label: L("左耳"), percent: 88),
                BluetoothBatteryPart(label: L("右耳"), percent: 84),
                BluetoothBatteryPart(label: L("充电盒"), percent: 18),
            ]),
            BluetoothDeviceBattery(id: "mm", name: "Magic Mouse", icon: "magicmouse", parts: [
                BluetoothBatteryPart(label: nil, percent: 64),
            ]),
        ]
    }

    private static let sampleSpec = """
        cpu.busyMHz=1456 cpu.mPct=35 cpu.busyMHz.p=2158 cpu.busyMHz.e=405 cpu.mPct.p=53 cpu.mPct.e=17 cpu.freq=3480 cpu.usage=48 cpu.usage.p=62 cpu.usage.e=22 cpu.user=35 cpu.system=13 cpu.power=6400 cpu.freq.p=3480 cpu.freq.e=1840 cpu.load1=2.41 cpu.load5=2.18 cpu.load15=1.95
        gpu.busyMHz=266 gpu.mPct=18 gpu.usage=19 gpu.renderer=18 gpu.tiler=12 gpu.freq=1398 gpu.mem.inUse=1.8g gpu.mem.alloc=2.6g gpu.power=2100 ane.power=400 dram.power=1300 power.total=8.9
        mem.pct=68 mem.used=16.4g mem.total=24g mem.app=9.8g mem.wired=3.4g mem.compressed=3.2g mem.pressure=1 mem.pressurePct=46
        disk.free=372g disk.physicalFree=343.6g disk.total=994g disk.purgeable=28.4g disk.read=85200000 disk.write=12400000
        net.down=3840000 net.up=642000 net.sessionDown=1.42g net.sessionUp=268000000
        temp.soc=56 temp.cpu=58 temp.gpu=52 temp.ane=44 battery.temp=33 thermal.state=0
        battery.pct=94 battery.state=2 battery.watt=28.4 battery.systemLoad=21.8 battery.inputPower=50.2 battery.adapter=67 battery.inputVoltage=20 battery.inputCurrent=2.51 battery.health=94 battery.cycles=112 battery.time=24
        fan.rpm=2180 fan.min=1200 fan.max=5800 fan.target=2400 swap.used=1.4g swap.total=4g
        """

    private static let recentSpec = """
        cpu.busyMHz=900,880,1380,1900,1760,1200,1440,1840,1560,1380,1280,1456
        gpu.busyMHz=100,130,250,270,400,360,240,200,277,220,190,266
        cpu.usage=28,34,42,56,52,46,58,62,54,49,45,48
        cpu.system=8,10,11,14,13,12,16,15,13,12,12,13
        gpu.usage=8,12,10,18,25,22,16,20,29,24,18,19
        mem.pressure=1,1,1,1,1,2,2,1,1,1,1,1
        disk.read=2e5,8e5,4e6,22e6,9e6,1e6,3e5,14e6,48e6,85e6,18e6,4e6
        disk.write=1e5,2e5,1e6,6e6,18e6,42e6,25e6,12e6,8e6,3e6,12e6,6e6
        net.down=0.8e6,1.4e6,2.9e6,4.1e6,3.6e6,5.2e6,4.8e6,3.1e6,3.9e6,4.4e6,3.5e6,3.84e6
        net.up=0.2e6,0.3e6,0.5e6,0.9e6,0.7e6,0.6e6,0.8e6,0.5e6,0.6e6,0.7e6,0.6e6,0.64e6
        temp.cpu=49,51,53,56,61,63,60,58,57,59,58,58
        battery.systemLoad=15.2,16.8,19.4,24.1,27.6,25,22.4,20.8,21.5,22.9,21.4,21.8
        power.total=5.4,6.2,7.8,11.2,13.8,11.4,9.6,8.2,8.8,9.5,8.6,8.9
        battery.pct=90,90,91,91,92,92,93,93,93,94,94,94
        fan.rpm=1200,1200,1450,1800,2250,2500,2400,2280,2200,2190,2180,2180
        swap.used=1.1g,1.1g,1.2g,1.2g,1.3g,1.3g,1.35g,1.4g,1.4g,1.4g
        """

    private init() {
        let now: Double = 1000
        let gb: Double = 1024 * 1024 * 1024
        func parseVal(_ token: Substring) -> Double {
            if token.hasSuffix("g"), let n = Double(token.dropLast()) { return n * gb }
            return Double(token) ?? 0
        }

        var values: [String: Double] = [:]
        values.reserveCapacity(72)
        for pair in Self.sampleSpec.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { values[String(kv[0])] = parseVal(kv[1]) }
        }
        let coreVals: [Double] = [78, 72, 66, 60, 46, 36, 26, 20, 14, 10]
        var keys: [String] = []
        keys.reserveCapacity(coreVals.count)
        for (i, v) in coreVals.enumerated() {
            let k = "cpu.core.\(i)"
            keys.append(k)
            values[k] = v
        }

        var recent: [String: [MetricPoint]] = [:]
        recent.reserveCapacity(14)
        for line in Self.recentSpec.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let vals = kv[1].split(separator: ",").map(parseVal)
            let step = 60.0 / Double(max(1, vals.count - 1))
            recent[String(kv[0])] = vals.enumerated().map {
                MetricPoint(timestamp: now - 60 + Double($0.offset) * step, value: $0.element)
            }
        }

        self.snapshot = PanelSnapshot(timestamp: now, values: values, recent: recent)
        self.coreKeys = keys
        self.activeNetwork = ActiveNetworkInfo(interface: "en0", ip: "192.168.1.42", vpnActive: false)
        topProcesses.update([
            ProcessRow(pid: 101, start: 1, name: "Code", cpuPercent: 14.7, memoryBytes: 2_211_908_157, threads: 48, diskReadPerSec: 2_500_000, wakeupsPerSec: 68),
            ProcessRow(pid: 102, start: 2, name: "WindowServer", cpuPercent: 22.4, memoryBytes: 345_000_000, threads: 24, wakeupsPerSec: 134),
            ProcessRow(pid: 103, start: 3, name: "Raycast", cpuPercent: 1.4, memoryBytes: 184_000_000, threads: 18, diskWritePerSec: 18_200, wakeupsPerSec: 8),
        ])
        topPorts.update([
            PortRow(pid: 201, start: 1, uid: 501, name: "node", path: "/usr/local/bin/node", localAddress: "127.0.0.1", localPort: 3000, remoteAddress: "", remotePort: 0, transport: "TCP", state: "LISTEN"),
            PortRow(pid: 202, start: 2, uid: 501, name: "vite", path: "/usr/local/bin/node", localAddress: "127.0.0.1", localPort: 5173, remoteAddress: "", remotePort: 0, transport: "TCP", state: "LISTEN"),
            PortRow(pid: 203, start: 3, uid: 501, name: "postgres", path: "/opt/homebrew/bin/postgres", localAddress: "127.0.0.1", localPort: 5432, remoteAddress: "", remotePort: 0, transport: "TCP", state: "LISTEN"),
        ])
    }

    private func cachedMergedLive(from live: PreviewSampleModel) -> (PanelSnapshot, [String])? {
        // Subscribe even on cache hits. The model invalidates its own merge on every frame.
        let frame = live.tileFrame
        let values = frame.values
        guard !values.isEmpty else { return nil }
        if let cached = live.mergedTileFrame { return cached }
        let trends = frame.trends
        let resolvedCores = live.tileCoreKeys.isEmpty ? coreKeys : live.tileCoreKeys
        let liveEnd = trends.values.lazy.compactMap(\.last?.timestamp).max() ?? Date().timeIntervalSince1970
        var mergedRecent = trends
        // Keep realistic curve fallback only for metrics that have not accumulated points yet.
        for k in live.tileTrendKeys where mergedRecent[k]?.isEmpty ?? true {
            guard let pts = snapshot.recent[k] else { continue }
            let shift = liveEnd - snapshot.timestamp
            mergedRecent[k] = pts.map { MetricPoint(timestamp: $0.timestamp + shift, value: $0.value) }
        }
        let merged = PanelSnapshot(timestamp: liveEnd, values: values, recent: mergedRecent)
        live.mergedTileFrame = (merged, resolvedCores)
        return (merged, resolvedCores)
    }

    @inline(never)
    func tileView(_ tile: Config.Panel.Tile, wide: Bool, live: PreviewSampleModel? = nil) -> AnyView {
        var resolvedSnapshot = snapshot
        var resolvedCoreKeys = coreKeys
        var resolvedNetwork: ActiveNetworkInfo? = activeNetwork
        var resolvedVolumes: [MountedVolumeInfo] = []
        var resolvedBluetooth: [BluetoothDeviceBattery] = tile.id == "bluetooth" || tile.id == "battery" ? bluetoothDevices : []
        var resolvedProcesses = topProcesses
        var resolvedPorts = topPorts

        let resolvedBluetoothAuth = live?.bluetoothAuthState ?? OverviewExtras.bluetoothAuthState
        let btNeedsAuth = OverviewExtras.needsBluetoothAuthorization(for: resolvedBluetoothAuth)

        // Scoped observation: each tile subscribes ONLY to its slice of PreviewSampleModel (tileFrame
        // is mutated exclusively while the Panel tab is active, so hidden tiles never re-render).
        if let live {
            switch tile.id {
            case "processes":
                if !live.tileProcesses.rows.isEmpty { resolvedProcesses = live.tileProcesses }
            case "ports":
                if live.tilePorts.loaded { resolvedPorts = live.tilePorts }
            case "bluetooth":
                let bt = live.tileBluetooth
                if btNeedsAuth || !bt.isEmpty { resolvedBluetooth = bt }
            default:
                if let (merged, cores) = cachedMergedLive(from: live),
                   TileRow.Availability(merged.values).contains(tile.id, hasBluetooth: false) {
                    resolvedSnapshot = merged
                    resolvedCoreKeys = cores
                    if tile.id == "network" {
                        resolvedNetwork = live.tileNetwork
                    } else if tile.id == "disk" {
                        resolvedVolumes = live.tileVolumes
                    } else if tile.id == "battery" {
                        resolvedBluetooth = live.tileBluetooth
                    }
                }
            }
        }

        let view = TileContent(
            snapshot: resolvedSnapshot,
            coreKeys: resolvedCoreKeys,
            activeNetwork: resolvedNetwork,
            mountedVolumes: resolvedVolumes,
            bluetoothDevices: resolvedBluetooth,
            bluetoothAuthState: resolvedBluetoothAuth,
            topProcesses: resolvedProcesses,
            topPorts: resolvedPorts,
            onInspectMetric: { _ in },
            onInspectProcesses: { _, _ in },
            onInspectPort: { _, _ in },
            onOpenUpdates: {},
            interactive: false,
            hasDedicatedBluetoothTile: false
        ).render(tile, wide: wide)
        if tile.id == "system" {
            return AnyView(
                SurfaceCard(padding: 6, cornerRadius: 10) {
                    AnyView(view.allowsHitTesting(false))
                }
            )
        }
        return AnyView(view.allowsHitTesting(false))
    }
}
