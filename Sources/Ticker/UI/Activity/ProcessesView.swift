import AppKit
import SwiftUI

struct ProcessesSubView: View {
    @Bindable var model: ProcessesModel
    var windowMode: Bool = false
    @Namespace private var sortNamespace
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView((windowMode ? windowBody : popoverBody)
            .onAppear { model.resumeSearchPathResolutionIfNeeded() }
            .onDisappear {
                model.clearCopiedFeedback()
                model.suspendPathWork()
            })
    }

    @inline(never)
    private var actionBanners: AnyView {
        AnyView(ProcessActionBannersView(
            state: $model.processAction,
            detail: L("该进程及其占用资源将被终止。"),
            reduced: reduced,
            onRescan: model.onRescan,
            onConfirm: { model.confirmAction() },
            onForce: { model.requestForceAction() }
        ))
    }

    @inline(never)
    private var popoverBody: AnyView {
        activityPopoverShell(
            placeholder: L("搜索进程名、路径或 PID"),
            query: $model.query,
            toolbar: toolbarControls(compact: true),
            list: AnyView(ProcessList(model: model, reduced: reduced)),
            actionBanners: actionBanners,
            footerText: footerScopeText,
            paused: model.isPaused,
            reduced: reduced
        )
    }

    private var footerScopeText: String {
        (model.activeSortColumn == .name || model.activeSortColumn == .pid || model.displayLimit == 0)
            ? L("仅显示当前用户 %@ 的全部进程", ProcessIconCache.currentUserName)
            : L("仅显示当前用户 %@ 的前 %d 项进程", ProcessIconCache.currentUserName, model.displayLimit)
    }

    private func handleWindowEscape() -> Bool {
        activityHandleWindowEscape(
            hasConfirmation: model.processAction.confirmation != nil,
            hasQuery: !model.query.isEmpty,
            hasSelection: model.selection != nil,
            searchFocused: searchFocused,
            reduced: reduced,
            cancelConfirmation: { model.processAction.cancel() },
            clearQuery: { model.query = "" },
            clearSelection: { model.selection = nil },
            blurSearch: { searchFocused = false }
        )
    }

    @inline(never)
    private var windowBody: AnyView {
        activityWindowShell(
            toolbar: windowToolbar,
            table: AnyView(WindowProcessTable(model: model, reduced: reduced)),
            inspector: AnyView(WindowProcessInspector(model: model, reduced: reduced)),
            actionBanners: actionBanners,
            footerText: footerScopeText,
            paused: model.isPaused,
            reduced: reduced,
            onFocusSearch: { searchFocused = true },
            onRefresh: { model.rescanNow() },
            onEscape: { handleWindowEscape() },
            onMoveSelection: {
                activityMoveWindowSelection(
                    items: model.items,
                    selection: model.selection,
                    delta: $0,
                    reduced: reduced,
                    highlight: { model.highlight($0) }
                )
            }
        )
    }

    @inline(never)
    private var windowToolbar: AnyView {
        erasedHStack(spacing: 10) {
            searchFieldBar(
                placeholder: L("搜索进程名、路径或 PID"),
                text: $model.query,
                reduced: reduced,
                focusBinding: $searchFocused
            )
            .erasedFlexFrame(minWidth: 180, maxWidth: 260)

            toolbarControls(compact: false)
        }
    }

    @inline(never)
    private func sortPicker(compact: Bool) -> AnyView {
        erasedHStack(spacing: 2) {
            ForEach(ProcessSortColumn.pickerCases) { option in
                let active = model.activeSortColumn == option
                erasedPlainButton {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) { model.selectSortColumn(option) }
                } label: {
                    uiText(compact ? option.compactTitle : option.title, size: compact ? 10.5 : 11, weight: active ? .semibold : .medium, color: active ? .primary : .secondary, lineLimit: 1)
                        .padding(horizontal: compact ? 5.5 : 8, vertical: 3.5)
                        .background {
                            if active {
                                SegmentSurface(radius: 6, selected: true)
                                    .shadow(color: .black.opacity(0.07), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "process-sort-pill", in: sortNamespace)
                            }
                        }
                        .erasedContentRect()
                }
            }
        }
        .erasedPadding(2)
        .background(SegmentSurface(radius: 8))
        .erasedMotion(.tactile, reduced: reduced, value: model.activeSortColumn)
    }

    @inline(never)
    private func toolbarControls(compact: Bool) -> AnyView {
        erasedHStack(spacing: compact ? 5 : 10) {
            sortPicker(compact: compact)

            FilterChipButton(title: L("合并同名"), icon: "square.stack.3d.up", active: model.groupByName, compact: compact) {
                withAnimation(PanelMotion.quick(reduced: reduced)) { model.groupByName.toggle() }
            }

            Spacer(minLength: compact ? 4 : 8)

            ActivityToolbarTrailing(
                countText: model.totalProcessCount.map { total in
                    model.visibleProcessCount == total ? "\(total)" : "\(model.visibleProcessCount)/\(total)"
                },
                isPaused: $model.isPaused
            ) {
                model.rescanNow()
            }
        }
    }

}

@MainActor
private func emptyProcessState(model: ProcessesModel, reduced: Bool) -> AnyView {
    EmptyStateView(
        icon: model.query.isEmpty ? "cpu" : "magnifyingglass",
        title: model.totalProcessCount == nil ? L("正在采集进程数据…") : L("没有符合筛选条件的进程"),
        detail: model.totalProcessCount == nil ? L("稍后显示 CPU 与内存占用")
            : model.query.isEmpty ? nil : L("尝试其他关键词"),
        actionTitle: model.query.isEmpty ? nil : L("清空搜索"),
        action: model.query.isEmpty ? nil : {
            withAnimation(PanelMotion.quick(reduced: reduced)) { model.query = "" }
        }
    )
}

