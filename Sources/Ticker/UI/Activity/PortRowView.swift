import AppKit
import SwiftUI

struct PortSubView: View {
    @Bindable var model: PortsModel
    var windowMode: Bool = false
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView((windowMode ? windowBody : popoverBody)
            .onDisappear { model.clearCopiedFeedback() })
    }

    @inline(never)
    private var actionBanners: AnyView {
        AnyView(ProcessActionBannersView(
            state: $model.processAction,
            detail: L("该进程的全部网络连接将被关闭。"),
            reduced: reduced,
            onRescan: model.onRescan
        ))
    }

    private var footerScopeText: String {
        L("仅显示当前用户 %@ 的端口", ProcessIconCache.currentUserName)
    }

    @inline(never)
    private var popoverBody: AnyView {
        activityPopoverShell(
            placeholder: L("搜索进程、PID 或 port:3000"),
            query: $model.filters.query,
            toolbar: toolbarControls(compact: true),
            list: AnyView(PortList(model: model, reduced: reduced)),
            actionBanners: actionBanners,
            footerText: footerScopeText,
            paused: model.isPaused,
            reduced: reduced
        )
    }

    private func handleWindowEscape() -> Bool {
        activityHandleWindowEscape(
            hasConfirmation: model.processAction.confirmation != nil,
            hasQuery: !model.filters.query.isEmpty,
            hasSelection: model.selection != nil,
            searchFocused: searchFocused,
            reduced: reduced,
            cancelConfirmation: { model.processAction.cancel() },
            clearQuery: { model.filters.query = "" },
            clearSelection: { model.selection = nil },
            blurSearch: { searchFocused = false }
        )
    }

    @inline(never)
    private var windowBody: AnyView {
        activityWindowShell(
            toolbar: toolbarControls(compact: false),
            table: AnyView(WindowPortTable(model: model, reduced: reduced)),
            inspector: AnyView(WindowPortInspector(model: model, reduced: reduced)),
            actionBanners: actionBanners,
            footerText: footerScopeText,
            paused: model.isPaused,
            reduced: reduced,
            onFocusSearch: { searchFocused = true },
            onRefresh: { model.rescanNow() },
            onEscape: { handleWindowEscape() },
            onMoveSelection: {
                activityMoveWindowSelection(
                    items: model.visibleRows,
                    selection: model.selection,
                    delta: $0,
                    reduced: reduced,
                    highlight: { model.highlight($0) }
                )
            }
        )
    }

    private func filterChip(
        _ title: String,
        icon: String? = nil,
        active: Bool,
        compact: Bool,
        mutate: @escaping () -> Void
    ) -> FilterChipButton {
        FilterChipButton(title: title, icon: icon, active: active, compact: compact) {
            withAnimation(PanelMotion.standard(reduced: reduced), mutate)
        }
    }

    @inline(never)
    private func filterChips(compact: Bool) -> AnyView {
        AnyView(HStack(spacing: compact ? 3 : 4) {
            filterChip(L("监听"), icon: "antenna.radiowaves.left.and.right", active: model.filters.listening, compact: compact) {
                model.filters.listening.toggle()
            }
            filterChip(L("连接"), icon: "link", active: model.filters.established, compact: compact) {
                model.filters.established.toggle()
            }
            filterChip(L("开发"), icon: "hammer", active: model.filters.devOnly, compact: compact) {
                model.filters.devOnly.toggle()
            }
            Capsule()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: compact ? 12 : 14)
                .padding(.horizontal, compact ? 1 : 2)
            filterChip("TCP", active: model.filters.transport == .tcp, compact: compact) {
                model.filters.transport = model.filters.transport == .tcp ? .all : .tcp
            }
            filterChip("UDP", active: model.filters.transport == .udp, compact: compact) {
                model.filters.transport = model.filters.transport == .udp ? .all : .udp
            }
        })
    }

    @inline(never)
    private func toolbarControls(compact: Bool) -> AnyView {
        AnyView(HStack(spacing: compact ? 3 : 8) {
            if !compact {
                searchFieldBar(
                    placeholder: L("搜索进程、PID 或 port:3000"),
                    text: $model.filters.query,
                    reduced: reduced,
                    focusBinding: $searchFocused
                )
                .frame(minWidth: 180, maxWidth: 240)
            }
            filterChips(compact: compact)
            Spacer(minLength: compact ? 2 : 6)
            ActivityToolbarTrailing(countText: "\(model.visibleCount)", isPaused: $model.isPaused) {
                model.rescanNow()
            }
        })
    }

}

