import AppKit
import SwiftUI

// MARK: - Unified Panel Cards Manager (Order + Visibility + Per-Metric Toggles)

struct PanelCardsEditor: View {
    @Binding var cardsValue: Any
    @Binding var hiddenValue: Any
    @Binding var hiddenMetricsValue: Any

    @State private var expandedID: String?
    @State private var dropTargetID: String?
    @State private var bluetoothAuthState: OverviewExtras.BluetoothAuthState = OverviewExtras.bluetoothAuthState
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var orderedCards: [String] {
        let configured = cardsValue as? [String] ?? Config.Panel().cards
        let allKnown = TickerMeta.cardIDs
        var seen = Set<String>()
        var result = configured.filter { seen.insert($0).inserted }
        for id in allKnown where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private var hiddenSet: Set<String> {
        Set(hiddenValue as? [String] ?? [])
    }

    private var hiddenMetricsList: [String] {
        hiddenMetricsValue as? [String] ?? []
    }

    private var hiddenMetricsSet: Set<String> {
        Set(hiddenMetricsList)
    }

    private func isVisible(_ id: String) -> Bool {
        let configured = cardsValue as? [String] ?? Config.Panel().cards
        return configured.contains(id) && !hiddenSet.contains(id)
    }

    private func setVisible(_ id: String, _ visible: Bool) {
        var cards = cardsValue as? [String] ?? Config.Panel().cards
        var hidden = hiddenValue as? [String] ?? []
        if visible {
            if !cards.contains(id) { cards.append(id) }
            hidden.removeAll { $0 == id }
        } else {
            if !cards.contains(id) { cards.append(id) }
            if !hidden.contains(id) { hidden.append(id) }
        }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            cardsValue = cards
            hiddenValue = hidden
        }
    }

