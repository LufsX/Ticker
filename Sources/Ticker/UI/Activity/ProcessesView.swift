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
            .onDisappear { model.clearCopiedFeedback() })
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

    private func moveWindowSelection(by delta: Int) -> Bool {
        let items = model.items
        let current = model.selection.flatMap { sel in items.firstIndex { $0.id == sel } }
        guard let nextIdx = activityMoveSelectionIndex(current: current, count: items.count, delta: delta) else {
            return false
        }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            model.highlight(items[nextIdx])
        }
        return true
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
            onRefresh: { model.onRescan?() },
            onEscape: { handleWindowEscape() },
            onMoveSelection: { moveWindowSelection(by: $0) }
        )
    }

    @inline(never)
    private var windowToolbar: AnyView {
        AnyView(HStack(spacing: 10) {
            searchFieldBar(
                placeholder: L("搜索进程名、路径或 PID"),
                text: $model.query,
                reduced: reduced,
                focusBinding: $searchFocused
            )
            .frame(minWidth: 180, maxWidth: 260)

            toolbarControls(compact: false)
        })
    }

    @inline(never)
    private func sortPicker(compact: Bool) -> AnyView {
        AnyView(HStack(spacing: 2) {
            ForEach(ProcessSortColumn.pickerCases) { option in
                let active = model.activeSortColumn == option
                Button {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) { model.selectSortColumn(option) }
                } label: {
                    Text(compact ? option.compactTitle : option.title)
                        .font(.system(size: compact ? 10.5 : 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 5.5 : 8)
                        .padding(.vertical, 3.5)
                        .background {
                            if active {
                                SegmentSurface(radius: 6, selected: true)
                                    .shadow(color: .black.opacity(0.07), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "process-sort-pill", in: sortNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(SegmentSurface(radius: 8))
        .animation(PanelMotion.tactile(reduced: reduced), value: model.activeSortColumn))
    }

    @inline(never)
    private func toolbarControls(compact: Bool) -> AnyView {
        AnyView(HStack(spacing: compact ? 5 : 10) {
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
                model.onRescan?()
            }
        })
    }

}

@MainActor
private func emptyProcessState(model: ProcessesModel, reduced: Bool) -> EmptyStateView {
    EmptyStateView(
        icon: model.query.isEmpty ? "cpu" : "magnifyingglass",
        title: model.totalProcessCount == nil ? L("正在扫描进程…") : L("没有符合筛选条件的进程"),
        detail: model.totalProcessCount == nil ? L("正在建立基线，稍后显示 CPU 与内存占用")
            : model.query.isEmpty ? nil : L("尝试更换进程名或 PID 关键词"),
        actionTitle: model.query.isEmpty ? nil : L("清空搜索"),
        action: model.query.isEmpty ? nil : {
            withAnimation(PanelMotion.quick(reduced: reduced)) { model.query = "" }
        }
    )
}

private struct ProcessBarScale {
    let column: ProcessSortColumn
    let maxMem: UInt64
    let maxDiskIO: Double
    let maxWakeups: Double

    @MainActor
    init(model: ProcessesModel) {
        column = model.activeSortColumn
        let extreme = model.sortAscending ? model.items.last : model.items.first
        maxMem = column == .memory ? (extreme?.memoryBytes ?? 0) : 0
        maxDiskIO = column == .diskIO ? (extreme?.diskIOPerSec ?? 0) : 0
        maxWakeups = column == .wakeups ? (extreme?.wakeupsPerSec ?? 0) : 0
    }

    @inline(never)
    func percent(for item: ProcessDisplayItem) -> Int {
        switch column {
        case .cpu: return min(100, Int(item.cpuPercent.rounded()))
        case .memory: return maxMem > 0 ? min(100, Int((Double(item.memoryBytes) / Double(maxMem) * 100).rounded())) : 0
        case .diskIO: return maxDiskIO >= 1 ? min(100, Int((item.diskIOPerSec / maxDiskIO * 100).rounded())) : 0
        case .wakeups: return maxWakeups >= 0.5 ? min(100, Int((item.wakeupsPerSec / maxWakeups * 100).rounded())) : 0
        case .name, .pid: return 0
        }
    }
}

private struct WindowProcessTable: View {
    let model: ProcessesModel
    let reduced: Bool
    @State private var hoverTracker = ScrollRowHoverTracker()

    @inline(never)
    private func tableScrollView() -> AnyView {
        let barScale = ProcessBarScale(model: model)
        return AnyView(ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.items) { item in
                        WindowProcessRow(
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
                    }
                }
                .animation(PanelMotion.reorder(reduced: reduced), value: model.orderRevision)
                .animation(PanelMotion.reorder(reduced: reduced), value: model.query)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .trackScrollActivity(hoverTracker)
            }
            .onChange(of: model.selection, initial: true) { _, next in
                guard let next else { return }
                withAnimation(PanelMotion.quick(reduced: reduced)) {
                    proxy.scrollTo(next)
                }
            }
        })
    }

    @inline(never)
    var body: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            WindowProcessTableHeader(model: model, reduced: reduced)
                .padding(.horizontal, 20)
                .padding(.vertical, 6.5)

            Divider().opacity(0.30)

            ZStack(alignment: .top) {
                if model.items.isEmpty {
                    emptyProcessState(model: model, reduced: reduced)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                } else {
                    tableScrollView()
                        .onAppear {
                            hoverTracker.onScrollingChanged = { [weak model] scrolling in
                                model?.setScrolling(scrolling)
                            }
                        }
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(PanelMotion.quick(reduced: reduced), value: model.items.isEmpty)
        })
    }
}

