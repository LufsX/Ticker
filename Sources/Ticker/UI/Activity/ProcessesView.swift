import AppKit
import SwiftUI

struct ProcessesSubView: View {
    @Bindable var model: ProcessesModel
    @Namespace private var sortNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                text: (model.sort == .name || model.displayLimit == 0)
                    ? L("仅显示当前用户 %@ 的全部进程", ProcessIconCache.currentUserName)
                    : L("仅显示当前用户 %@ 的前 %d 项进程", ProcessIconCache.currentUserName, model.displayLimit),
                paused: model.isPaused,
                reduced: reduced
            )
        }
    }

    private var toolbar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(ProcessSort.allCases) { option in
                    let active = model.sort == option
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

            FilterChipButton(title: L("合并同名"), icon: "square.stack.3d.up", active: model.groupByName, compact: true) {
                withAnimation(PanelMotion.quick(reduced: reduced)) { model.groupByName.toggle() }
            }

            Spacer(minLength: 4)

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

}

private struct ProcessList: View {
    let model: ProcessesModel
    let reduced: Bool

    var body: some View {
        ZStack(alignment: .top) {
            if model.items.isEmpty {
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
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            } else {
                let maxMem = model.sort == .memory ? (model.items.first?.memoryBytes ?? 0) : 0
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(model.items) { item in
                            let expanded = model.selection == item.id
                            let barPct: Int = {
                                switch model.sort {
                                case .cpu: return min(100, Int(item.cpuPercent.rounded()))
                                case .memory: return maxMem > 0 ? min(100, Int((Double(item.memoryBytes) / Double(maxMem) * 100).rounded())) : 0
                                case .name: return 0
                                }
                            }()
                            ProcessRowCard(item: item, model: model, expanded: expanded, sort: model.sort, barPercent: barPct,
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
                    .animation(PanelMotion.reorder(reduced: reduced), value: model.orderRevision)
                    .animation(PanelMotion.snappy(reduced: reduced), value: model.selection)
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
                                 cpuTenths: cpuTenths, cpuBand: cpuBand, memoryKey: memoryKey, reduced: reduced) {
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
                VStack(alignment: .leading, spacing: 5) {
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
                }
                .padding(9)
            })
        }

        let row = item.primary
        let isProtected = Killer.isProtected(pid: row.pid, start: row.start)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.5).padding(.horizontal, 9)
            VStack(alignment: .leading, spacing: 6) {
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
            }
            .padding(9)
        })
    }
}