    private func setMetricVisible(_ key: String, _ visible: Bool) {
        var list = hiddenMetricsList
        if visible {
            list.removeAll { $0 == key }
        } else if !list.contains(key) {
            list.append(key)
        }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            hiddenMetricsValue = list
        }
    }

    private func showAllMetrics(in card: String) {
        let keys = Set(PanelCardCatalog.parameters(for: card).map(\.id))
        let next = hiddenMetricsList.filter { !keys.contains($0) }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            hiddenMetricsValue = next
        }
    }

    private func moveCard(from source: Int, to destination: Int) {
        var list = orderedCards
        guard list.indices.contains(source), list.indices.contains(destination), source != destination else { return }
        let item = list.remove(at: source)
        list.insert(item, at: destination)
        let previouslyActive = Set((cardsValue as? [String] ?? Config.Panel().cards))
        var hidden = hiddenSet
        for id in list where !previouslyActive.contains(id) {
            hidden.insert(id)
        }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            cardsValue = list
            hiddenValue = list.filter { hidden.contains($0) }
        }
    }

    private func moveVisibleCard(from source: Int, to destination: Int) {
        let all = orderedCards
        let visible = all.filter(HardwareCapabilities.supports)
        guard visible.indices.contains(source), visible.indices.contains(destination), source != destination,
              let fullSrc = all.firstIndex(of: visible[source]),
              let fullDst = all.firstIndex(of: visible[destination]) else { return }
        moveCard(from: fullSrc, to: fullDst)
    }

    @inline(never)
    var body: AnyView {
        let list = orderedCards.filter(HardwareCapabilities.supports)
        let hiddenMetrics = hiddenMetricsSet
        return AnyView(erasedVStack(alignment: .leading, spacing: 5) {
            ForEach(list, id: \.self) { id in
                let i = list.firstIndex(of: id) ?? 0
                let meta = TickerMeta.card(id)
                let expanded = expandedID == id && !PanelCardCatalog.parameters(for: id).isEmpty
                panelCardRow(id: id, index: i, total: list.count, meta: meta, hiddenMetrics: hiddenMetrics)
                    .settingsReorderable(
                        id: id,
                        payload: id,
                        dragTitle: meta.title,
                        dragIcon: meta.icon,
                        elevated: expanded,
                        dropTarget: $dropTargetID,
                        allPayloads: { list },
                        onMove: moveVisibleCard
                    )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let next = OverviewExtras.bluetoothAuthState
            if bluetoothAuthState != next { bluetoothAuthState = next }
        })
    }

    private func requestBluetoothAuthFromCards() {
        let current = OverviewExtras.bluetoothAuthState
        bluetoothAuthState = current
        if current == .notDetermined {
            overviewExtrasQueue.async {
                _ = OverviewExtras.scanBluetoothBatteries(requestPermission: true)
                let next = OverviewExtras.bluetoothAuthState
                DispatchQueue.main.async {
                    bluetoothAuthState = next
                }
            }
        } else if current != .allowed {
            OverviewExtras.openBluetoothPrivacySettings()
        }
    }

    @inline(never)
    private func panelCardRow(id: String, index i: Int, total: Int, meta: CardMeta, hiddenMetrics: Set<String>) -> AnyView {
        let visible = isVisible(id)
        let params = PanelCardCatalog.parameters(for: id)
        let hiddenCount = params.filter { hiddenMetrics.contains($0.id) }.count
        let expanded = expandedID == id && !params.isEmpty

        return makeExpandableSettingsCard(
            expanded: expanded,
            dropTargeted: dropTargetID == id,
            tone: visible ? .standard : .muted,
            radius: 8,
            drawerPadding: 9,
            reduced: reduced,
            header: panelCardHeader(
                id: id,
                index: i,
                total: total,
                meta: meta,
                visible: visible,
                hasParams: !params.isEmpty,
                hiddenCount: hiddenCount,
                expanded: expanded
            ),
            drawer: params.isEmpty ? nil : {
                parameterDrawer(
                    cardID: id,
                    params: params,
                    hiddenMetrics: hiddenMetrics,
                    hiddenCount: hiddenCount,
                    cardVisible: visible
                )
            }
        )
    }

    @inline(never)
    private func panelCardHeader(
        id: String,
        index i: Int,
        total: Int,
        meta: CardMeta,
        visible: Bool,
        hasParams: Bool,
        hiddenCount: Int,
        expanded: Bool
    ) -> AnyView {
        AnyView(erasedHStack(spacing: 8) {
            SettingsDragHandle(help: L("拖拽调整顺序"))
            SectionIconBadge(icon: meta.icon, tint: visible ? meta.tint : .secondary, size: 22)
            panelCardTitleButton(id: id, meta: meta, visible: visible, hasParams: hasParams, hiddenCount: hiddenCount, expanded: expanded)
            if id == "bluetooth" && OverviewExtras.needsBluetoothAuthorization(for: bluetoothAuthState) {
                let isDenied = bluetoothAuthState == .denied || bluetoothAuthState == .restricted
                ActionButton(
                    title: isDenied ? L("前往系统设置") : L("授权蓝牙"),
                    mini: true,
                    action: requestBluetoothAuthFromCards
                )
            }
            panelCardActions(id: id, index: i, total: total, hasParams: hasParams, expanded: expanded)
            SettingsSwitch(isOn: Binding(get: { visible }, set: { setVisible(id, $0) }))
        }
        .padding(horizontal: 9, vertical: 6))
    }

    @inline(never)
    private func panelCardTitleButton(
        id: String,
        meta: CardMeta,
        visible: Bool,
        hasParams: Bool,
        hiddenCount: Int,
        expanded: Bool
    ) -> AnyView {
        erasedPlainButton {
            guard hasParams else { return }
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedID = expanded ? nil : id
            }
        } label: {
            erasedVStack(alignment: .leading, spacing: 1.5) {
                erasedHStack(spacing: 5) {
                    uiText(meta.title, size: 12, weight: .medium, color: visible ? .primary : .secondary)
                    if id == "bluetooth" && OverviewExtras.needsBluetoothAuthorization(for: bluetoothAuthState) {
                        StatusPill(text: L("需要授权"), color: .orange)
                    }
                    if hiddenCount > 0 {
                        StatusPill(text: L("已隐藏 %d 项", hiddenCount), color: .orange)
                    }
                }
                if !meta.subtitle.isEmpty {
                    uiText(meta.subtitle, size: 10, style: .tertiary, lineLimit: 1)
                }
            }
            .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
            .erasedContentRect()
        }
    }

    @inline(never)
    private func panelCardActions(id: String, index i: Int, total: Int, hasParams: Bool, expanded: Bool) -> AnyView {
        erasedHStack(spacing: 2) {
            ReorderStepButtons(index: i, total: total, onMove: moveVisibleCard)
            if hasParams {
                SettingsInspectorButton(
                    expanded: expanded,
                    help: expanded ? L("收起参数设置") : L("展开自定义显示参数")
                ) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        expandedID = expanded ? nil : id
                    }
                }
            }
        }
    }

    @inline(never)
    private func parameterDrawer(
        cardID: String,
        params: [PanelCardParam],
        hiddenMetrics: Set<String>,
        hiddenCount: Int,
        cardVisible: Bool
    ) -> AnyView {
        let shownCount = params.count - hiddenCount
        return erasedVStack(alignment: .leading, spacing: 7) {
            erasedHStack(spacing: 6) {
                uiText(L("显示参数"), size: 11, weight: .semibold, style: .secondary)
                StatusPill(text: "\(shownCount)/\(params.count)", color: hiddenCount > 0 ? .orange : .secondary)
                Spacer(minLength: 4)
                if hiddenCount > 0 {
                    ActionButton(title: L("全部显示"), mini: true) {
                        showAllMetrics(in: cardID)
                    }
                }
            }

            let columns = [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 5) {
                ForEach(params) { param in
                    let shown = !hiddenMetrics.contains(param.id)
                    PanelParamToggleTile(title: param.title, shown: shown) {
                        setMetricVisible(param.id, !shown)
                    }
                }
            }
            .erasedOpacity(cardVisible ? 1 : 0.6)
        }
    }
}