private extension PortRow {
    var transportColor: Color {
        transport.hasPrefix("UDP") ? .purple : .blue
    }

    var listenerScopeSuffix: String {
        PortsModel.isListener(self) ? " · " + PortScanner.bindScope(for: localAddress) : ""
    }
}

private struct PortList: View {
    let model: PortsModel
    let reduced: Bool
    @State private var hoverTracker = ScrollRowHoverTracker()

    @inline(never)
    private func listRows() -> AnyView {
        AnyView(LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(model.visibleRows) { row in
                let expanded = model.selection == row.id
                PortRowCard(
                    row: row,
                    expanded: expanded,
                    directory: expanded ? model.directory : "",
                    commandLine: expanded ? model.commandLine : "",
                    processRSS: expanded ? model.processRSS : 0,
                    copiedField: expanded ? model.copiedField : nil,
                    busy: expanded && model.processAction.isBusy,
                    hoverTracker: hoverTracker,
                    onToggle: {
                        model.freezeForDisclosure(reduced: reduced)
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            model.select(row)
                        }
                    },
                    onCopy: { text, field in model.copy(text, field: field) },
                    onOpenBrowser: { model.openInBrowser(row) },
                    onReveal: { model.revealInFinder(row.path) },
                    onEnd: { model.requestEnd(row) }
                )
                .equatable()
                .zIndex(expanded ? 2 : 0)
                .transition(.opacity)
            }
        }
        .animation(PanelMotion.reorder(reduced: reduced), value: model.processAction.removalRevision)
        .animation(PanelMotion.reorder(reduced: reduced), value: model.filters))
    }

    @inline(never)
    var body: AnyView {
        AnyView(activityPopoverListContainer(
            isEmpty: model.visibleRows.isEmpty,
            emptyTransition: PanelMotion.card(reduced: reduced),
            emptyAnimation: PanelMotion.standard(reduced: reduced),
            hoverTracker: hoverTracker,
            onScrollingChanged: { [weak model] scrolling in model?.setScrolling(scrolling) },
            empty: { AnyView(emptyPortState(model: model, reduced: reduced).id(model.emptyKind)) },
            content: { listRows() }
        )
        .animation(PanelMotion.quick(reduced: reduced), value: model.emptyKind))
    }
}

private struct PortRowIcon: View, Equatable {
    let name: String
    let path: String

    var body: some View {
        let _ = ProcessIconCache.shared.revision
        ProcessIconView(icon: ProcessIconCache.shared.icon(name: name, path: path))
    }
}