private struct WindowProcessTableHeader: View {
    let model: ProcessesModel
    let reduced: Bool

    private var trailingColumns: [(title: String, column: ProcessSortColumn, width: CGFloat)] {
        [
            (L("PID / 线程"), .pid, 86),
            ("CPU", .cpu, 56),
            (L("内存"), .memory, 66),
            (L("磁盘 I/O"), .diskIO, 70),
            (L("唤醒/秒"), .wakeups, 56)
        ]
    }

    @inline(never)
    var body: AnyView {
        let cols = trailingColumns
        return AnyView(HStack(spacing: 8) {
            sortableHeader(L("进程"), column: .name, alignment: .leading)
                .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
            ForEach(cols.indices, id: \.self) { i in
                sortableHeader(cols[i].title, column: cols[i].column, alignment: .trailing)
                    .frame(width: cols[i].width, alignment: .trailing)
            }
        })
    }

    private func sortableHeader(_ title: String, column: ProcessSortColumn, alignment: Alignment) -> WindowSortableColumnHeader {
        WindowSortableColumnHeader(
            title: title,
            active: model.activeSortColumn == column,
            ascending: model.sortAscending,
            alignment: alignment,
            reduced: reduced
        ) {
            withAnimation(PanelMotion.tactile(reduced: reduced)) {
                model.toggleColumnSort(column)
            }
        }
    }
}

private struct ProcessList: View {
    let model: ProcessesModel
    let reduced: Bool
    @State private var scrollTracker = ScrollRowHoverTracker()