private struct PanelParamToggleTile: View {
    let title: String
    let shown: Bool
    let action: () -> Void
    @State private var hovered = false

    @inline(never)
    var body: AnyView {
        erasedPlainButton(action: action) {
            erasedHStack(spacing: 5) {
                uiIcon(shown ? "checkmark.circle.fill" : "circle", size: 11, color: shown ? .accentColor : Color.secondary.opacity(0.45))
                uiText(title, size: 11, weight: shown ? .medium : .regular, color: shown ? .primary : .secondary, lineLimit: 1)
                Spacer(minLength: 0)
            }
            .padding(horizontal: 7, vertical: 5)
            .cardSurface(
                radius: 6.5,
                fill: shown
                    ? accentInk(hovered ? 0.14 : 0.08)
                    : primaryInk(hovered ? 0.055 : 0.025),
                stroke: shown
                    ? accentInk(hovered ? 0.42 : 0.25)
                    : primaryInk(hovered ? 0.12 : 0.06),
                lineWidth: 0.6
            )
            .erasedContentRect()
        }
        .onEnvironmentScrollHover(id: "param:\(title)", isHovered: $hovered)
    }
}

// MARK: - Panel Tiles Layout Editor (Interactive Flip-to-Configure Bento Canvas)

struct PanelTilesEditor: View {
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    var expandedRows: Bool = true
    // A span change can move either half to a different row.
    @Namespace private var tileNamespace
    @State private var flippedID: String?
    @State private var dropTargetID: String?
    @State private var undoStack: [[Config.Panel.Tile]] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var tiles: [Config.Panel.Tile] { draft.panelTiles }

    private var previewMaxWidth: CGFloat {
        let raw = Double(draft.string(forKey: "panel.width") ?? "") ?? 420
        return CGFloat(min(560, max(420, raw)))
    }