private struct ProcessBarScale {
    let column: ProcessSortColumn
    let maxMem: UInt64
    let maxPower: Double
    let maxDiskIO: Double
    let maxWakeups: Double

    @MainActor
    init(model: ProcessesModel) {
        column = model.activeSortColumn
        let extreme = model.sortAscending ? model.items.last : model.items.first
        maxMem = column == .memory ? (extreme?.memoryBytes ?? 0) : 0
        maxPower = column == .power ? (extreme?.powerWatts ?? 0) : 0
        maxDiskIO = column == .diskIO ? (extreme?.diskIOPerSec ?? 0) : 0
        maxWakeups = column == .wakeups ? (extreme?.wakeupsPerSec ?? 0) : 0
    }

    @inline(never)
    func percent(for item: ProcessDisplayItem) -> Int {
        switch column {
        case .cpu: return min(100, Int(item.cpuPercent.rounded()))
        case .memory: return maxMem > 0 ? min(100, Int((Double(item.memoryBytes) / Double(maxMem) * 100).rounded())) : 0
        case .power: return maxPower >= 0.005 ? min(100, Int((item.powerWatts / maxPower * 100).rounded())) : 0
        case .diskIO: return maxDiskIO >= 1 ? min(100, Int((item.diskIOPerSec / maxDiskIO * 100).rounded())) : 0
        case .wakeups: return maxWakeups >= 0.5 ? min(100, Int((item.wakeupsPerSec / maxWakeups * 100).rounded())) : 0
        case .name, .pid: return 0
        }
    }
}

private func parentProcessLabel(ppid: Int32) -> String {
    ppid == 1 ? "launchd (PID 1)" : "PID \(ppid)"
}

private struct WindowProcessTable: View {
    let model: ProcessesModel
    let reduced: Bool
    @ViewState private var hoverTracker = ScrollRowHoverTracker()

    @inline(never)
    private func tableRows(hiding hidden: ProcessSortColumn?) -> AnyView {
        let barScale = ProcessBarScale(model: model)
        return LazyVStack(spacing: 2) {
            ForEach(model.items) { item in
                WindowProcessRow(
                    hidden: hidden,
                    item: item,
                    model: model,
                    selected: model.selection == item.id,
                    sortColumn: barScale.column,
                    barPercent: barScale.percent(for: item),
                    hoverTracker: hoverTracker,
                    onSelect: {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) { model.select(item) }
                    }
                )
                .equatable()
                .id(item.id)
                .erasedTransition()
            }
        }
        .erasedMotion(.reorder, reduced: reduced, value: model.processAction.removalRevision)
        .erasedMotion(.reorder, reduced: reduced, value: model.orderRevision)
        .erasedMotion(.reorder, reduced: reduced, value: model.query)
    }

    @inline(never)
    var body: AnyView {
        AnyView(GeometryReader { geometry in
            let hidden: ProcessSortColumn? = geometry.size.width >= 566 ? nil
                : (model.activeSortColumn == .wakeups ? .diskIO : .wakeups)
            table(hiding: hidden)
        })
    }

    @inline(never)
    private func table(hiding hidden: ProcessSortColumn?) -> AnyView {
        activityWindowTableContainer(
            header: AnyView(WindowProcessTableHeader(model: model, reduced: reduced, hidden: hidden)
                .padding(horizontal: 20, vertical: 6.5)),
            isEmpty: model.items.isEmpty,
            emptyTransition: .opacity,
            emptyAnimation: PanelMotion.quick(reduced: reduced),
            selection: model.selection,
            scrollOnInitialSelection: true,
            reduced: reduced,
            hoverTracker: hoverTracker,
            onScrollingChanged: { [weak model] scrolling in model?.setScrolling(scrolling) },
            empty: { AnyView(emptyProcessState(model: model, reduced: reduced)) },
            content: { tableRows(hiding: hidden) }
        )
    }
}

private struct WindowProcessTableHeader: View {
    let model: ProcessesModel
    let reduced: Bool

    let hidden: ProcessSortColumn?

    private var trailingColumns: [(title: String, column: ProcessSortColumn, width: CGFloat)] {
        [
            (L("PID / 线程"), .pid, 82),
            ("CPU", .cpu, 52),
            (L("内存"), .memory, 64),
            (L("功耗"), .power, 58),
            (L("磁盘 I/O"), .diskIO, 68),
            (L("唤醒/秒"), .wakeups, 54)
        ]
    }

    @inline(never)
    var body: AnyView {
        let cols = trailingColumns.filter { $0.column != hidden }
        return erasedHStack(spacing: 8) {
            sortableHeader(L("进程"), column: .name, alignment: .leading)
                .erasedFlexFrame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
            ForEach(cols.indices, id: \.self) { i in
                sortableHeader(cols[i].title, column: cols[i].column, alignment: .trailing)
                    .erasedFrame(width: cols[i].width, alignment: .trailing)
            }
        }
    }

    private func sortableHeader(_ title: String, column: ProcessSortColumn, alignment: UIAlign) -> WindowSortableColumnHeader {
        WindowSortableColumnHeader(
            title: title,
            active: model.activeSortColumn == column,
            ascending: model.sortAscending,
            alignment: alignment,
            reduced: reduced
        ) {
            model.toggleColumnSort(column)
        }
    }
}