private struct PortRowCard: View, Equatable {
    let row: PortRow
    let expanded: Bool
    let directory: String
    let commandLine: String
    let processRSS: UInt64
    let copiedField: String?
    let busy: Bool
    let hoverTracker: ScrollRowHoverTracker
    let onToggle: () -> Void
    let onCopy: (String, String) -> Void
    let onOpenBrowser: () -> Void
    let onReveal: () -> Void
    let onEnd: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
            && lhs.expanded == rhs.expanded
            && (!lhs.expanded || (
                lhs.directory == rhs.directory
                && lhs.commandLine == rhs.commandLine
                && lhs.processRSS == rhs.processRSS
                && lhs.copiedField == rhs.copiedField
                && lhs.busy == rhs.busy
            ))
    }

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var isProtected: Bool {
        Killer.isProtected(pid: row.pid, start: row.start)
    }

    @inline(never)
    private func headerIdentity(isListener: Bool, scopeSuffix: String) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 1.5) {
            Text(row.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            HStack(spacing: 4) {
                Circle()
                    .fill(isListener ? Color.green : Color.blue)
                    .frame(width: 5, height: 5)
                Text("PID \(row.pid) · \(row.state)\(scopeSuffix)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        })
    }

    @inline(never)
    private var headerTrailing: AnyView {
        AnyView(HStack(spacing: 8) {
            StatusPill(text: row.transport, color: row.transportColor)
            Text(":\(row.localPort)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .frame(minWidth: 50, alignment: .trailing)

            Image(systemName: "chevron.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(hovered ? .secondary : .tertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .animation(PanelMotion.snappy(reduced: reduced), value: expanded)
        })
    }

    @inline(never)
    private var headerContent: AnyView {
        let isListener = PortsModel.isListener(row)
        return AnyView(HStack(spacing: 8) {
            PortRowIcon(name: row.name, path: row.path)
                .equatable()
            headerIdentity(isListener: isListener, scopeSuffix: row.listenerScopeSuffix)
            Spacer(minLength: 6)
            headerTrailing
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .contentShape(Rectangle()))
    }

    @inline(never)
    var body: AnyView {
        AnyView(CardBox(
            radius: 9,
            fill: expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.88) : (hovered ? Color(nsColor: .controlBackgroundColor).opacity(0.75) : Color(nsColor: .controlBackgroundColor).opacity(0.58)),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.13 : 0.08)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: onToggle) { headerContent }
                    .buttonStyle(.plain)

                expandableCardDrawer(isExpanded: expanded, radius: 9, padding: 9, freezeOnCollapse: true) {
                    expandedDetails
                }
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: hovered)
        .onScrollRowHover(hoverTracker, id: row.id, isHovered: $hovered))
    }

    @inline(never)
    private func actionBar(browserURL: URL?) -> AnyView {
        let endView = activityInspectorEndAction(isProtected: isProtected, busy: busy, compact: true, action: onEnd)
        return AnyView(HStack(spacing: 6) {
            if let browserURL {
                ActionButton(title: L("打开网页"), icon: "safari", action: onOpenBrowser)
                    .help(browserURL.absoluteString)
            }
            if !row.path.isEmpty {
                ActionButton(title: L("在访达中显示"), icon: "folder", action: onReveal)
            }
            Spacer()
            endView
        }
        .padding(.top, 2))
    }

    @inline(never)
    private var endpointDetails: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 6) {
            detailLine(L("本地端点"), value: row.localEndpoint, copyKey: "local")
            if row.remotePort != 0 {
                detailLine(L("远程端点"), value: row.remoteEndpoint, copyKey: "remote")
            }
            if processRSS > 0 {
                detailLine(L("内存占用"), value: MetricFormat.display("mem.used", Double(processRSS)), copyKey: nil)
            }
        })
    }

    @inline(never)
    private var expandedDetails: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 6) {
            endpointDetails
            activityCompactProcessDetails(
                commandLine: commandLine,
                directory: directory,
                path: row.path,
                copiedField: copiedField,
                reduced: reduced,
                onCopy: onCopy
            )
            actionBar(browserURL: PortsModel.browserURL(for: row))
        })
    }

    private func detailLine(_ title: String, value: String, copyKey: String?) -> AnyView {
        processDetailLine(title: title, value: value, copyKey: copyKey, copiedField: copiedField, reduced: reduced, onCopy: onCopy)
    }
}

// MARK: - Window-Mode Port Table Row & Inspector