    private func write(_ next: [Config.Panel.Tile], recordUndo: Bool = true) {
        let current = tiles
        guard next != current else { return }
        if recordUndo {
            if undoStack.count >= 20 { undoStack.removeFirst() }
            undoStack.append(current)
        }
        draft.setValue(Config.Panel.Tile.encodeList(next), forKey: "panel.tiles")
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            flippedID = nil
            write(previous, recordUndo: false)
        }
    }

    private func insertTile(_ id: String, after anchorID: String) -> Bool {
        var list = tiles
        guard id != anchorID, Config.Panel.Tile.allowsHalfWidth(id),
              let source = list.firstIndex(where: { $0.id == id }) else { return false }
        var item = list.remove(at: source)
        guard let anchor = list.firstIndex(where: { $0.id == anchorID && !$0.hidden && $0.span == 1 }) else { return false }
        item.hidden = false
        item.span = 1
        list.insert(item, at: anchor + 1)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            write(list)
        }
        return true
    }

    private func moveTile(from source: Int, to destination: Int, in current: [Config.Panel.Tile]) {
        var list = current
        guard list.indices.contains(source), list.indices.contains(destination), source != destination else { return }
        var item = list.remove(at: source)
        let targetVisible = !current[destination].hidden
        if item.hidden && targetVisible {
            item.hidden = false
        }
        list.insert(item, at: destination)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            write(list)
        }
    }

    private func moveVisibleTile(_ id: String, delta: Int) {
        let list = tiles
        let visibleIndices = list.indices.filter { !list[$0].hidden && HardwareCapabilities.supports(list[$0].id) }
        guard let pos = visibleIndices.firstIndex(where: { list[$0].id == id }) else { return }
        let targetPos = pos + delta
        guard visibleIndices.indices.contains(targetPos) else { return }
        let fromIdx = visibleIndices[pos]
        let toIdx = visibleIndices[targetPos]
        moveTile(from: fromIdx, to: toIdx, in: list)
    }

    private func setVisible(_ id: String, _ visible: Bool) {
        var list = tiles
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].hidden = !visible
        withAnimation(PanelMotion.standard(reduced: reduced)) {
            if !visible && flippedID == id {
                flippedID = nil
            }
            write(list)
        }
    }

    private func setSpan(_ id: String, _ span: Int) {
        guard Config.Panel.Tile.allowsHalfWidth(id) else { return }
        var list = tiles
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let clamped = Config.Panel.Tile.clampedSpan(span, for: id)
        guard list[idx].span != clamped else { return }
        list[idx].span = clamped
        withAnimation(reduced ? nil : PanelMotion.tactile(reduced: reduced)) {
            write(list)
        }
    }

    private func setStyle(_ id: String, _ style: PanelTileStyle) {
        var list = tiles
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        guard list[idx].resolvedStyle != style else { return }
        list[idx].style = style == PanelTileStyle.supported(for: id).first ? nil : style
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            write(list)
        }
    }

    private func setFlipped(_ id: String?) {
        withAnimation(PanelMotion.standard(reduced: reduced)) {
            flippedID = id
        }
    }

    @inline(never)
    var body: AnyView {
        let list = tiles
        let supported = list.filter { HardwareCapabilities.supports($0.id) }
        let visible = supported.filter { !$0.hidden }
        let hidden = supported.filter { $0.hidden }
        let rows = TileRow.pack(list, available: HardwareCapabilities.supports)

        return AnyView(erasedVStack(alignment: .leading, spacing: 10) {
            erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 6) {
                    uiIcon("square.grid.2x2", size: 11, weight: .semibold, color: .accentColor)
                    uiText(L("实时布局预览"), size: 11.5, weight: .semibold, lineLimit: 1)
                    StatusPill(text: "\(visible.count)/\(supported.count)", color: .secondary)
                    Spacer(minLength: 4)
                    if !undoStack.isEmpty {
                        ActionButton(title: L("撤销"), icon: "arrow.uturn.backward", mini: true, action: undo)
                    }
                    if supported != Config.Panel.Tile.defaults.filter({ HardwareCapabilities.supports($0.id) }) {
                        ActionButton(title: L("恢复默认"), icon: "arrow.counterclockwise", mini: true) {
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                flippedID = nil
                                write(Config.Panel.Tile.defaults)
                            }
                        }
                    }
                }
                .erasedFrame(height: 19)
                uiCaption(L("拖拽排序 · 点击磁贴翻转设置 · 点击空槽可快速补齐"), small: true, style: .tertiary, lineLimit: 1)
                FlowChipRow(spacing: 5) {
                    ForEach(TileLayoutPreset.allCases) { preset in
                        let active = supported == preset.tiles.filter { HardwareCapabilities.supports($0.id) }
                        FilterChipButton(title: preset.title, icon: preset.icon, active: active, compact: true) {
                            withAnimation(PanelMotion.standard(reduced: reduced)) {
                                flippedID = nil
                                write(preset.tiles)
                            }
                        }
                    }
                }
            }

            erasedVStack(alignment: .center, spacing: 0) {
                if visible.isEmpty {
                    uiCaption(L("已隐藏全部磁贴，点击下方磁贴即可恢复"))
                        .erasedFlexFrame(maxWidth: .infinity)
                        .erasedPadding(.vertical, 28)
                        .erasedFlexFrame(maxWidth: previewMaxWidth)
                        .cardSurface(
                            radius: 12,
                            fill: primaryInk(0.025),
                            stroke: primaryInk(0.09),
                            lineWidth: 0.7
                        )
                } else {
                    let renderedRows = expandedRows ? rows : Array(rows.prefix(1))
                    // The category mounts one row first. Measure the remaining rows
                    // together so the card animates to its actual height.
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(renderedRows) { row in
                            switch row {
                            case .full(let tile):
                                flippableTileSlot(tile, wide: true, visible: visible)
                            case .pair(let left, let right):
                                erasedHStack(alignment: .top, spacing: 8) {
                                    flippableTileSlot(left, wide: false, visible: visible)
                                        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                                    if let right {
                                        flippableTileSlot(right, wide: false, visible: visible)
                                            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                                    } else {
                                        emptyHalfSlot(after: left, hidden: hidden)
                                            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                }
                                .erasedFixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .erasedPadding(7)
                    .erasedFlexFrame(maxWidth: previewMaxWidth)
                    .cardSurface(
                        radius: 13,
                        fill: primaryInk(0.03),
                        stroke: primaryInk(0.09),
                        lineWidth: 0.7
                    )
                    .onTapGesture {
                        if flippedID != nil { setFlipped(nil) }
                    }
                }
            }
            .erasedFlexFrame(maxWidth: .infinity)

            if expandedRows && (!hidden.isEmpty || dropTargetID != nil) {
                hiddenTilesTray(hidden)
            }
        }
        .onChange(of: draft.reloadRevision) { _, _ in
            flippedID = nil
            dropTargetID = nil
            if !undoStack.isEmpty { undoStack.removeAll() }
        })
    }

    @inline(never)
    private func emptyHalfSlot(after left: Config.Panel.Tile, hidden: [Config.Panel.Tile]) -> AnyView {
        let slotID = "empty:\(left.id)"
        let targeted = dropTargetID == slotID
        let leftMeta = TickerMeta.card(left.id)
        let halfCandidates = hidden.filter { Config.Panel.Tile.allowsHalfWidth($0.id) }

        return AnyView(ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(targeted ? accentInk(0.08) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: targeted ? 1.2 : 0.9, dash: [4, 4]))
                        .foregroundStyle(targeted ? accentInk(0.75) : primaryInk(0.11))
                )
            Menu {
                if Config.Panel.Tile.allowsHalfWidth(left.id) {
                    Button {
                        setSpan(left.id, 2)
                    } label: {
                        Label(L("将「%@」改为通栏", leftMeta.title), systemImage: "arrow.left.and.right")
                    }
                }
                if !halfCandidates.isEmpty {
                    Divider()
                    ForEach(halfCandidates) { candidate in
                        let meta = TickerMeta.card(candidate.id)
                        Button {
                            _ = insertTile(candidate.id, after: left.id)
                        } label: {
                            Label(L("补入「%@」", meta.title), systemImage: meta.icon)
                        }
                    }
                }
            } label: {
                erasedVStack(spacing: 4) {
                    Image(systemName: "plus.circle.dashed")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    Text(L("填补空位"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.6))
                }
                .padding(horizontal: 12, vertical: 8)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: .infinity)
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first, dragged != left.id else { return false }
            dropTargetID = nil
            return insertTile(dragged, after: left.id)
        } isTargeted: { inside in
            if inside {
                dropTargetID = slotID
            } else if dropTargetID == slotID {
                dropTargetID = nil
            }
        }
        .help(L("拖入磁贴，或点击快速补齐空位")))
    }

    @inline(never)
    private func flippableTileSlot(
        _ tile: Config.Panel.Tile,
        wide: Bool,
        visible: [Config.Panel.Tile]
    ) -> AnyView {
        let meta = TickerMeta.card(tile.id)
        let isFlipped = flippedID == tile.id

        return AnyView(
            FlippablePreviewTileCard(
                tileNamespace: tileNamespace,
                tile: tile,
                meta: meta,
                wide: wide,
                flipped: isFlipped,
                dropTargeted: dropTargetID == tile.id,
                previewSamples: previewSamples,
                canMoveEarlier: visible.first?.id != tile.id,
                canMoveLater: visible.last?.id != tile.id,
                onFlip: { setFlipped(isFlipped ? nil : tile.id) },
                onSelectStyle: { setStyle(tile.id, $0) },
                onSelectSpan: { setSpan(tile.id, $0) },
                onMoveEarlier: { moveVisibleTile(tile.id, delta: -1) },
                onMoveLater: { moveVisibleTile(tile.id, delta: 1) },
                onHide: { setVisible(tile.id, false) }
            )
            .settingsReorderable(
                id: tile.id,
                payload: tile.id,
                dragTitle: meta.title,
                dragIcon: meta.icon,
                elevated: isFlipped,
                fixVertical: wide,
                dropTarget: $dropTargetID,
                allPayloads: { tiles.map(\.id) },
                onMove: { moveTile(from: $0, to: $1, in: tiles) }
            )
            .matchedGeometryEffect(id: tile.id, in: tileNamespace)
        )
    }

    @inline(never)
    private func hiddenTilesTray(_ hidden: [Config.Panel.Tile]) -> AnyView {
        let trayID = "tray:hidden"
        let targeted = dropTargetID == trayID
        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            erasedHStack(spacing: 5) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(targeted ? Color.accentColor : .secondary)
                uiText(targeted ? L("松开隐藏此磁贴") : L("已隐藏的磁贴"), size: 11, weight: .semibold, style: targeted ? .primary : .secondary)
                StatusPill(text: "\(hidden.count)", color: targeted ? .accentColor : .secondary)
                Spacer(minLength: 4)
                uiCaption(L("点击或拖拽添加到布局"), small: true, style: .tertiary)
            }
            if !hidden.isEmpty {
                FlowChipRow(spacing: 6) {
                    ForEach(hidden) { tile in
                        let meta = TickerMeta.card(tile.id)
                        erasedHStack(spacing: 4) {
                            uiIcon(meta.icon, size: 10, weight: .semibold, color: .secondary)
                            uiText(L("+ %@", meta.title), size: 10.5, weight: .medium, style: .secondary, lineLimit: 1)
                        }
                        .padding(horizontal: 7, vertical: 3.5)
                        .erasedCapsuleSurface(fill: primaryInk(0.055), stroke: primaryInk(0.10))
                        .erasedContentRect()
                        .onTapGesture {
                            setVisible(tile.id, true)
                        }
                        .accessibilityAddTraits(.isButton)
                        .draggable(tile.id) {
                            settingsDragPill(meta.title, icon: meta.icon)
                        }
                    }
                }
            }
        }
        .padding(9)
        .cardSurface(
            radius: 10,
            fill: targeted ? accentInk(0.08) : primaryInk(0.025),
            stroke: targeted ? accentInk(0.65) : primaryInk(0.07),
            lineWidth: targeted ? 1.1 : 0.6
        )
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first,
                  let found = tiles.first(where: { $0.id == dragged && !$0.hidden }) else { return false }
            dropTargetID = nil
            setVisible(found.id, false)
            return true
        } isTargeted: { inside in
            if inside {
                dropTargetID = trayID
            } else if dropTargetID == trayID {
                dropTargetID = nil
            }
        })
    }
}