private struct ProcessList: View {
    let model: ProcessesModel
    let reduced: Bool
    @ViewState private var scrollTracker = ScrollRowHoverTracker()

    @inline(never)
    private func listRows() -> AnyView {
        let barScale = ProcessBarScale(model: model)
        let iconRev = (model.iconRevision &<< 32) | (ProcessIconCache.shared.revision & 0xFFFF_FFFF)
        return LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(model.items) { item in
                let expanded = model.selection == item.id
                ProcessRowCard(item: item, model: model, expanded: expanded,
                               sortColumn: barScale.column,
                               barPercent: barScale.percent(for: item),
                               iconRevision: iconRev,
                               directory: expanded ? model.directory : "",
                               commandLine: expanded ? model.commandLine : "",
                               path: expanded ? model.selectedPath : "",
                               copiedField: expanded ? model.copiedField : nil,
                               busy: expanded && model.processAction.isBusy,
                               childCount: expanded && !item.isGroup ? model.childCount(for: item.primary.pid) : 0,
                               parentProcess: expanded && !item.isGroup ? model.parentProcess(for: item.primary) : nil,
                               associatedPorts: expanded && !item.isGroup ? model.associatedPorts : [])
                    .equatable()
                    .zIndex(expanded ? 2 : 0)
                    .erasedTransition()
            }
        }
        .erasedMotion(.reorder, reduced: reduced, value: model.processAction.removalRevision)
        .erasedMotion(.reorder, reduced: reduced, value: model.orderRevision)
    }

    @inline(never)
    var body: AnyView {
        activityPopoverListContainer(
            isEmpty: model.items.isEmpty,
            emptyTransition: .opacity,
            emptyAnimation: PanelMotion.quick(reduced: reduced),
            hoverTracker: scrollTracker,
            onScrollingChanged: { [weak model] scrolling in model?.setScrolling(scrolling) },
            empty: { AnyView(emptyProcessState(model: model, reduced: reduced)) },
            content: { listRows() }
        )
    }
}

@inline(never)
private func processGroupMemberMetrics(
    member: ProcessRow,
    sortColumn: ProcessSortColumn?,
    compact: Bool
) -> AnyView {
    let band = processCPUBand(member.cpuPercent)
    let cpuColor: Color = band == 2 ? .red : band == 1 ? .orange
        : (compact ? (sortColumn == .cpu ? .primary : .secondary) : .primary)
    let fontSize: CGFloat = compact ? 10.5 : 11
    return erasedHStack(spacing: 6) {
        uiText(String(format: "%.1f%%", member.cpuPercent), size: fontSize, weight: (!compact || sortColumn == .cpu || member.cpuPercent >= 20) ? .semibold : .regular, color: cpuColor, monospacedDigit: true)
            .erasedFrame(width: compact ? 44 : 46, alignment: .trailing)
        if compact {
            uiText("·", size: 10, weight: .bold, style: .quaternary)
        }
        uiText(MetricFormat.display("mem.used", Double(member.memoryBytes)), size: fontSize, weight: compact && sortColumn == .memory ? .semibold : .regular, color: compact && sortColumn == .memory ? .primary : .secondary, monospacedDigit: true, lineLimit: 1)
            .erasedFrame(width: compact ? 58 : 60, alignment: .trailing)
    }
}

@inline(never)
private func processGroupMemberAction(
    member: ProcessRow,
    isProtected: Bool,
    busy: Bool,
    compact: Bool,
    onEnd: @escaping (ProcessRow) -> Void
) -> AnyView {
    if isProtected {
        return uiIcon("lock.shield", size: compact ? 10 : 10.5, style: .tertiary)
            .erasedFrame(width: compact ? 14 : 16, alignment: .trailing)
    }
    return Button(role: .destructive) { onEnd(member) } label: {
        uiIcon("xmark.circle", size: compact ? 11 : 11.5, color: .red.opacity(0.85))
            .erasedFrame(width: compact ? 14 : 16, alignment: .trailing)
    }
    .buttonStyle(.plain)
    .erasedDisabled(busy)
    .erasedHelp(L("结束进程…"))
}

@inline(never)
private func processGroupMemberRow(
    member: ProcessRow,
    sortColumn: ProcessSortColumn?,
    busy: Bool,
    compact: Bool,
    onEnd: @escaping (ProcessRow) -> Void
) -> AnyView {
    let isProtected = Killer.isProtected(pid: member.pid, start: member.start)
    let fontSize: CGFloat = compact ? 10.5 : 11
    return erasedHStack(spacing: 6) {
        uiText("PID \(member.pid)", size: fontSize, weight: .medium, style: .secondary, monospacedDigit: true, lineLimit: 1)
        Spacer(minLength: compact ? 8 : 4)
        processGroupMemberMetrics(member: member, sortColumn: sortColumn, compact: compact)
        processGroupMemberAction(member: member, isProtected: isProtected, busy: busy, compact: compact, onEnd: onEnd)
    }
    .padding(horizontal: compact ? 0 : 8, vertical: compact ? 0 : 5.5)
    .erasedRoundedFill(compact ? Color.clear : primaryInk(0.035), radius: 6)
}