private struct WindowPortRow: View, Equatable {
    let row: PortRow
    let selected: Bool
    let hoverTracker: ScrollRowHoverTracker
    let onSelect: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.selected == rhs.selected
    }

    @inline(never)
    private var nameColumn: AnyView {
        AnyView(HStack(spacing: 8) {
            PortRowIcon(name: row.name, path: row.path)
                .equatable()
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("PID \(row.pid)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading))
    }

    @inline(never)
    private func stateColumn(isListener: Bool, scopeSuffix: String) -> AnyView {
        AnyView(HStack(spacing: 5) {
            Circle()
                .fill(isListener ? Color.green : Color.blue)
                .frame(width: 5.5, height: 5.5)
            Text(row.state + scopeSuffix)
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: 144, alignment: .leading))
    }

    @inline(never)
    private var portBadge: AnyView {
        AnyView(Text(":" + String(row.localPort))
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(selected ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .frame(width: 74, alignment: .trailing))
    }

    @inline(never)
    var body: AnyView {
        let isListener = PortsModel.isListener(row)
        return AnyView(Button(action: onSelect) {
            HStack(spacing: 10) {
                nameColumn
                stateColumn(isListener: isListener, scopeSuffix: row.listenerScopeSuffix)
                StatusPill(text: row.transport, color: row.transportColor)
                    .frame(width: 48, alignment: .center)
                portBadge
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .background(WindowRowBackground(selected: selected, hovered: hovered))
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onScrollRowHover(hoverTracker, id: row.id, isHovered: $hovered))
    }
}

@MainActor
private func emptyPortState(model: PortsModel, reduced: Bool) -> EmptyStateView {
    let hasFilter = model.filters != .all
    return EmptyStateView(
        icon: model.filters.devOnly ? "hammer" : (model.filters.query.isEmpty ? "network.slash" : "magnifyingglass"),
        title: model.emptyMessage,
        detail: model.filters.devOnly ? L("自动识别开发服务与自定义监听，过滤系统及临时回环端口") : (model.filters.query.isEmpty ? L("可切换筛选或检查排除端口") : L("支持进程名、路径、PID 或 port:3000 / port:10000-20000")),
        actionTitle: hasFilter ? L("显示全部") : nil,
        action: hasFilter ? {
            withAnimation(PanelMotion.standard(reduced: reduced)) { model.filters = .all }
        } : nil
    )
}

private struct WindowPortTable: View {
    let model: PortsModel
    let reduced: Bool
    @State private var hoverTracker = ScrollRowHoverTracker()

    @inline(never)
    private var headerRow: AnyView {
        AnyView(HStack(spacing: 10) {
            sortableHeader(L("进程 / 服务"), column: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            sortableHeader(L("状态 / 地址"), column: .state, alignment: .leading)
                .frame(width: 144, alignment: .leading)
            sortableHeader(L("协议"), column: .transport, alignment: .center)
                .frame(width: 48, alignment: .center)
            sortableHeader(L("端口"), column: .port, alignment: .trailing)
                .frame(width: 74, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6.5))
    }

    @inline(never)
    private func tableRows() -> AnyView {
        AnyView(LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(model.visibleRows) { row in
                WindowPortRow(
                    row: row,
                    selected: model.selection == row.id,
                    hoverTracker: hoverTracker,
                    onSelect: {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            model.select(row)
                        }
                    }
                )
                .equatable()
                .id(row.id)
                .transition(.opacity)
            }
        }
        .animation(PanelMotion.reorder(reduced: reduced), value: model.processAction.removalRevision)
        .animation(PanelMotion.reorder(reduced: reduced), value: model.filters)
        .animation(PanelMotion.reorder(reduced: reduced), value: model.sortRevision))
    }

    @inline(never)
    var body: AnyView {
        AnyView(activityWindowTableContainer(
            header: headerRow,
            isEmpty: model.visibleRows.isEmpty,
            emptyTransition: PanelMotion.card(reduced: reduced),
            emptyAnimation: PanelMotion.standard(reduced: reduced),
            selection: model.selection,
            reduced: reduced,
            hoverTracker: hoverTracker,
            onScrollingChanged: { [weak model] scrolling in model?.setScrolling(scrolling) },
            empty: { AnyView(emptyPortState(model: model, reduced: reduced).id(model.emptyKind)) },
            content: { tableRows() }
        )
        .animation(PanelMotion.quick(reduced: reduced), value: model.emptyKind))
    }

    private func sortableHeader(_ title: String, column: PortSortColumn, alignment: Alignment) -> WindowSortableColumnHeader {
        WindowSortableColumnHeader(
            title: title,
            active: model.sortColumn == column,
            ascending: model.sortAscending,
            alignment: alignment,
            reduced: reduced
        ) {
            model.toggleSort(column)
        }
    }
}

private struct WindowPortInspector: View {
    let model: PortsModel
    let reduced: Bool

    private var selectedRow: PortRow? {
        guard let sel = model.selection else { return nil }
        return model.visibleRows.first { $0.id == sel }
    }

    private func emptyStats() -> [(title: String, value: String)] {
        let rows = model.visibleRows
        var listening = 0
        var tcpCount = 0
        for row in rows {
            if PortsModel.isListener(row) { listening += 1 }
            if row.transport.hasPrefix("TCP") { tcpCount += 1 }
        }
        return [
            (L("可见端口"), "\(rows.count)"),
            (L("监听"), "\(listening)"),
            (L("连接"), "\(rows.count - listening)"),
            ("TCP / UDP", "\(tcpCount) / \(rows.count - tcpCount)")
        ]
    }

    @inline(never)
    var body: AnyView {
        AnyView(ZStack(alignment: .top) {
            if let row = selectedRow {
                selectedInspector(for: row)
                    .transition(.opacity)
            } else {
                activityInspectorEmptyView(
                    icon: "network",
                    title: L("选择端口查看详情"),
                    detail: L("点击左侧任意端口可查看端点信息、启动命令、打开网页或结束进程"),
                    stats: emptyStats()
                )
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(PanelMotion.standard(reduced: reduced), value: selectedRow?.id))
    }

    @inline(never)
    private func inspectorSubtitle(for row: PortRow) -> AnyView {
        let isListener = PortsModel.isListener(row)
        return AnyView(HStack(spacing: 5) {
            StatusPill(text: row.transport, color: row.transportColor)
            Text(":\(row.localPort)")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
            Circle()
                .fill(isListener ? Color.green : Color.blue)
                .frame(width: 5.5, height: 5.5)
            Text(row.state)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        })
    }

    @inline(never)
    private func inspectorHeader(for row: PortRow) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 11) {
            activityInspectorTitleRow(
                icon: model.icon(for: row),
                title: row.name,
                subtitleSpacing: 3,
                reduced: reduced,
                onClearSelection: { model.selection = nil }
            ) {
                inspectorSubtitle(for: row)
            }
            activityInspectorMetricRow([
                ("PID", String(row.pid), .primary),
                (L("内存占用"), model.processRSS > 0 ? MetricFormat.display("mem.used", Double(model.processRSS)) : "—", .primary)
            ], spacing: 8)
        })
    }

    @inline(never)
    private func inspectorBody(for row: PortRow) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 11) {
            activityInspectorDetailBlock(
                title: L("本地端点"), value: row.localEndpoint, copyKey: "local",
                copiedField: model.copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) }
            )
            if row.remotePort != 0 {
                activityInspectorDetailBlock(
                    title: L("远程端点"), value: row.remoteEndpoint, copyKey: "remote",
                    copiedField: model.copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) }
                )
            }
            activityInspectorProcessDetails(
                commandLine: model.commandLine, directory: model.directory, path: row.path,
                copiedField: model.copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) }
            )
        })
    }

    @inline(never)
    private func inspectorFooter(for row: PortRow) -> AnyView {
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        let busy = model.processAction.isBusy
        return AnyView(VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let browserURL = PortsModel.browserURL(for: row) {
                    ActionButton(title: L("打开网页"), icon: "safari") { model.openInBrowser(row) }
                        .help(browserURL.absoluteString)
                }
                if !row.path.isEmpty {
                    ActionButton(title: L("在访达中显示"), icon: "folder") { model.revealInFinder(row.path) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 4)
                activityInspectorEndAction(isProtected: isProtected, busy: busy) { model.requestEnd(row) }
            }
        })
    }

    @inline(never)
    private func selectedInspector(for row: PortRow) -> AnyView {
        activityInspectorScaffold(
            header: inspectorHeader(for: row),
            body: inspectorBody(for: row),
            footer: inspectorFooter(for: row)
        )
    }
}