// MARK: - 3D Flippable Live Tile Card

// Keep live hardware refreshes scoped inside each tile face so drag/flip state stays smooth.
private struct TilePreviewFace: View, Equatable {
    let tile: Config.Panel.Tile
    let wide: Bool
    let previewSamples: PreviewSampleModel
    let bluetoothAuthState: OverviewExtras.BluetoothAuthState
    let language: AppLanguage.Resolved

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tile == rhs.tile
            && lhs.wide == rhs.wide
            && lhs.bluetoothAuthState == rhs.bluetoothAuthState
            && lhs.language == rhs.language
            && lhs.previewSamples === rhs.previewSamples
    }

    var body: AnyView {
        TilePreviewFixture.shared.tileView(tile, wide: wide, live: previewSamples)
    }
}

private struct FlippablePreviewTileCard: View {
    let tileNamespace: Namespace.ID
    let tile: Config.Panel.Tile
    let meta: CardMeta
    let wide: Bool
    let flipped: Bool
    let dropTargeted: Bool
    let previewSamples: PreviewSampleModel
    let canMoveEarlier: Bool
    let canMoveLater: Bool
    let onFlip: () -> Void
    let onSelectStyle: (PanelTileStyle) -> Void
    let onSelectSpan: (Int) -> Void
    let onMoveEarlier: () -> Void
    let onMoveLater: () -> Void
    let onHide: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let styles = flipped ? PanelTileStyle.supported(for: tile.id) : []
        let flippedMinHeight: CGFloat? = {
            guard flipped else { return nil }
            switch tile.id {
            case "system": return 42
            case "processes": return 126
            case "battery": return wide ? 92 : 114
            case "bluetooth": return 86
            default:
                if !wide && styles.count >= 5 { return 132 }
                return !wide && styles.count >= 4 ? 122 : 112
            }
        }()