@inline(never)
private func processGroupMembersList(
    members: [ProcessRow],
    memberCount: Int,
    sortColumn: ProcessSortColumn?,
    busy: Bool,
    compact: Bool,
    onEnd: @escaping (ProcessRow) -> Void
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: compact ? 5 : 4) {
        ForEach(members) { member in
            processGroupMemberRow(member: member, sortColumn: sortColumn, busy: busy, compact: compact, onEnd: onEnd)
                .erasedTransition()
        }
        if memberCount > 12 {
            uiText(L("另有 %d 个较低占用实例", memberCount - 12), size: 10, style: .tertiary)
        }
    }
}

private struct ProcessRowCard: View, Equatable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sortColumn: ProcessSortColumn
    let barPercent: Int
    let iconRevision: Int
    let directory: String
    let commandLine: String
    let path: String
    let copiedField: String?
    let busy: Bool
    let childCount: Int
    let parentProcess: ProcessRow?
    let associatedPorts: [PortRow]

    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.expanded == rhs.expanded && lhs.sortColumn == rhs.sortColumn
            && lhs.barPercent == rhs.barPercent && lhs.iconRevision == rhs.iconRevision
            && ProcessDisplayItem.visuallyMatches(lhs.item, rhs.item, includeDetail: lhs.expanded, collapsedColumn: lhs.sortColumn)
            && (!lhs.expanded || (lhs.directory == rhs.directory && lhs.commandLine == rhs.commandLine
                && lhs.path == rhs.path && lhs.copiedField == rhs.copiedField && lhs.busy == rhs.busy
                && lhs.childCount == rhs.childCount && lhs.parentProcess == rhs.parentProcess
                && lhs.associatedPorts == rhs.associatedPorts))
    }

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { processCPUBand(item.cpuPercent) }
    private var memoryKey: Int { memoryDisplayKey(item.memoryBytes) }

    @inline(never)
    var body: AnyView {
        CardBox(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(expanded ? 0.88 : 0.58),
            stroke: expanded ? accentInk(0.4) : primaryInk(0.08)
        ) {
            erasedVStack(alignment: .leading, spacing: 0) {
                ProcessRowHeader(item: item, model: model, expanded: expanded,
                                 sortColumn: sortColumn,
                                 barPercent: expanded ? 0 : barPercent,
                                 cpuTenths: cpuTenths, cpuBand: cpuBand, memoryKey: memoryKey,
                                 iconRevision: iconRevision, reduced: reduced) {
                    model.freezeForDisclosure(reduced: reduced)
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.select(item) }
                }
                .erasedFrame(height: 44)
                expandableCardDrawer(isExpanded: expanded, radius: 9, padding: 9, freezeOnCollapse: true) {
                    expandedContent
                        .id(item.isGroup)
                        .erasedTransition()
                }
            }
        }
    }

    @inline(never)
    private func powerPeakLine() -> AnyView {
        let pwrText = formatProcessPower(item.powerWatts)
        let peakText = item.peakText
        return erasedVStack(alignment: .leading, spacing: 4) {
            processDetailRow(title: L("功耗")) {
                uiText(pwrText, size: 11, weight: item.powerWatts >= 1 ? .semibold : .medium,
                       color: item.powerWatts >= 1 ? .orange : .primary, monospacedDigit: true)
                Spacer(minLength: 4)
                uiText(item.peakTitle, size: 10.5, style: .secondary)
                uiText(peakText, size: 11, style: .primary, monospacedDigit: true)
            }
            if item.neuralMemoryBytes > 0 {
                processDetailRow(title: L("ANE 内存")) {
                    uiText(MetricFormat.display("mem.used", Double(item.neuralMemoryBytes)), size: 11, color: .purple, monospacedDigit: true)
                }
            }
        }
    }

    @inline(never)
    private func diskWakeupsLine(row: ProcessRow) -> AnyView {
        let readText = formatProcessDiskRate(row.diskReadPerSec)
        let writeText = formatProcessDiskRate(row.diskWritePerSec)
        let wakeText = formatProcessWakeups(row.wakeupsPerSec)
        return processDetailRow(title: L("磁盘读 / 写")) {
            uiText("\(readText) / \(writeText)", size: 11, style: readText == "—" && writeText == "—" ? .tertiary : .primary, monospacedDigit: true)
            Spacer(minLength: 6)
            uiText(L("每秒唤醒"), size: 10.5, style: .secondary)
            uiText(wakeText, size: 11, weight: wakeText == "—" ? .regular : .medium, style: wakeText == "—" ? .tertiary : .primary, monospacedDigit: true)
        }
    }

    @inline(never)
    private func parentProcessValue(row: ProcessRow) -> AnyView {
        if let parent = parentProcess {
            return erasedPlainButton {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    model.focusProcess(parent)
                }
            } label: {
                erasedHStack(spacing: 4) {
                    uiText(parent.name, size: 11, weight: .medium, lineLimit: 1)
                    uiText("PID \(parent.pid)", size: 10, style: .secondary, monospacedDigit: true)
                    uiIcon("arrow.up.right", size: 8.5, weight: .semibold, color: .accentColor)
                }
                .padding(horizontal: 6, vertical: 2)
                .erasedRoundedFill(primaryInk(0.05), radius: 5)
            }
            .erasedHelp(L("跳转到父进程"))
        }
        return uiText(parentProcessLabel(ppid: row.ppid), size: 11, style: .secondary, monospacedDigit: true)
    }

    @inline(never)
    private func parentProcessLine(row: ProcessRow) -> AnyView {
        processDetailRow(title: L("父进程")) {
            parentProcessValue(row: row)
            Spacer(minLength: 4)
        }
    }

    @inline(never)
    private func portsLine() -> AnyView {
        processDetailRow(title: L("监听端口")) {
            processPortChipsRow(ports: associatedPorts, reduced: reduced, onInspect: model.onInspectPort)
        }
    }

    @inline(never)
    private func actionBar(row: ProcessRow, isProtected: Bool) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 6) {
            processGentleControlRow(row: row, isProtected: isProtected, busy: busy, compact: true, model: model)
            erasedHStack(spacing: 6) {
                if !path.isEmpty {
                    ActionButton(title: L("在访达中显示"), icon: "folder") { model.revealInFinder(path) }
                }
                Spacer()
                if !isProtected && childCount > 0 {
                    ActionButton(title: L("结束进程树…"), icon: "xmark.octagon", destructive: true) {
                        model.requestEndTree(row)
                    }
                    .tint(.red)
                    .erasedDisabled(busy)
                    .erasedHelp(L("结束进程树（含 %d 个子进程）", childCount))
                }
                activityInspectorEndAction(isProtected: isProtected, busy: busy, compact: true) {
                    model.requestEnd(row)
                }
            }
        }
        .erasedPadding(.top, 2)
    }

    @inline(never)
    private var expandedContent: AnyView {
        if item.isGroup {
            return erasedVStack(alignment: .leading, spacing: 6) {
                powerPeakLine()
                processGroupMembersList(
                    members: item.previewMembers,
                    memberCount: item.memberCount,
                    sortColumn: sortColumn,
                    busy: busy,
                    compact: true,
                    onEnd: { model.requestEnd($0) }
                )
            }
        }

        let row = item.primary
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        return erasedVStack(alignment: .leading, spacing: 6) {
            powerPeakLine()
            diskWakeupsLine(row: row)
            if row.ppid > 0 { parentProcessLine(row: row) }
            if !associatedPorts.isEmpty { portsLine() }
            activityCompactProcessDetails(
                commandLine: commandLine,
                directory: directory,
                path: path,
                copiedField: copiedField,
                reduced: reduced,
                onCopy: { model.copy($0, field: $1) }
            )
            actionBar(row: row, isProtected: isProtected)
        }
    }
}