    @inline(never)
    private func listScrollView() -> AnyView {
        let barScale = ProcessBarScale(model: model)
        let iconRev = model.iconRevision ^ ProcessIconCache.shared.revision
        return AnyView(ScrollView {
            LazyVStack(spacing: 5) {
                ForEach(model.items) { item in
                    let expanded = model.selection == item.id
                    ProcessRowCard(item: item, model: model, expanded: expanded, sort: model.sort,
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
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .animation(PanelMotion.reorder(reduced: reduced), value: model.orderRevision)
            .animation(PanelMotion.snappy(reduced: reduced), value: model.selection)
            .trackScrollActivity(scrollTracker)
        })
    }

    @inline(never)
    var body: AnyView {
        AnyView(ZStack(alignment: .top) {
            if model.items.isEmpty {
                emptyProcessState(model: model, reduced: reduced)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else {
                listScrollView()
                    .onAppear {
                        scrollTracker.onScrollingChanged = { [weak model] scrolling in
                            model?.setScrolling(scrolling)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(PanelMotion.quick(reduced: reduced), value: model.items.isEmpty))
    }
}

@inline(never)
private func processGroupMemberMetrics(
    member: ProcessRow,
    sortColumn: ProcessSortColumn?,
    compact: Bool
) -> AnyView {
    let cpuColor: Color = member.cpuPercent >= 100 ? .red
        : member.cpuPercent >= 50 ? .orange
        : (compact ? (sortColumn == .cpu ? .primary : .secondary) : .primary)
    let fontSize: CGFloat = compact ? 10.5 : 11
    return AnyView(HStack(spacing: 6) {
        Text(String(format: "%.1f%%", member.cpuPercent))
            .font(.system(size: fontSize, weight: (!compact || sortColumn == .cpu || member.cpuPercent >= 20) ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(cpuColor)
            .frame(width: compact ? 44 : 46, alignment: .trailing)
        if compact {
            Text("·")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.quaternary)
        }
        Text(MetricFormat.display("mem.used", Double(member.memoryBytes)))
            .font(.system(size: fontSize, weight: compact && sortColumn == .memory ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(compact && sortColumn == .memory ? .primary : .secondary)
            .lineLimit(1)
            .frame(width: compact ? 58 : 60, alignment: .trailing)
    })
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
        return AnyView(Image(systemName: "lock.shield")
            .font(.system(size: compact ? 10 : 10.5))
            .foregroundStyle(.tertiary)
            .frame(width: compact ? 14 : 16, alignment: .trailing))
    }
    return AnyView(Button(role: .destructive) { onEnd(member) } label: {
        Image(systemName: "xmark.circle")
            .font(.system(size: compact ? 11 : 11.5))
            .foregroundStyle(.red.opacity(0.85))
            .frame(width: compact ? 14 : 16, alignment: .trailing)
    }
    .buttonStyle(.plain)
    .disabled(busy)
    .help(L("结束进程…")))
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
    return AnyView(HStack(spacing: 6) {
        Text("PID \(member.pid)")
            .font(.system(size: fontSize, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        Spacer(minLength: compact ? 8 : 4)
        processGroupMemberMetrics(member: member, sortColumn: sortColumn, compact: compact)
        processGroupMemberAction(member: member, isProtected: isProtected, busy: busy, compact: compact, onEnd: onEnd)
    }
    .padding(.horizontal, compact ? 0 : 8)
    .padding(.vertical, compact ? 0 : 5.5)
    .background(compact ? Color.clear : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous)))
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
    AnyView(VStack(alignment: .leading, spacing: compact ? 5 : 4) {
        ForEach(members) { member in
            processGroupMemberRow(member: member, sortColumn: sortColumn, busy: busy, compact: compact, onEnd: onEnd)
        }
        if memberCount > 12 {
            Text(L("另有 %d 个较低占用实例", memberCount - 12))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    })
}

private struct ProcessRowCard: View, Equatable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sort: ProcessSort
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
        ProcessDisplayItem.visuallyMatches(lhs.item, rhs.item, includeDetail: lhs.expanded)
            && lhs.expanded == rhs.expanded && lhs.sort == rhs.sort && lhs.sortColumn == rhs.sortColumn
            && lhs.barPercent == rhs.barPercent && lhs.iconRevision == rhs.iconRevision
            && (!lhs.expanded || (lhs.directory == rhs.directory && lhs.commandLine == rhs.commandLine
                && lhs.path == rhs.path && lhs.copiedField == rhs.copiedField && lhs.busy == rhs.busy
                && lhs.childCount == rhs.childCount && lhs.parentProcess == rhs.parentProcess
                && lhs.associatedPorts == rhs.associatedPorts))
    }

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { item.cpuPercent >= 100 ? 2 : item.cpuPercent >= 50 ? 1 : 0 }
    private var memoryKey: Int { memoryDisplayKey(item.memoryBytes) }

    @inline(never)
    var body: AnyView {
        AnyView(CardBox(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(expanded ? 0.88 : 0.58),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.08)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                ProcessRowHeader(item: item, model: model, expanded: expanded, sort: sort,
                                 sortColumn: sortColumn,
                                 barPercent: expanded ? 0 : barPercent,
                                 cpuTenths: cpuTenths, cpuBand: cpuBand, memoryKey: memoryKey,
                                 iconRevision: iconRevision, reduced: reduced) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.select(item) }
                }
                .frame(height: 44)
                StagedDisclosure(isExpanded: expanded) {
                    expandedContent
                }
            }
        })
    }

    @inline(never)
    private func diskWakeupsLine(row: ProcessRow, labelW: CGFloat) -> AnyView {
        let readText = formatProcessDiskRate(row.diskReadPerSec)
        let writeText = formatProcessDiskRate(row.diskWritePerSec)
        let wakeText = formatProcessWakeups(row.wakeupsPerSec)
        return AnyView(HStack(alignment: .center, spacing: 6) {
            Text(L("磁盘读 / 写"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: labelW, alignment: .leading)
            Text("\(readText) / \(writeText)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(readText == "—" && writeText == "—" ? .tertiary : .primary)
            Spacer(minLength: 6)
            Text(L("每秒唤醒"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(wakeText)
                .font(.system(size: 11, weight: wakeText == "—" ? .regular : .medium).monospacedDigit())
                .foregroundStyle(wakeText == "—" ? .tertiary : .primary)
        })
    }

    @inline(never)
    private func parentProcessValue(row: ProcessRow) -> AnyView {
        if let parent = parentProcess {
            return AnyView(Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    model.focusProcess(parent)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(parent.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Text("PID \(parent.pid)").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L("跳转到父进程")))
        }
        return AnyView(Text(row.ppid == 1 ? "launchd (PID 1)" : "PID \(row.ppid)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary))
    }

    @inline(never)
    private func parentProcessLine(row: ProcessRow, labelW: CGFloat) -> AnyView {
        AnyView(HStack(alignment: .center, spacing: 6) {
            Text(L("父进程"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: labelW, alignment: .leading)
            parentProcessValue(row: row)
            Spacer(minLength: 4)
        })
    }

    @inline(never)
    private func portsLine(labelW: CGFloat) -> AnyView {
        AnyView(HStack(alignment: .center, spacing: 6) {
            Text(L("监听端口"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: labelW, alignment: .leading)
            processPortChipsRow(ports: associatedPorts, reduced: reduced, onInspect: model.onInspectPort)
        })
    }

    @inline(never)
    private func detailLines() -> AnyView {
        let onCopy: (String, String) -> Void = { model.copy($0, field: $1) }
        return AnyView(VStack(alignment: .leading, spacing: 6) {
            if !commandLine.isEmpty {
                processDetailLine(title: L("启动命令"), value: commandLine, copyKey: "cmd", copiedField: copiedField, reduced: reduced, onCopy: onCopy)
            }
            processDetailLine(title: L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory, copyKey: directory.isEmpty ? nil : "cwd", copiedField: copiedField, reduced: reduced, onCopy: onCopy)
            processDetailLine(title: L("可执行文件"), value: path.isEmpty ? L("无法读取") : path, copyKey: path.isEmpty ? nil : "path", copiedField: copiedField, reduced: reduced, onCopy: onCopy)
        })
    }

    @inline(never)
    private func actionBar(row: ProcessRow, isProtected: Bool) -> AnyView {
        AnyView(HStack(spacing: 6) {
            if !path.isEmpty {
                ActionButton(title: L("在访达中显示"), icon: "folder") { model.revealInFinder(path) }
            }
            Spacer()
            if !isProtected && childCount > 0 {
                ActionButton(title: L("结束进程树…"), icon: "xmark.octagon", destructive: true) {
                    model.requestEndTree(row)
                }
                .tint(.red)
                .disabled(busy)
                .help(L("结束进程树（含 %d 个子进程）", childCount))
            }
            activityInspectorEndAction(isProtected: isProtected, busy: busy, compact: true) {
                model.requestEnd(row)
            }
        }
        .padding(.top, 2))
    }

    @inline(never)
    private var expandedContent: AnyView {
        if item.isGroup {
            return AnyView(VStack(alignment: .leading, spacing: 0) {
                Divider().opacity(0.5).padding(.horizontal, 9)
                processGroupMembersList(
                    members: item.previewMembers,
                    memberCount: item.memberCount,
                    sortColumn: sortColumn,
                    busy: busy,
                    compact: true,
                    onEnd: { model.requestEnd($0) }
                )
                .padding(9)
            })
        }

        let row = item.primary
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        let labelW: CGFloat = L10n.resolved == .en ? 68 : 58
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.5).padding(.horizontal, 9)
            VStack(alignment: .leading, spacing: 6) {
                diskWakeupsLine(row: row, labelW: labelW)
                if row.ppid > 0 { parentProcessLine(row: row, labelW: labelW) }
                if !associatedPorts.isEmpty { portsLine(labelW: labelW) }
                detailLines()
                actionBar(row: row, isProtected: isProtected)
            }
            .padding(9)
        })
    }
}

// MARK: - Window-Mode Process Table Row & Inspector

private struct ProcessMetricCell: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color
    let width: CGFloat

    @inline(never)
    var body: AnyView {
        AnyView(Text(text)
            .font(.system(size: size, weight: weight).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(width: width, alignment: .trailing))
    }
}

private struct WindowProcessRow: View, Equatable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let selected: Bool
    let sortColumn: ProcessSortColumn
    let barPercent: Int
    let hoverTracker: ScrollRowHoverTracker
    let onSelect: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { item.cpuPercent >= 100 ? 2 : item.cpuPercent >= 50 ? 1 : 0 }

    static func == (lhs: Self, rhs: Self) -> Bool {
        ProcessDisplayItem.visuallyMatches(lhs.item, rhs.item, includeDetail: false)
            && lhs.selected == rhs.selected && lhs.sortColumn == rhs.sortColumn && lhs.barPercent == rhs.barPercent
    }

    private var cpuText: String {
        let v = cpuTenths
        return v >= 1000 ? "\(v / 10)%" : "\(v / 10).\(v % 10)%"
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
            return Color.accentColor.opacity(0.28)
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
        AnyView(HStack(spacing: 7) {
            WindowProcessIcon(model: model, row: item.primary)
                .equatable()
            Text(item.name)
                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if item.isGroup {
                Text("×\(item.memberCount)")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading))
    }

    @inline(never)
    private func metricColumns(threads: String, cpu: String, memory: String, diskIO: String, wakeups: String) -> AnyView {
        AnyView(HStack(spacing: 8) {
            ProcessMetricCell(text: threads, size: 10.5, weight: .regular, color: .secondary, width: 86)
            ProcessMetricCell(text: cpu, size: 11.5, weight: sortColumn == .cpu || cpuBand > 0 ? .semibold : .regular, color: cpuColor, width: 56)
            ProcessMetricCell(text: memory, size: 11.5, weight: sortColumn == .memory ? .semibold : .regular, color: sortColumn == .memory ? .primary : .secondary, width: 66)
            ProcessMetricCell(text: diskIO, size: 11, weight: sortColumn == .diskIO && diskIO != "—" ? .semibold : .regular, color: diskIO == "—" ? Color.secondary.opacity(0.5) : (sortColumn == .diskIO ? .primary : .secondary), width: 70)
            ProcessMetricCell(text: wakeups, size: 11, weight: sortColumn == .wakeups && wakeups != "—" ? .semibold : .regular, color: wakeups == "—" ? Color.secondary.opacity(0.5) : (sortColumn == .wakeups ? .primary : .secondary), width: 56)
        })
    }

    @inline(never)
    private var progressBarOverlay: AnyView {
        guard barPercent >= 3 else { return AnyView(EmptyView()) }
        return AnyView(Capsule()
            .fill(barColor)
            .frame(height: 2)
            .scaleEffect(x: max(0.02, CGFloat(barPercent) / 100.0), y: 1, anchor: .leading)
            .padding(.horizontal, 6)
            .allowsHitTesting(false))
    }

    @inline(never)
    var body: AnyView {
        let threads = item.isGroup ? L("%d 线程", item.threads) : "\(item.primary.pid) · \(item.threads)T"
        let cpu = cpuText
        let memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        let diskIO = formatProcessDiskRate(item.diskIOPerSec)
        let wakeups = formatProcessWakeups(item.wakeupsPerSec)
        let name = item.isGroup ? "\(item.name), ×\(item.memberCount)" : item.name
        return AnyView(Button(action: onSelect) {
            HStack(spacing: 8) {
                nameColumn
                metricColumns(threads: threads, cpu: cpu, memory: memory, diskIO: diskIO, wakeups: wakeups)
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(windowRowBackground(selected: selected, hovered: hovered))
            .overlay(alignment: .bottomLeading) { progressBarOverlay }
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .accessibilityLabel(Text(verbatim: "\(name), \(threads), \(cpu), \(memory), \(diskIO), \(wakeups)"))
        .buttonStyle(.plain)
        .onScrollRowHover(hoverTracker, id: item.id, isHovered: $hovered))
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
        if let item = selectedItem {
            return selectedInspector(for: item)
        }
        return activityInspectorEmptyView(
            icon: "cpu",
            title: L("选择进程查看详情"),
            detail: L("点击左侧任意进程可查看启动命令、工作目录、路径或结束进程"),
            stats: emptyStats()
        )
    }

    @inline(never)
    private func inspectorTitleRow(for item: ProcessDisplayItem) -> AnyView {
        let row = item.primary
        return AnyView(HStack(alignment: .top, spacing: 10) {
            processIconView(model.icon(for: row))
                .scaleEffect(1.3)
                .frame(width: 24, height: 24)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.isGroup
                    ? L("%d 个实例 · %d 线程", item.memberCount, item.threads)
                    : L("PID %d · %d 线程", Int(row.pid), item.threads))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            activityInspectorClearSelection(reduced: reduced) { model.selection = nil }
        })
    }

    @inline(never)
    private func inspectorHeader(for item: ProcessDisplayItem) -> AnyView {
        let cpuColor: Color = item.cpuPercent >= 100 ? .red : (item.cpuPercent >= 50 ? .orange : .primary)
        let readText = formatProcessDiskRate(item.diskReadPerSec)
        let writeText = formatProcessDiskRate(item.diskWritePerSec)
        let wakeText = formatProcessWakeups(item.wakeupsPerSec)
        return AnyView(VStack(alignment: .leading, spacing: 10) {
            inspectorTitleRow(for: item)
            activityInspectorMetricRow([
                ("CPU", String(format: "%.1f%%", item.cpuPercent), cpuColor),
                (L("内存"), MetricFormat.display("mem.used", Double(item.memoryBytes)), .primary)
            ], spacing: 8)
            activityInspectorMetricRow([
                (L("磁盘读取"), readText, readText == "—" ? .secondary : .primary),
                (L("磁盘写入"), writeText, writeText == "—" ? .secondary : .primary),
                (L("每秒唤醒"), wakeText, wakeText == "—" ? .secondary : .primary)
            ], spacing: 6)
        }
        .padding(14))
    }

    @inline(never)
    private func inspectorParentValue(row: ProcessRow, parent: ProcessRow?) -> AnyView {
        if let parent {
            return AnyView(WindowParentProcessButton(parent: parent, icon: model.icon(for: parent), reduced: reduced) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    model.focusProcess(parent)
                }
            })
        }
        return AnyView(Text(row.ppid == 1 ? "launchd (PID 1)" : "PID \(row.ppid)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedCardSurface(radius: 6.5, fill: Color.primary.opacity(0.038), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)))
    }

    @inline(never)
    private func inspectorParentSection(row: ProcessRow, parent: ProcessRow?) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 4) {
            Text(L("父进程"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            inspectorParentValue(row: row, parent: parent)
        })
    }

    @inline(never)
    private func inspectorPortsSection(ports: [PortRow]) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 5) {
            Text(ports.count > 1 ? L("监听端口 (%d)", ports.count) : L("监听端口"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            processPortChipsRow(ports: ports, reduced: reduced, onInspect: model.onInspectPort)
        })
    }

    @inline(never)
    private func inspectorScrollContent(for item: ProcessDisplayItem, busy: Bool) -> AnyView {
        if item.isGroup {
            return AnyView(VStack(alignment: .leading, spacing: 11) {
                Text(L("组内实例 (%d)", item.memberCount))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                processGroupMembersList(
                    members: item.previewMembers,
                    memberCount: item.memberCount,
                    sortColumn: nil,
                    busy: busy,
                    compact: false,
                    onEnd: { model.requestEnd($0) }
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .stabilizeVerticalScroll())
        }
        let row = item.primary
        return AnyView(VStack(alignment: .leading, spacing: 11) {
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .stabilizeVerticalScroll())
    }

    @inline(never)
    private func inspectorFooterTopRow(for row: ProcessRow, isProtected: Bool, busy: Bool, childCount: Int, hasTree: Bool) -> AnyView {
        let trailing: AnyView = hasTree
            ? AnyView(Text(L("含 %d 个子进程", childCount))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary))
            : activityInspectorEndAction(isProtected: isProtected, busy: busy) { model.requestEnd(row) }
        return AnyView(HStack(spacing: 6) {
            if !model.selectedPath.isEmpty {
                ActionButton(title: L("在访达中显示"), icon: "folder") { model.revealInFinder(model.selectedPath) }
            }
            Spacer(minLength: 4)
            trailing
        })
    }

    @inline(never)
    private func inspectorFooterTreeRow(for row: ProcessRow, busy: Bool) -> AnyView {
        AnyView(HStack(spacing: 6) {
            Spacer(minLength: 0)
            ActionButton(title: L("结束进程树…"), icon: "xmark.octagon", destructive: true) {
                model.requestEndTree(row)
            }
            .tint(.red)
            .disabled(busy)
            activityInspectorEndAction(isProtected: false, busy: busy) { model.requestEnd(row) }
        })
    }

    @inline(never)
    private func inspectorFooter(for row: ProcessRow, isProtected: Bool, busy: Bool, childCount: Int) -> AnyView {
        let hasTree = !isProtected && childCount > 0
        return AnyView(VStack(alignment: .leading, spacing: 7) {
            inspectorFooterTopRow(for: row, isProtected: isProtected, busy: busy, childCount: childCount, hasTree: hasTree)
            if hasTree {
                inspectorFooterTreeRow(for: row, busy: busy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10))
    }

    @inline(never)
    private func selectedInspector(for item: ProcessDisplayItem) -> AnyView {
        let row = item.primary
        let busy = model.processAction.isBusy
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            inspectorHeader(for: item)
            Divider().opacity(0.35)
            ScrollView {
                inspectorScrollContent(for: item, busy: busy)
            }
            if !item.isGroup {
                Divider().opacity(0.35)
                inspectorFooter(
                    for: row,
                    isProtected: Killer.isProtected(pid: row.pid, start: row.start),
                    busy: busy,
                    childCount: model.childCount(for: row.pid)
                )
            }
        })
    }
}

private struct WindowParentProcessButton: View {
    let parent: ProcessRow
    let icon: ProcessIcon
    let reduced: Bool
    let action: () -> Void

    @State private var hovered = false

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            HStack(spacing: 7) {
                processIconView(icon)
                    .scaleEffect(0.88)
                    .frame(width: 16, height: 16)
                Text(parent.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("PID \(parent.pid)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovered ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedCardSurface(
                    radius: 6.5,
                    fill: hovered ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.038),
                    stroke: hovered ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.06),
                    lineWidth: 0.5
                )
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("跳转到父进程")))
    }
}