        return erasedZStack {
            if flipped {
                backFace(styles: styles)
                    .erasedTransition(flipTransition(angle: -180))
            } else {
                frontFace.erasedTransition(flipTransition(angle: 180))
            }
        }
        .erasedFlexFrame(maxWidth: .infinity, minHeight: flippedMinHeight, maxHeight: .infinity)
        .erasedOnHover { hovered = $0 }
    }

    private func flipTransition(angle: Double) -> AnyTransition {
        if reduced { return .opacity }
        return .modifier(active: TileFlipFaceModifier(angle: angle), identity: TileFlipFaceModifier(angle: 0))
    }

    private var bluetoothNeedsAuth: Bool {
        tile.id == "bluetooth" && OverviewExtras.needsBluetoothAuthorization(for: previewSamples.bluetoothAuthState)
    }

    private func requestBluetoothAuthorization() {
        let current = OverviewExtras.bluetoothAuthState
        previewSamples.bluetoothAuthState = current
        if current == .notDetermined {
            let samples = previewSamples
            overviewExtrasQueue.async {
                var bt = OverviewExtras.scanBluetoothBatteries(requestPermission: true)
                bt.sort { ($0.minPercent, $0.name) < ($1.minPercent, $1.name) }
                let nextAuth = OverviewExtras.bluetoothAuthState
                DispatchQueue.main.async {
                    samples.bluetoothAuthState = nextAuth
                    if samples.isTilesPreviewActive { samples.tileBluetooth = bt }
                }
            }
        } else if current != .allowed {
            OverviewExtras.openBluetoothPrivacySettings()
        }
    }

    @inline(never)
    private var frontFace: AnyView {
        let needsBtAuth = bluetoothNeedsAuth
        let btDenied = previewSamples.bluetoothAuthState == .denied || previewSamples.bluetoothAuthState == .restricted
        return AnyView(TilePreviewFace(
            tile: tile,
            wide: wide,
            previewSamples: previewSamples,
            bluetoothAuthState: previewSamples.bluetoothAuthState,
            language: L10n.resolved
        )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        dropTargeted
                            ? accentInk(0.8)
                            : accentInk(hovered ? 0.42 : 0),
                        lineWidth: dropTargeted ? 1.5 : 1.0
                    )
                    .allowsHitTesting(false)
            )
            .overlay(alignment: .bottomLeading) {
                if needsBtAuth && !flipped {
                    ActionButton(
                        title: btDenied ? L("前往系统设置") : L("授权蓝牙"),
                        icon: btDenied ? "gearshape" : "dot.radiowaves.left.and.right",
                        mini: true,
                        action: requestBluetoothAuthorization
                    )
                    .padding(.leading, 10)
                    .padding(.bottom, 9)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if hovered && !flipped {
                    erasedHStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(L("翻转设置"))
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(horizontal: 6, vertical: 2.5)
                    .background(
                        CapsuleSurface(
                            fill: Color(nsColor: .windowBackgroundColor).opacity(0.92),
                            stroke: accentInk(0.35)
                        )
                    )
                    .padding(6)
                    .allowsHitTesting(false)
                    .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
            .onTapGesture(perform: onFlip)
            .accessibilityAddTraits(.isButton)
            .help(L("拖拽排序，点击翻转设置"))
            .accessibilityLabel(meta.title)
            .accessibilityHint(L("翻转设置"))
            .contextMenu {
                TileLayoutMenu(
                    tile: tile,
                    canMoveEarlier: canMoveEarlier,
                    canMoveLater: canMoveLater,
                    onSelectStyle: onSelectStyle,
                    onSelectSpan: onSelectSpan,
                    onMoveEarlier: onMoveEarlier,
                    onMoveLater: onMoveLater,
                    onHide: onHide
                )
            })
    }

    @inline(never)
    private func backFace(styles: [PanelTileStyle]) -> AnyView {
        let canResize = Config.Panel.Tile.allowsHalfWidth(tile.id)

        let fixed = tile.id == "system"
        return AnyView(SurfaceCard(padding: 9, cornerRadius: 11) {
            erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 5) {
                    erasedPlainButton(action: onFlip) {
                        erasedHStack(spacing: 5) {
                            uiIcon(meta.icon, size: 11, weight: .semibold, color: meta.tint)
                            uiText(meta.title, size: 11.5, weight: .semibold, lineLimit: 1)
                            if fixed {
                                uiText(L("固定布局"), size: 10, style: .tertiary, lineLimit: 1)
                            } else if wide && !meta.subtitle.isEmpty {
                                uiText(meta.subtitle, size: 10, style: .tertiary, lineLimit: 1)
                            }
                            Spacer(minLength: 4)
                        }
                        .erasedContentRect()
                    }
                    if fixed { backOrderAndHideControls }
                    doneFlipButton
                }

                if styles.count > 1 {
                    let current = tile.resolvedStyle
                    FlowChipRow(spacing: 4, constrainWidth: true) {
                        ForEach(styles) { style in
                            FilterChipButton(
                                title: style.title,
                                icon: style.icon,
                                active: current == style,
                                compact: true
                            ) {
                                onSelectStyle(style)
                            }
                        }
                    }
                } else if bluetoothNeedsAuth {
                    let isDenied = previewSamples.bluetoothAuthState == .denied || previewSamples.bluetoothAuthState == .restricted
                    ActionButton(
                        title: isDenied ? L("前往系统设置") : L("授权蓝牙"),
                        icon: isDenied ? "gearshape" : "dot.radiowaves.left.and.right",
                        mini: true,
                        action: requestBluetoothAuthorization
                    )
                } else if !fixed {
                    uiText(L("此磁贴使用专用布局"), size: 10.5, style: .secondary)
                }

                if !fixed {
                    Spacer(minLength: 0)

                    FlowChipRow(spacing: 4, constrainWidth: true) {
                        if canResize {
                            spanSegmentedControl
                        } else {
                            StatusPill(text: L("通栏"), color: .secondary)
                        }
                        backOrderAndHideControls
                    }
                }
            }
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(accentInk(0.48), lineWidth: 1.1)
        ))
    }

    @inline(never)
    private var spanSegmentedControl: AnyView {
        erasedHStack(spacing: 1) {
            spanOption(title: L("半宽"), active: !wide) {
                onSelectSpan(1)
            }
            spanOption(title: L("通栏"), active: wide) {
                onSelectSpan(2)
            }
        }
        .erasedPadding(1.5)
        .background(SegmentSurface(radius: 6))
        .erasedFixedSize(horizontal: true, vertical: false)
    }

    @inline(never)
    private func spanOption(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        erasedPlainButton(action: action) {
            uiText(title, size: 10, weight: active ? .semibold : .medium, color: active ? .accentColor : .secondary)
                .animation(nil, value: wide)
                .erasedFrame(width: 33, height: 17)
                .background {
                    if active {
                        SegmentSurface(radius: 4.5, selected: true)
                            .shadow(color: .black.opacity(0.07), radius: 1, y: 0.5)
                            .matchedGeometryEffect(id: "span:\(tile.id)", in: tileNamespace)
                    }
                }
                .erasedContentRect()
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @inline(never)
    private var doneFlipButton: AnyView {
        AnyView(Button(action: onFlip) {
            erasedHStack(spacing: 2.5) {
                uiIcon("checkmark", size: 8.5, weight: .bold, color: .accentColor)
                uiText(L("完成"), size: 10, weight: .semibold, color: .accentColor)
            }
            .padding(horizontal: 6, vertical: 2.5)
            .erasedCapsuleSurface(fill: accentInk(0.14), stroke: accentInk(0.32))
            .erasedFixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(TactilePressStyle(scale: 0.96))
        .erasedHelp(L("翻转回预览")))
    }

    @inline(never)
    private var backOrderAndHideControls: AnyView {
        erasedHStack(spacing: 1) {
            EditorIconButton(systemName: "chevron.up", help: L("前移"), disabled: !canMoveEarlier, action: onMoveEarlier)
            EditorIconButton(systemName: "chevron.down", help: L("后移"), disabled: !canMoveLater, action: onMoveLater)
            EditorIconButton(systemName: "eye.slash", help: L("隐藏此磁贴"), destructive: true, action: onHide)
        }
        .erasedFixedSize(horizontal: true, vertical: false)
    }
}

private struct TileFlipFaceModifier: ViewModifier, Animatable {
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(abs(angle) < 90 ? 1 : 0)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.42)
    }
}