// MARK: - Window-Mode Process Table Row & Inspector

@inline(never)
private func processMetricCell(text: String, size: CGFloat, weight: UIWeight, color: Color, width: CGFloat) -> AnyView {
    uiText(text, size: size, weight: weight, color: color, monospacedDigit: true, lineLimit: 1)
        .erasedFrame(width: width, alignment: .trailing)
}

private struct WindowProcessRow: View, Equatable {
    let hidden: ProcessSortColumn?
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let selected: Bool
    let sortColumn: ProcessSortColumn
    let barPercent: Int
    let hoverTracker: ScrollRowHoverTracker
    let onSelect: () -> Void

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { processCPUBand(item.cpuPercent) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hidden == rhs.hidden && ProcessDisplayItem.visuallyMatches(lhs.item, rhs.item, includeDetail: false)
            && lhs.selected == rhs.selected && lhs.sortColumn == rhs.sortColumn && lhs.barPercent == rhs.barPercent
    }

    private var cpuText: String {
        formatProcessCPUTenths(cpuTenths)
    }

    private var cpuColor: Color {
        if cpuBand == 2 { return .red }
        if cpuBand == 1 { return .orange }
        return sortColumn == .cpu ? .primary : .secondary
    }

    private var barColor: Color {
        switch sortColumn {
        case .cpu:
            if cpuBand == 2 { return Color.red.opacity(0.55) }
            if cpuBand == 1 { return Color.orange.opacity(0.48) }
            return accentInk(0.28)
        case .power:
            return Color.orange.opacity(0.42)
        case .diskIO:
            return Color.blue.opacity(0.35)
        case .wakeups:
            return Color.purple.opacity(0.35)
        default:
            return Color.teal.opacity(0.32)
        }
    }

    @inline(never)
    private var nameColumn: AnyView {
        erasedHStack(spacing: 7) {
            WindowProcessIcon(model: model, row: item.primary)
                .equatable()
            uiText(item.name, size: 12.5, weight: selected ? .semibold : .medium, lineLimit: 1)
            if item.isGroup {
                uiText("×\(item.memberCount)", size: 9.5, weight: .semibold, color: .accentColor, monospacedDigit: true)
                    .padding(horizontal: 5, vertical: 1)
                    .erasedCapsuleSurface(fill: accentInk(0.14))
            } else {
                if item.primary.isStopped {
                    StatusPill(text: L("已暂停"), color: .orange)
                        .erasedTransition(.badge, reduced: reduced)
                }
                if item.primary.nice > 0 {
                    StatusPill(text: "N+\(item.primary.nice)", color: .secondary)
                        .erasedTransition(.badge, reduced: reduced)
                }
            }
            Spacer(minLength: 0)
        }
        .erasedMotion(.quick, reduced: reduced, value: (item.primary.isStopped ? 1 : 0) | (Int(item.primary.nice) << 1))
        .erasedFlexFrame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
    }

