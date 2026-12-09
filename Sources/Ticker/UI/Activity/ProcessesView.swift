import AppKit
import SwiftUI

struct ProcessesSubView: View {
    @Bindable var model: ProcessesModel
    var windowMode: Bool = false
    @Namespace private var sortNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if windowMode {
            windowBody
        } else {
            popoverBody
        }
    }

    @inline(never)
    private var popoverBody: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                searchFieldBar(placeholder: L("搜索进程名或 PID"), text: $model.query, reduced: reduced)
                toolbar
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            ProcessList(model: model, reduced: reduced)
                .overlay(alignment: .bottom) {
                    ProcessActionBannersView(
                        state: $model.processAction,
                        detail: L("该进程及其占用资源将被终止。"),
                        reduced: reduced,
                        onRescan: model.onRescan
                    )
                }
            userScopeFooter(
                text: footerScopeText,
                paused: model.isPaused,
                reduced: reduced
            )
        })
    }

    private var footerScopeText: String {
        (model.activeSortColumn == .name || model.activeSortColumn == .pid || model.displayLimit == 0)
            ? L("仅显示当前用户 %@ 的全部进程", ProcessIconCache.currentUserName)
            : L("仅显示当前用户 %@ 的前 %d 项进程", ProcessIconCache.currentUserName, model.displayLimit)
    }

    @inline(never)
    private var windowBody: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            windowToolbar
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            Divider().opacity(0.38)

            HStack(spacing: 0) {
                WindowProcessTable(model: model, reduced: reduced)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Divider().opacity(0.38)
                WindowProcessInspector(model: model, reduced: reduced)
                    .frame(width: 316)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        ProcessActionBannersView(
                            state: $model.processAction,
                            detail: L("该进程及其占用资源将被终止。"),
                            reduced: reduced,
                            onRescan: model.onRescan
                        )
                    }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

            userScopeFooter(
                text: footerScopeText,
                paused: model.isPaused,
                reduced: reduced,
                horizontalPadding: 18
            )
            .padding(.bottom, 8)
        })
    }

    @inline(never)
    private var windowToolbar: AnyView {
        AnyView(HStack(spacing: 10) {
            searchFieldBar(placeholder: L("搜索进程名或 PID"), text: $model.query, reduced: reduced)
                .frame(minWidth: 180, maxWidth: 260)

            toolbarControls(compact: false)
        })
    }

    @inline(never)
    private var sortPicker: AnyView {
        AnyView(HStack(spacing: 2) {
            ForEach(ProcessSort.allCases) { option in
                let active = model.activeSortColumn == ProcessSortColumn(option)
                Button {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) { model.sort = option }
                } label: {
                    Text(option.title)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 8)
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
    private var toolbar: AnyView {
        AnyView(HStack(spacing: 5) {
            toolbarControls(compact: true)
        })
    }

    @ViewBuilder
    @inline(never)
    private func toolbarControls(compact: Bool) -> some View {
        sortPicker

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

private func processBarPercent(item: ProcessDisplayItem, sort: ProcessSort, maxMem: UInt64) -> Int {
    switch sort {
    case .cpu: return min(100, Int(item.cpuPercent.rounded()))
    case .memory: return maxMem > 0 ? min(100, Int((Double(item.memoryBytes) / Double(maxMem) * 100).rounded())) : 0
    case .name: return 0
    }
}

private struct WindowProcessTable: View {
    let model: ProcessesModel
    let reduced: Bool
    @State private var hoverTracker = ScrollRowHoverTracker()

    @inline(never)
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    let sort = model.activeSortColumn == .pid ? .name : model.sort
                    let maxMem: UInt64 = sort == .memory
                        ? (model.sortAscending ? (model.items.last?.memoryBytes ?? 0) : (model.items.first?.memoryBytes ?? 0))
                        : 0
                    AnyView(ScrollView {
                        AnyView(LazyVStack(spacing: 2) {
                            ForEach(model.items) { item in
                                WindowProcessRow(
                                    item: item,
                                    model: model,
                                    selected: model.selection == item.id,
                                    sort: sort,
                                    barPercent: processBarPercent(item: item, sort: sort, maxMem: maxMem),
                                    hoverTracker: hoverTracker,
                                    onSelect: {
                                        withAnimation(PanelMotion.snappy(reduced: reduced)) { model.select(item) }
                                    }
                                )
                                .equatable()
                            }
                        })
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .animation(PanelMotion.reorder(reduced: reduced), value: model.orderRevision)
                        .trackScrollActivity(hoverTracker)
                    })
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
        }
    }
}

private struct WindowProcessTableHeader: View {
    let model: ProcessesModel
    let reduced: Bool

    var body: some View {
        HStack(spacing: 10) {
            sortableHeader(L("进程"), column: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            sortableHeader(L("PID / 线程"), column: .pid, alignment: .trailing)
                .frame(width: 104, alignment: .trailing)
            sortableHeader("CPU", column: .cpu, alignment: .trailing)
                .frame(width: 72, alignment: .trailing)
            sortableHeader(L("内存"), column: .memory, alignment: .trailing)
                .frame(width: 82, alignment: .trailing)
        }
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

    var body: some View {
        ZStack(alignment: .top) {
            if model.items.isEmpty {
                emptyProcessState(model: model, reduced: reduced)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else {
                let maxMem = model.sort == .memory ? (model.items.first?.memoryBytes ?? 0) : 0
                let iconRev = model.iconRevision ^ ProcessIconCache.shared.revision
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(model.items) { item in
                            let expanded = model.selection == item.id
                            ProcessRowCard(item: item, model: model, expanded: expanded, sort: model.sort,
                                           barPercent: processBarPercent(item: item, sort: model.sort, maxMem: maxMem),
                                           iconRevision: iconRev,
                                           directory: expanded ? model.directory : "",
                                           commandLine: expanded ? model.commandLine : "",
                                           path: expanded ? model.selectedPath : "",
                                           copiedField: expanded ? model.copiedField : nil,
                                           busy: expanded && model.processAction.isBusy)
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
                }
                .onAppear {
                    scrollTracker.onScrollingChanged = { [weak model] scrolling in
                        model?.setScrolling(scrolling)
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(PanelMotion.quick(reduced: reduced), value: model.items.isEmpty)
    }
}

private struct ProcessRowCard: View, Equatable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sort: ProcessSort
    let barPercent: Int
    let iconRevision: Int
    let directory: String
    let commandLine: String
    let path: String
    let copiedField: String?
    let busy: Bool

    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.primary.id == rhs.item.primary.id
            && lhs.item.name == rhs.item.name && lhs.item.memberCount == rhs.item.memberCount
            && lhs.item.threads == rhs.item.threads
            && memoryDisplayKey(lhs.item.memoryBytes) == memoryDisplayKey(rhs.item.memoryBytes)
            && lhs.cpuTenths == rhs.cpuTenths && lhs.cpuBand == rhs.cpuBand
            && lhs.expanded == rhs.expanded && lhs.sort == rhs.sort && lhs.barPercent == rhs.barPercent
            && lhs.iconRevision == rhs.iconRevision
            && (!lhs.expanded || (lhs.directory == rhs.directory && lhs.commandLine == rhs.commandLine
                && lhs.path == rhs.path && lhs.copiedField == rhs.copiedField && lhs.busy == rhs.busy
                && lhs.item.previewMembers.elementsEqual(rhs.item.previewMembers)))
    }

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { item.cpuPercent >= 100 ? 2 : item.cpuPercent >= 50 ? 1 : 0 }
    private var memoryKey: Int { memoryDisplayKey(item.memoryBytes) }

    private func end(_ row: ProcessRow) {
        model.requestEnd(row)
    }

    @inline(never)
    var body: some View {
        CardBox(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(expanded ? 0.88 : 0.58),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.08)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                ProcessRowHeader(item: item, model: model, expanded: expanded, sort: sort,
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
        }
    }

    private var expandedContent: AnyView {
        if item.isGroup {
            return AnyView(VStack(alignment: .leading, spacing: 0) {
                Divider().opacity(0.5).padding(.horizontal, 9)
                AnyView(VStack(alignment: .leading, spacing: 5) {
                    ForEach(item.previewMembers) { member in
                        let isProtected = Killer.isProtected(pid: member.pid, start: member.start)
                        let memberCPUColor: Color = member.cpuPercent >= 100 ? .red
                            : member.cpuPercent >= 50 ? .orange
                            : (sort == .cpu ? .primary : .secondary)
                        HStack(spacing: 6) {
                            Text("PID " + String(member.pid))
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(String(format: "%.1f%%", member.cpuPercent))
                                .font(.system(size: 10.5, weight: sort == .cpu || member.cpuPercent >= 20 ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(memberCPUColor)
                                .frame(width: 44, alignment: .trailing)
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.quaternary)
                            Text(MetricFormat.display("mem.used", Double(member.memoryBytes)))
                                .font(.system(size: 10.5, weight: sort == .memory ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(sort == .memory ? .primary : .secondary)
                                .lineLimit(1)
                                .frame(width: 58, alignment: .trailing)
                            if isProtected {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 14, alignment: .trailing)
                            } else {
                                Button(role: .destructive) { end(member) } label: {
                                    Image(systemName: "xmark.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red.opacity(0.85))
                                        .frame(width: 14, alignment: .trailing)
                                }
                                .buttonStyle(.plain)
                                .disabled(busy)
                                .help(L("结束进程…"))
                            }
                        }
                    }
                    if item.memberCount > 12 {
                        Text(L("另有 %d 个较低占用实例", item.memberCount - 12))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                })
                .padding(9)
            })
        }

        let row = item.primary
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.5).padding(.horizontal, 9)
            AnyView(VStack(alignment: .leading, spacing: 6) {
                if !commandLine.isEmpty {
                    processDetailLine(title: L("启动命令"), value: commandLine, copyKey: "cmd", copiedField: copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) })
                }
                processDetailLine(title: L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory, copyKey: directory.isEmpty ? nil : "cwd", copiedField: copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) })
                processDetailLine(title: L("可执行文件"), value: path.isEmpty ? L("无法读取") : path, copyKey: path.isEmpty ? nil : "path", copiedField: copiedField, reduced: reduced, onCopy: { model.copy($0, field: $1) })

                HStack(spacing: 6) {
                    if !path.isEmpty {
                        ActionButton(title: L("在访达中显示"), icon: "folder", action: { model.revealInFinder(path) })
                    }
                    Spacer()
                    if isProtected {
                        Label(L("系统保护进程"), systemImage: "lock.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                    } else {
                        ActionButton(title: L("结束进程…"), icon: "xmark.circle", destructive: true) { end(row) }
                            .tint(.red)
                            .disabled(busy)
                    }
                }
                .padding(.top, 2)
            })
            .padding(9)
        })
    }
}

// MARK: - Window-Mode Process Table Row & Inspector

private struct WindowProcessRow: View, Equatable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let selected: Bool
    let sort: ProcessSort
    let barPercent: Int
    let hoverTracker: ScrollRowHoverTracker
    let onSelect: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { item.cpuPercent >= 100 ? 2 : item.cpuPercent >= 50 ? 1 : 0 }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.primary.id == rhs.item.primary.id
            && lhs.item.name == rhs.item.name && lhs.item.memberCount == rhs.item.memberCount
            && lhs.item.threads == rhs.item.threads
            && memoryDisplayKey(lhs.item.memoryBytes) == memoryDisplayKey(rhs.item.memoryBytes)
            && lhs.cpuTenths == rhs.cpuTenths && lhs.cpuBand == rhs.cpuBand
            && lhs.selected == rhs.selected && lhs.sort == rhs.sort && lhs.barPercent == rhs.barPercent
    }

    private var cpuText: String {
        let v = cpuTenths
        return v >= 1000 ? "\(v / 10)%" : "\(v / 10).\(v % 10)%"
    }

    private var cpuColor: Color {
        if cpuBand == 2 { return .red }
        if cpuBand == 1 { return .orange }
        return sort == .cpu ? .primary : .secondary
    }

    private var barColor: Color {
        if sort != .cpu { return Color.teal.opacity(0.32) }
        if cpuBand == 2 { return Color.red.opacity(0.55) }
        if cpuBand == 1 { return Color.orange.opacity(0.48) }
        return Color.accentColor.opacity(0.28)
    }

    @inline(never)
    var body: some View {
        let threads = item.isGroup ? L("%d 线程", item.threads) : "\(item.primary.pid) · \(item.threads)T"
        let cpu = cpuText
        let memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        let name = item.isGroup ? "\(item.name), ×\(item.memberCount)" : item.name
        Button(action: onSelect) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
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
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(threads)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 104, alignment: .trailing)

                Text(cpu)
                    .font(.system(size: 12, weight: sort == .cpu || cpuBand > 0 ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(cpuColor)
                    .lineLimit(1)
                    .frame(width: 72, alignment: .trailing)

                Text(memory)
                    .font(.system(size: 12, weight: sort == .memory ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(sort == .memory ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(width: 82, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(windowRowBackground(selected: selected, hovered: hovered))
            .overlay(alignment: .bottomLeading) {
                if barPercent >= 3 {
                    Capsule()
                        .fill(barColor)
                        .frame(height: 2)
                        .scaleEffect(x: max(0.02, CGFloat(barPercent) / 100.0), y: 1, anchor: .leading)
                        .padding(.horizontal, 6)
                        .allowsHitTesting(false)
                }
            }
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .accessibilityLabel(Text(verbatim: "\(name), \(threads), \(cpu), \(memory)"))
        .buttonStyle(.plain)
        .onScrollRowHover(hoverTracker, id: item.id, isHovered: $hovered)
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
    var body: some View {
        if let item = selectedItem {
            selectedInspector(for: item)
        } else {
            activityInspectorEmptyView(
                icon: "cpu",
                title: L("选择进程查看详情"),
                detail: L("点击左侧任意进程可查看启动命令、工作目录、路径或结束进程"),
                stats: emptyStats()
            )
        }
    }

    @inline(never)
    private func selectedInspector(for item: ProcessDisplayItem) -> AnyView {
        let cpuColor: Color = item.cpuPercent >= 100 ? .red : (item.cpuPercent >= 50 ? .orange : .primary)
        let row = item.primary
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        let busy = model.processAction.isBusy

        return AnyView(VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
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
                }

                HStack(spacing: 8) {
                    activityInspectorMetricTile(
                        title: "CPU",
                        value: String(format: "%.1f%%", item.cpuPercent),
                        valueColor: cpuColor
                    )
                    activityInspectorMetricTile(
                        title: L("内存"),
                        value: MetricFormat.display("mem.used", Double(item.memoryBytes))
                    )
                }
            }
            .padding(14)

            Divider().opacity(0.35)

            ScrollView {
                AnyView(VStack(alignment: .leading, spacing: 11) {
                    if item.isGroup {
                        Text(L("组内实例 (%d)", item.memberCount))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        VStack(spacing: 4) {
                            ForEach(item.previewMembers) { member in
                                let mProtected = Killer.isProtected(pid: member.pid, start: member.start)
                                let mCPUColor: Color = member.cpuPercent >= 100 ? .red
                                    : member.cpuPercent >= 50 ? .orange : .primary
                                HStack(spacing: 6) {
                                    Text("PID \(member.pid)")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 4)
                                    Text(String(format: "%.1f%%", member.cpuPercent))
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(mCPUColor)
                                        .frame(width: 46, alignment: .trailing)
                                    Text(MetricFormat.display("mem.used", Double(member.memoryBytes)))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 60, alignment: .trailing)
                                    if mProtected {
                                        Image(systemName: "lock.shield")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 16, alignment: .trailing)
                                    } else {
                                        Button(role: .destructive) { model.requestEnd(member) } label: {
                                            Image(systemName: "xmark.circle")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.red.opacity(0.85))
                                                .frame(width: 16, alignment: .trailing)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(busy)
                                        .help(L("结束进程…"))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }

                        if item.memberCount > 12 {
                            Text(L("另有 %d 个较低占用实例", item.memberCount - 12))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        activityInspectorProcessDetails(
                            commandLine: model.commandLine,
                            directory: model.directory,
                            path: model.selectedPath,
                            copiedField: model.copiedField,
                            reduced: reduced,
                            onCopy: { model.copy($0, field: $1) }
                        )
                    }
                })
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .stabilizeVerticalScroll()
            }

            if !item.isGroup {
                Divider().opacity(0.35)
                HStack(spacing: 8) {
                    if !model.selectedPath.isEmpty {
                        ActionButton(title: L("在访达中显示"), icon: "folder", action: { model.revealInFinder(model.selectedPath) })
                    }
                    Spacer(minLength: 4)
                    activityInspectorEndAction(isProtected: isProtected, busy: busy) { model.requestEnd(row) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        })
    }
}