    @inline(never)
    private func metricColumns(threads: String, cpu: String, memory: String, power: String, diskIO: String, wakeups: String) -> AnyView {
        let powerColor: Color = power == "—" ? Color.secondary.opacity(0.5)
            : (item.powerWatts >= 1.0 ? .orange : (sortColumn == .power ? .primary : .secondary))
        return erasedHStack(spacing: 8) {
            processMetricCell(text: threads, size: 10.5, weight: .regular, color: .secondary, width: 82)
            processMetricCell(text: cpu, size: 11.5, weight: sortColumn == .cpu || cpuBand > 0 ? .semibold : .regular, color: cpuColor, width: 52)
            processMetricCell(text: memory, size: 11.5, weight: sortColumn == .memory ? .semibold : .regular, color: sortColumn == .memory ? .primary : .secondary, width: 64)
            processMetricCell(text: power, size: 11, weight: (sortColumn == .power || item.powerWatts >= 1.0) && power != "—" ? .semibold : .regular, color: powerColor, width: 58)
            if hidden != .diskIO {
                processMetricCell(text: diskIO, size: 11, weight: sortColumn == .diskIO && diskIO != "—" ? .semibold : .regular, color: diskIO == "—" ? Color.secondary.opacity(0.5) : (sortColumn == .diskIO ? .primary : .secondary), width: 68)
            }
            if hidden != .wakeups {
                processMetricCell(text: wakeups, size: 11, weight: sortColumn == .wakeups && wakeups != "—" ? .semibold : .regular, color: wakeups == "—" ? Color.secondary.opacity(0.5) : (sortColumn == .wakeups ? .primary : .secondary), width: 54)
            }
        }
    }

    @inline(never)
    private var progressBarOverlay: AnyView {
        guard barPercent >= 3 else { return AnyView(EmptyView()) }
        return AnyView(Capsule()
            .fill(barColor)
            .erasedFrame(height: 2)
            .scaleEffect(x: max(0.02, CGFloat(barPercent) / 100.0), y: 1, anchor: .leading)
            .erasedPadding(.horizontal, 6)
            .allowsHitTesting(false))
    }

    @inline(never)
    var body: AnyView {
        let threads = item.isGroup ? L("%d 线程", item.threads) : "\(item.primary.pid) · \(item.threads)T"
        let cpu = cpuText
        let memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        let power = formatProcessPower(item.powerWatts)
        let diskIO = formatProcessDiskRate(item.diskIOPerSec)
        let wakeups = formatProcessWakeups(item.wakeupsPerSec)
        let button = erasedPlainButton(action: onSelect) {
            erasedHStack(spacing: 8) {
                nameColumn
                metricColumns(threads: threads, cpu: cpu, memory: memory, power: power, diskIO: diskIO, wakeups: wakeups)
            }
            .erasedPadding(.horizontal, 8)
            .erasedFrame(height: 36)
            .background(WindowRowBackground(selected: selected, hovered: hovered))
            .overlay(alignment: .bottomLeading) { progressBarOverlay }
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
            .accessibilityHidden(true)
        }
        let labeled: AnyView = {
            guard NSWorkspace.shared.isVoiceOverEnabled else { return button }
            var titlePart = item.isGroup ? "\(item.name), ×\(item.memberCount)" : item.name
            if !item.isGroup {
                if item.primary.isStopped { titlePart += ", \(L("已暂停"))" }
                if item.primary.nice > 0 { titlePart += ", Nice +\(item.primary.nice)" }
            }
            return AnyView(button.accessibilityLabel(Text(verbatim: "\(titlePart), \(threads), \(cpu), \(memory), \(diskIO), \(wakeups)")))
        }()
        return labeled.onScrollRowHover(hoverTracker, id: item.id, isHovered: $hovered)
    }
}

private struct WindowProcessIcon: View, Equatable {
    let model: ProcessesModel
    let row: ProcessRow

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.id == rhs.row.id && lhs.row.name == rhs.row.name
    }

    var body: some View {
        let _ = model.iconRevision
        let _ = ProcessIconCache.shared.revision
        ProcessIconView(icon: model.icon(for: row))
    }
}

private struct WindowProcessInspector: View {
    let model: ProcessesModel
    let reduced: Bool

    private var selectedItem: ProcessDisplayItem? {
        guard let sel = model.selection else { return nil }
        return model.items.first { $0.id == sel }
    }

    private func emptyStats() -> [(title: String, value: String)] {
        var totalCPU = 0.0
        var totalMem: UInt64 = 0
        var totalThreads = 0
        for item in model.items {
            totalCPU += item.cpuPercent
            totalMem &+= item.memoryBytes
            totalThreads += item.threads
        }
        let cpuTenths = processCPUTenths(totalCPU)
        let countLabel = model.totalProcessCount.map { total in
            model.visibleProcessCount == total ? "\(total)" : "\(model.visibleProcessCount) / \(total)"
        } ?? "\(model.items.count)"
        return [
            (L("显示进程"), countLabel),
            (L("线程合计"), "\(totalThreads)"),
            (L("列表 CPU"), "\(cpuTenths / 10).\(cpuTenths % 10)%"),
            (L("列表内存"), MetricFormat.display("mem.used", Double(totalMem)))
        ]
    }

    @inline(never)
    var body: AnyView {
        erasedZStack(alignment: .top) {
            if let item = selectedItem {
                selectedInspector(for: item)
                    .erasedMotion(.reorder, reduced: reduced, value: model.processAction.removalRevision)
                    .erasedTransition()
            } else {
                activityInspectorEmptyView(
                    icon: "cpu",
                    title: L("选择进程查看详情"),
                    detail: L("查看启动命令、工作目录与路径"),
                    stats: emptyStats()
                )
                .erasedTransition()
            }
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .erasedMotion(.standard, reduced: reduced, value: selectedItem?.id)
    }

    @inline(never)
    private func inspectorHeader(for item: ProcessDisplayItem) -> AnyView {
        let band = processCPUBand(item.cpuPercent)
        let cpuColor: Color = band == 2 ? .red : (band == 1 ? .orange : .primary)
        let powerText = formatProcessPower(item.powerWatts)
        let peakText = item.peakText
        let readText = formatProcessDiskRate(item.diskReadPerSec)
        let writeText = formatProcessDiskRate(item.diskWritePerSec)
        let wakeText = formatProcessWakeups(item.wakeupsPerSec)
        return erasedVStack(alignment: .leading, spacing: 10) {
            activityInspectorTitleRow(
                icon: model.icon(for: item.primary),
                title: item.name,
                subtitleSpacing: 2,
                reduced: reduced,
                onClearSelection: { model.selection = nil }
            ) {
                uiText(item.metaSummary, size: 11, style: .secondary, monospacedDigit: true)
            }
            activityInspectorMetricRow([
                ("CPU", String(format: "%.1f%%", item.cpuPercent), cpuColor),
                (L("内存"), MetricFormat.display("mem.used", Double(item.memoryBytes)), .primary),
                (L("功耗"), powerText, item.powerWatts >= 1.0 ? .orange : (powerText == "—" ? .secondary : .primary))
            ], spacing: 6)
            activityInspectorMetricRow([
                (item.peakTitle, peakText, .primary),
                (L("磁盘 I/O"), formatProcessDiskRate(item.diskIOPerSec), readText == "—" && writeText == "—" ? .secondary : .primary),
                (L("每秒唤醒"), wakeText, wakeText == "—" ? .secondary : .primary)
            ], spacing: 6)
            if item.neuralMemoryBytes > 0 {
                activityInspectorMetricRow([
                    (L("ANE 内存"), MetricFormat.display("mem.used", Double(item.neuralMemoryBytes)), .purple)
                ], spacing: 6)
            }
        }
    }

    @inline(never)
    private func inspectorParentSection(row: ProcessRow, parent: ProcessRow?) -> AnyView {
        if let parent {
            return erasedVStack(alignment: .leading, spacing: 4) {
                uiText(L("父进程"), size: 10.5, weight: .medium, style: .secondary)
                WindowParentProcessButton(parent: parent, icon: model.icon(for: parent), reduced: reduced) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        model.focusProcess(parent)
                    }
                }
            }
        }
        return activityInspectorDetailBlock(
            title: L("父进程"),
            value: parentProcessLabel(ppid: row.ppid),
            valueStyle: .secondary,
            monospaced: false
        )
    }

    @inline(never)
    private func inspectorPortsSection(ports: [PortRow]) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 5) {
            uiText(ports.count > 1 ? L("监听端口 (%d)", ports.count) : L("监听端口"), size: 10.5, weight: .medium, style: .secondary)
            processPortChipsRow(ports: ports, reduced: reduced, onInspect: model.onInspectPort)
        }
    }

    @inline(never)
    private func inspectorScrollContent(for item: ProcessDisplayItem, busy: Bool) -> AnyView {
        if item.isGroup {
            return erasedVStack(alignment: .leading, spacing: 11) {
                uiText(L("组内实例 (%d)", item.memberCount), size: 10.5, weight: .semibold, style: .secondary)
                processGroupMembersList(
                    members: item.previewMembers,
                    memberCount: item.memberCount,
                    sortColumn: nil,
                    busy: busy,
                    compact: false,
                    onEnd: { model.requestEnd($0) }
                )
            }
        }
        let row = item.primary
        return erasedVStack(alignment: .leading, spacing: 11) {
            if row.ppid > 0 {
                inspectorParentSection(row: row, parent: model.parentProcess(for: row))
            }
            if !model.associatedPorts.isEmpty {
                inspectorPortsSection(ports: model.associatedPorts)
            }
            activityInspectorProcessDetails(
                commandLine: model.commandLine,
                directory: model.directory,
                path: model.selectedPath,
                copiedField: model.copiedField,
                reduced: reduced,
                onCopy: { model.copy($0, field: $1) }
            )
        }
    }

    @inline(never)
    private func inspectorFooterTopRow(for row: ProcessRow, isProtected: Bool, busy: Bool, childCount: Int, hasTree: Bool) -> AnyView {
        let trailing: AnyView = hasTree
            ? uiText(L("含 %d 个子进程", childCount), size: 10.5, style: .secondary, monospacedDigit: true)
            : activityInspectorEndAction(isProtected: isProtected, busy: busy) { model.requestEnd(row) }
        return erasedHStack(spacing: 6) {
            if !model.selectedPath.isEmpty {
                ActionButton(title: L("在访达中显示"), icon: "folder") { model.revealInFinder(model.selectedPath) }
            }
            Spacer(minLength: 4)
            trailing
        }
    }

    @inline(never)
    private func inspectorFooterTreeRow(for row: ProcessRow, busy: Bool) -> AnyView {
        erasedHStack(spacing: 6) {
            Spacer(minLength: 0)
            ActionButton(title: L("结束进程树…"), icon: "xmark.octagon", destructive: true) {
                model.requestEndTree(row)
            }
            .tint(.red)
            .erasedDisabled(busy)
            activityInspectorEndAction(isProtected: false, busy: busy) { model.requestEnd(row) }
        }
    }

    @inline(never)
    private func inspectorFooter(for row: ProcessRow, isProtected: Bool, busy: Bool, childCount: Int) -> AnyView {
        let hasTree = !isProtected && childCount > 0
        return erasedVStack(alignment: .leading, spacing: 7) {
            processGentleControlRow(row: row, isProtected: isProtected, busy: busy, compact: false, model: model)
            inspectorFooterTopRow(for: row, isProtected: isProtected, busy: busy, childCount: childCount, hasTree: hasTree)
            if hasTree {
                inspectorFooterTreeRow(for: row, busy: busy)
            }
        }
    }

    @inline(never)
    private func selectedInspector(for item: ProcessDisplayItem) -> AnyView {
        let _ = model.iconRevision
        let _ = ProcessIconCache.shared.revision
        let row = item.primary
        let busy = model.processAction.isBusy
        return activityInspectorScaffold(
            header: inspectorHeader(for: item),
            body: inspectorScrollContent(for: item, busy: busy)
                .id(item.isGroup)
                .erasedTransition(),
            footer: item.isGroup ? nil : inspectorFooter(
                for: row,
                isProtected: Killer.isProtected(pid: row.pid, start: row.start),
                busy: busy,
                childCount: model.childCount(for: row.pid)
            )
        )
    }
}

private struct WindowParentProcessButton: View {
    let parent: ProcessRow
    let icon: ProcessIcon
    let reduced: Bool
    let action: () -> Void

    @ViewState private var hovered = false

    @inline(never)
    var body: AnyView {
        erasedPlainButton(action: action) {
            erasedHStack(spacing: 7) {
                ProcessIconView(icon: icon)
                    .scaleEffect(0.88)
                    .erasedFrame(width: 16, height: 16)
                uiText(parent.name, size: 11.5, weight: .medium, lineLimit: 1)
                uiText("PID \(parent.pid)", size: 10, style: .secondary, monospacedDigit: true)
                Spacer(minLength: 4)
                uiIcon("arrow.up.right", size: 9.5, weight: .semibold, color: hovered ? .accentColor : .secondary)
            }
            .padding(horizontal: 8, vertical: 6)
            .cardSurface(
                radius: 6.5,
                fill: hovered ? accentInk(0.09) : primaryInk(0.038),
                stroke: hovered ? accentInk(0.3) : primaryInk(0.06),
                lineWidth: 0.5
            )
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
        .erasedHelp(L("跳转到父进程"))
    }
}

@MainActor
@inline(never)
private func processGentleControlRow(
    row: ProcessRow,
    isProtected: Bool,
    busy: Bool,
    compact: Bool,
    model: ProcessesModel
) -> AnyView {
    AnyView(ProcessGentleControlRowView(
        row: row,
        isProtected: isProtected,
        busy: busy,
        compact: compact,
        model: model
    ))
}

private struct ProcessGentleControlRowView: View {
    let row: ProcessRow
    let isProtected: Bool
    let busy: Bool
    let compact: Bool
    let model: ProcessesModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private func animatedActionButton(
        title: String,
        icon: String,
        prominent: Bool = false,
        disabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> AnyView {
        AnyView(Button(action: action) {
            erasedHStack(spacing: 4.5) {
                Image(systemName: icon)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                Text(title)
            }
        }
        .buttonStyle(TickerButtonStyle(prominent: prominent))
        .erasedDisabled(disabled)
        .erasedHelp(help))
    }

    @inline(never)
    var body: AnyView {
        erasedHStack(spacing: 6) {
            if !isProtected {
                animatedActionButton(
                    title: row.isStopped ? L("继续") : L("暂停"),
                    icon: row.isStopped ? "play.circle" : "pause.circle",
                    disabled: busy,
                    help: row.isStopped ? L("向进程发送 SIGCONT 恢复运行") : L("向进程发送 SIGSTOP 临时暂停")
                ) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        model.toggleSuspend(row)
                    }
                }
                .erasedMotion(.quick, reduced: reduced, value: row.isStopped)

                animatedActionButton(
                    title: row.nice >= 10 ? L("低优先级") : L("降优先级"),
                    icon: row.nice >= 10 ? "checkmark.circle" : "arrow.down.circle",
                    disabled: busy || row.nice >= 10,
                    help: row.nice >= 10
                        ? L("当前已是低优先级（Nice +%d），恢复原优先级需要管理员权限", Int(row.nice))
                        : L("将进程 nice 值调高至 +10，让出 CPU 资源")
                ) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        model.lowerPriority(row)
                    }
                }
                .erasedMotion(.quick, reduced: reduced, value: row.nice >= 10)
            }
            Spacer(minLength: compact ? 2 : 4)
            ProcessAwakeToggleButton(row: row, compact: compact, model: model)
        }
    }
}

private struct ProcessAwakeToggleButton: View {
    let row: ProcessRow
    let compact: Bool
    let model: ProcessesModel
    private let awake = AwakeController.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let watching = awake.isWatching(pid: row.pid, start: row.start)
        let title = watching ? L("取消防休眠") : (compact ? L("防休眠") : L("防休眠至退出"))
        return AnyView(Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                if let err = awake.toggleWatchProcess(row) {
                    model.processAction.error = err
                    awake.clearError()
                } else {
                    model.processAction.error = nil
                }
            }
        } label: {
            erasedHStack(spacing: 4.5) {
                Image(systemName: watching ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                Text(title)
            }
        }
        .buttonStyle(TickerButtonStyle(prominent: watching))
        .erasedMotion(.quick, reduced: reduced, value: watching)
        .erasedHelp(watching ? L("正在跟随此进程保持唤醒，点击取消") : L("保持唤醒直到此进程退出")))
    }
}
