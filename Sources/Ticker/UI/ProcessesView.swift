import AppKit
import SwiftUI

enum ProcessSort: String, CaseIterable, Identifiable {
    case cpu
    case memory
    case name

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存")
        case .name: return L("名称")
        }
    }
}

struct ProcessDisplayItem: Identifiable, Equatable {
    enum ID: Hashable { case process(ProcessRow.ID), name(String) }

    let id: ID
    let primary: ProcessRow
    let memberCount: Int
    var previewMembers: [ProcessRow] = []
    let cpuPercent: Double
    let memoryBytes: UInt64
    let threads: Int

    var name: String { primary.name }
    var isGroup: Bool { memberCount > 1 }
}

private func processCPUTenths(_ percent: Double) -> Int {
    percent >= 99.95 ? Int(percent.rounded()) * 10 : Int((percent * 10).rounded())
}

/// Matches `MetricFormat.display("mem.used", ...)` precision without allocating strings,
/// so tiny page-level fluctuations that render identically skip SwiftUI and AppKit redraws.
private func memoryDisplayKey(_ bytes: UInt64) -> Int {
    var value = Double(bytes)
    var unit = 0
    while value >= 1000, unit < 4 {
        value /= 1000
        unit += 1
    }
    let scaled = unit > 0 ? Int((value * 10).rounded()) : Int(value.rounded())
    return (unit << 16) | scaled
}

/// Fast zero-allocation ASCII case-insensitive comparison with localized fallback for non-ASCII names.
private func fastNameCompare(_ lhs: String, _ rhs: String) -> ComparisonResult {
    var li = lhs.utf8.startIndex
    var ri = rhs.utf8.startIndex
    let le = lhs.utf8.endIndex
    let re = rhs.utf8.endIndex
    while li < le && ri < re {
        var a = lhs.utf8[li]
        var b = rhs.utf8[ri]
        if a >= 0x80 || b >= 0x80 {
            return lhs.localizedCaseInsensitiveCompare(rhs)
        }
        if a >= 65 && a <= 90 { a &+= 32 }
        if b >= 65 && b <= 90 { b &+= 32 }
        if a != b { return a < b ? .orderedAscending : .orderedDescending }
        lhs.utf8.formIndex(after: &li)
        rhs.utf8.formIndex(after: &ri)
    }
    if li == le && ri == re { return .orderedSame }
    return li == le ? .orderedAscending : .orderedDescending
}

@MainActor @Observable
final class ProcessesModel {
    var query = "" { didSet { if query != oldValue { rebuild(userInitiated: true) } } }
    var sort: ProcessSort = .cpu { didSet { if sort != oldValue { rebuild(userInitiated: true) } } }
    var groupByName = false { didSet { if groupByName != oldValue { selection = nil; retainedGroupID = nil; rebuild(userInitiated: true) } } }
    private(set) var items: [ProcessDisplayItem] = []
    private(set) var visibleProcessCount = 0
    private(set) var orderRevision = 0
    private(set) var totalProcessCount: Int?
    var selection: ProcessDisplayItem.ID?
    var directory = ""
    var commandLine = ""
    var selectedPath = ""
    var copiedField: String?
    var processAction = ProcessActionState()
    var isPaused = false { didSet { if isPaused != oldValue { onPausedChange?(isPaused) } } }
    private(set) var displayLimit = 40

    private struct GroupBucket {
        let name: String
        var first: ProcessRow
        var extras: [ProcessRow] = []
    }

    @ObservationIgnored private var snapshot: [ProcessRow]?
    @ObservationIgnored private var pathCache: [ProcessRow.ID: String] = [:]
    @ObservationIgnored private var groupIndexByName: [String: Int] = [:]
    @ObservationIgnored private var groupBuckets: [GroupBucket] = []
    @ObservationIgnored private var rankedScratch: [ProcessRow] = []
    @ObservationIgnored private var lastSampleAt: Double = 0
    @ObservationIgnored private var lastReorderAt: Double = 0
    @ObservationIgnored private var retainedGroupID: ProcessDisplayItem.ID?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var defaults = Config.Ports()
    private let iconCache = ProcessIconCache.shared
    @ObservationIgnored var onRescan: (() -> Void)?
    @ObservationIgnored var onPausedChange: ((Bool) -> Void)?

    func configure(_ config: Config.Ports) {
        let nextSort = ProcessSort(rawValue: config.processSort) ?? .cpu
        let nextLimit = config.processLimit <= 0 ? 0 : min(200, max(10, config.processLimit))
        let sortChanged = !configured || defaults.processSort != config.processSort
        let groupChanged = !configured || defaults.groupProcesses != config.groupProcesses
        let limitChanged = !configured || displayLimit != nextLimit
        configured = true
        defaults = config
        if sortChanged { sort = nextSort }
        if groupChanged { groupByName = config.groupProcesses }
        if limitChanged {
            displayLimit = nextLimit
            rebuild()
        }
    }

    func update(_ rows: [ProcessRow]?) {
        guard rows != snapshot else { return }
        snapshot = rows
        if let rows {
            if totalProcessCount != rows.count { totalProcessCount = rows.count }
            if pathCache.count > rows.count + 32 {
                let live = Set(rows.lazy.map(\.id))
                pathCache = pathCache.filter { live.contains($0.key) }
            }
        } else {
            if totalProcessCount != nil { totalProcessCount = nil }
            pathCache.removeAll()
        }
        let now = ProcessInfo.processInfo.systemUptime
        let sampleDelta = lastSampleAt > 0 ? (now - lastSampleAt) : 3.0
        lastSampleAt = now
        rebuild(userInitiated: false, sampleInterval: sampleDelta, now: now)
    }

    func resolvedPath(for row: ProcessRow) -> String {
        if let cached = pathCache[row.id] { return cached }
        let path = ProcessScanner.resolvePath(pid: row.pid, start: row.start)
        pathCache[row.id] = path
        return path
    }

    func icon(for row: ProcessRow) -> ProcessIcon {
        iconCache.icon(name: row.name, path: resolvedPath(for: row))
    }

    func select(_ item: ProcessDisplayItem) {
        copiedField = nil
        if selection == item.id {
            selection = nil
            return
        }
        selection = item.id
        guard !item.isGroup else {
            retainedGroupID = item.id
            directory = ""
            commandLine = ""
            selectedPath = ""
            rebuild()
            return
        }
        loadDetails(for: item.primary)
    }

    private func loadDetails(for row: ProcessRow) {
        selectedPath = resolvedPath(for: row)
        let details = ProcessScanner.inspectDetails(pid: row.pid, start: row.start)
        directory = details.cwd
        commandLine = details.cmd
    }

    func copy(_ text: String, field: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        copiedField = field
    }

    func revealInFinder(_ path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func close() {
        isPaused = false
        processAction = ProcessActionState()
        selection = nil
        copiedField = nil
        directory = ""
        commandLine = ""
        selectedPath = ""
        retainedGroupID = nil
        lastSampleAt = 0
        lastReorderAt = 0
        groupIndexByName.removeAll()
        groupBuckets.removeAll()
        rankedScratch.removeAll()
        update(nil)
    }

    func tick() {
        guard processAction.waitingFor != nil else { return }
        var next = processAction
        let refresh = next.tick()
        if next != processAction { processAction = next }
        if refresh { onRescan?() }
    }

    func requestEnd(_ row: ProcessRow) {
        if processAction.request(.init(pid: row.pid, start: row.start, name: row.name), config: defaults) { onRescan?() }
    }

    @inline(never)
    private static func ranksBefore(cpu lhsCPU: Double, memory lhsMemory: UInt64, pid lhsPID: Int32,
                                    cpu rhsCPU: Double, memory rhsMemory: UInt64, pid rhsPID: Int32,
                                    memoryFirst: Bool) -> Bool {
        if memoryFirst, lhsMemory != rhsMemory { return lhsMemory > rhsMemory }
        // Keep equally displayed CPU scores in a stable order across samples.
        let lhsScore = processCPUTenths(lhsCPU)
        let rhsScore = processCPUTenths(rhsCPU)
        if lhsScore != rhsScore { return lhsScore > rhsScore }
        if lhsMemory != rhsMemory { return lhsMemory > rhsMemory }
        return lhsPID < rhsPID
    }

    @inline(never)
    private static func sortProcessRows(_ rows: inout [ProcessRow], byName: Bool, memoryFirst: Bool) {
        rows.sort { lhs, rhs in
            if byName, lhs.name != rhs.name {
                let order = fastNameCompare(lhs.name, rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return ranksBefore(cpu: lhs.cpuPercent, memory: lhs.memoryBytes, pid: lhs.pid,
                               cpu: rhs.cpuPercent, memory: rhs.memoryBytes, pid: rhs.pid,
                               memoryFirst: memoryFirst)
        }
    }

    private func rebuild(userInitiated: Bool = false, sampleInterval: Double = 3.0, now: Double = 0) {
        guard let snapshot else {
            if !items.isEmpty {
                items = []
                visibleProcessCount = 0
            }
            return
        }
        let terms = query.split(whereSeparator: \.isWhitespace).map { (text: String($0), pid: Int32($0)) }
        let filtered = terms.isEmpty ? snapshot : snapshot.filter { row in
            terms.allSatisfy { term in
                row.pid == term.pid || row.name.localizedCaseInsensitiveContains(term.text)
            }
        }
        let sort = self.sort
        let limit = (sort == .name || displayLimit == 0) ? Int.max : displayLimit
        let memoryFirst = sort == .memory
        defer { rankedScratch.removeAll(keepingCapacity: true) }
        var top: [ProcessDisplayItem]
        if groupByName {
            groupIndexByName.removeAll(keepingCapacity: true)
            groupBuckets.removeAll(keepingCapacity: true)
            if groupBuckets.capacity < min(filtered.count, 128) {
                groupBuckets.reserveCapacity(min(filtered.count, 128))
            }
            for row in filtered {
                if let idx = groupIndexByName[row.name] {
                    groupBuckets[idx].extras.append(row)
                } else {
                    groupIndexByName[row.name] = groupBuckets.count
                    groupBuckets.append(GroupBucket(name: row.name, first: row))
                }
            }
            var groups: [ProcessDisplayItem] = []
            groups.reserveCapacity(groupBuckets.count)
            let activeGroupID = selection ?? retainedGroupID
            for bucket in groupBuckets {
                if bucket.extras.isEmpty {
                    let only = bucket.first
                    groups.append(ProcessDisplayItem(id: .name(bucket.name), primary: only, memberCount: 1,
                                                     cpuPercent: only.cpuPercent, memoryBytes: only.memoryBytes, threads: only.threads))
                } else {
                    // Rank members only against their own group. Keep the accumulation order
                    // aligned with member rank so the displayed CPU total is identical.
                    rankedScratch.removeAll(keepingCapacity: true)
                    rankedScratch.append(bucket.first)
                    rankedScratch.append(contentsOf: bucket.extras)
                    Self.sortProcessRows(&rankedScratch, byName: false, memoryFirst: memoryFirst)
                    var primary = rankedScratch[0]
                    var cpu = 0.0
                    var memory: UInt64 = 0
                    var threads = 0
                    for member in rankedScratch {
                        if member.pid < primary.pid { primary = member }
                        cpu += member.cpuPercent
                        memory &+= member.memoryBytes
                        threads += member.threads
                    }
                    let id = ProcessDisplayItem.ID.name(bucket.name)
                    let preview = activeGroupID == id ? Array(rankedScratch.prefix(12)) : []
                    groups.append(ProcessDisplayItem(id: id, primary: primary, memberCount: rankedScratch.count,
                                                     previewMembers: preview, cpuPercent: cpu,
                                                     memoryBytes: memory, threads: threads))
                }
            }
            groupBuckets.removeAll(keepingCapacity: true)
            groups.sort {
                if sort == .name {
                    let order = fastNameCompare($0.name, $1.name)
                    if order != .orderedSame { return order == .orderedAscending }
                }
                return Self.ranksBefore(cpu: $0.cpuPercent, memory: $0.memoryBytes, pid: $0.primary.pid,
                                        cpu: $1.cpuPercent, memory: $1.memoryBytes, pid: $1.primary.pid,
                                        memoryFirst: memoryFirst)
            }
            top = groups.count > limit ? Array(groups.prefix(limit)) : groups
            if let selection, !top.contains(where: { $0.id == selection }),
               let pinned = groups.first(where: { $0.id == selection }) {
                top.append(pinned)
            }
        } else {
            rankedScratch.append(contentsOf: filtered)
            Self.sortProcessRows(&rankedScratch, byName: sort == .name, memoryFirst: memoryFirst)
            let slice = rankedScratch.prefix(limit)
            top = []
            top.reserveCapacity(slice.count + 1)
            for row in slice {
                top.append(ProcessDisplayItem(id: .process(row.id), primary: row, memberCount: 1,
                                              cpuPercent: row.cpuPercent, memoryBytes: row.memoryBytes, threads: row.threads))
            }
            if rankedScratch.count > limit, case let .process(id)? = selection,
               !top.contains(where: { $0.id == .process(id) }),
               let pinned = rankedScratch.first(where: { $0.id == id }) {
                top.append(ProcessDisplayItem(id: .process(id), primary: pinned, memberCount: 1,
                    cpuPercent: pinned.cpuPercent, memoryBytes: pinned.memoryBytes, threads: pinned.threads))
            }
        }
        if let selection {
            let next = top.first { $0.id == selection }
            if let next, let old = items.first(where: { $0.id == selection }) {
                if !next.isGroup && (old.isGroup || old.primary.id != next.primary.id) {
                    copiedField = nil
                    loadDetails(for: next.primary)
                }
            } else {
                self.selection = nil
            }
        }
        if !Self.visuallyEqual(items, top, selected: selection ?? retainedGroupID) {
            let commonCount = min(top.count, items.count)
            var firstDiff = commonCount
            for i in 0..<commonCount where top[i].id != items[i].id {
                firstDiff = i
                break
            }
            if firstDiff < commonCount || top.count != items.count {
                if !items.isEmpty && !top.isEmpty {
                    if userInitiated {
                        orderRevision &+= 1
                    } else if firstDiff < min(5, top.count),
                              sampleInterval >= 1.0,
                              (now - lastReorderAt) >= 4.5,
                              (sort == .memory || top[firstDiff].cpuPercent >= 3.0) {
                        lastReorderAt = now
                        orderRevision &+= 1
                    }
                }
            }
            items = top
            if visibleProcessCount != top.count { visibleProcessCount = top.count }
        }
    }

    @inline(never)
    private static func visuallyEqual(_ lhs: [ProcessDisplayItem], _ rhs: [ProcessDisplayItem],
                                      selected: ProcessDisplayItem.ID?) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            let a = lhs[i], b = rhs[i]
            if a.id != b.id || a.primary.id != b.primary.id || a.name != b.name
                || a.memberCount != b.memberCount || a.threads != b.threads
                || processCPUTenths(a.cpuPercent) != processCPUTenths(b.cpuPercent)
                || memoryDisplayKey(a.memoryBytes) != memoryDisplayKey(b.memoryBytes) {
                return false
            }
            if a.id == selected && a.isGroup {
                let am = a.previewMembers, bm = b.previewMembers
                if am.count != bm.count { return false }
                for j in 0..<am.count {
                    let ma = am[j], mb = bm[j]
                    if ma.id != mb.id
                        || processCPUTenths(ma.cpuPercent) != processCPUTenths(mb.cpuPercent)
                        || memoryDisplayKey(ma.memoryBytes) != memoryDisplayKey(mb.memoryBytes) {
                        return false
                    }
                }
            }
        }
        return true
    }

}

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
            processActionBanners(state: $model.processAction, detail: L("该进程及其占用资源将被终止。"), reduced: reduced, onRescan: model.onRescan)
            userScopeFooter(
                text: (model.sort == .name || model.displayLimit == 0)
                    ? L("仅显示当前用户 %@ 的全部进程", ProcessIconCache.currentUserName)
                    : L("仅显示当前用户 %@ 的前 %d 项进程", ProcessIconCache.currentUserName, model.displayLimit),
                paused: model.isPaused,
                reduced: reduced
            )
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: model.processAction)
    }

    private var toolbar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(ProcessSort.allCases) { option in
                    let active = model.sort == option
                    Button {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) { model.sort = option }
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
        withAnimation(PanelMotion.snappy(reduced: reduced)) { model.requestEnd(row) }
    }

    var body: some View {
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
        .cardSurface(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(expanded ? 0.88 : 0.58),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.08)
        )
        .animation(PanelMotion.snappy(reduced: reduced), value: expanded)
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

// The live row uses one native control for drawing, keyboard activation, and accessibility.
private struct ProcessRowHeader: NSViewRepresentable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sort: ProcessSort
    let barPercent: Int
    let cpuTenths: Int
    let cpuBand: Int
    let memoryKey: Int
    let reduced: Bool
    let onPress: () -> Void

    func makeNSView(context: Context) -> ProcessHeaderButton {
        ProcessHeaderButton(frame: .zero)
    }

    func updateNSView(_ button: ProcessHeaderButton, context: Context) {
        button.update(from: self)
    }
}

private final class ProcessHeaderButton: NSButton {
    private static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let primaryMetricFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private static let secondaryMetricFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    private static let badgeFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)
    private static let countBadgeFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
    private static let nameStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()
    private static let titleMeasureAttrs: [NSAttributedString.Key: Any] = [.font: titleFont]
    private static let primaryMeasureAttrs: [NSAttributedString.Key: Any] = [.font: primaryMetricFont]
    private static let secondaryMeasureAttrs: [NSAttributedString.Key: Any] = [.font: secondaryMetricFont]
    private static let titleDrawAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: nameStyle
    ]
    private static let metaDrawAttrs: [NSAttributedString.Key: Any] = [
        .font: metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: nameStyle
    ]
    private static let countBadgeAttrs: [NSAttributedString.Key: Any] = [
        .font: countBadgeFont, .foregroundColor: NSColor.controlAccentColor
    ]
    private static let chevronPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -1.9, y: -3.5))
        p.addLine(to: CGPoint(x: 1.8, y: 0))
        p.addLine(to: CGPoint(x: -1.9, y: 3.5))
        return p
    }()
    private static let chevronTiming = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
    private static let barTiming = CAMediaTimingFunction(name: .easeOut)

    private struct RenderSignature: Equatable {
        let primaryID: ProcessRow.ID
        let name: String
        let membersCount: Int
        let threads: Int
        let cpuTenths: Int
        let cpuBand: Int
        let memoryKey: Int
        let sort: ProcessSort
        let barPercent: Int
        let expanded: Bool
    }

    private let hoverLayer = CALayer()
    private let barLayer = CALayer()
    private let chevronLayer = CAShapeLayer()
    private var presentation: ProcessRowHeader?
    private var lastSignature: RenderSignature?
    private var lastExpanded: Bool?
    private var lastLayoutSize: CGSize = .zero
    private var lastBarPercent = -1
    private var lastBarStyleKey = -1
    private var icon: ProcessIcon?
    private var symbolImage: NSImage?
    private var name = ""
    private var nameWidth: CGFloat = 0
    private var groupBadge: String?
    private var badgeWidth: CGFloat = 0
    private var meta = ""
    private var cpu = ""
    private var memory = ""
    private var primaryText = ""
    private var secondaryText = ""
    private var primaryWidth: CGFloat = 0
    private var secondaryWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isBordered = false
        target = self
        action = #selector(press)
        focusRingType = .default
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))

        layer?.masksToBounds = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous

        hoverLayer.cornerRadius = 9
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        hoverLayer.zPosition = -1
        layer?.addSublayer(hoverLayer)

        barLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        barLayer.opacity = 0
        layer?.addSublayer(barLayer)

        chevronLayer.path = Self.chevronPath
        chevronLayer.fillColor = nil
        chevronLayer.lineWidth = 1.45
        chevronLayer.lineCap = .round
        chevronLayer.lineJoin = .round
        chevronLayer.bounds = CGRect(x: -5, y: -5, width: 10, height: 10)
        chevronLayer.opacity = 0.55
        layer?.addSublayer(chevronLayer)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { updateColors() }
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        barLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
        barLayer.position = CGPoint(x: 0, y: bounds.height - 1)
        chevronLayer.position = CGPoint(x: bounds.width - 13, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors(barOnly: Bool = false) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !barOnly {
                hoverLayer.backgroundColor = NSColor.labelColor.cgColor
                chevronLayer.strokeColor = NSColor.labelColor.cgColor
            }
            if let header = presentation {
                let color: NSColor = header.sort != .cpu
                    ? NSColor.systemTeal.withAlphaComponent(0.32)
                    : (header.cpuBand == 2 ? NSColor.systemRed.withAlphaComponent(0.55)
                        : header.cpuBand == 1 ? NSColor.systemOrange.withAlphaComponent(0.5)
                        : NSColor.controlAccentColor.withAlphaComponent(0.28))
                barLayer.backgroundColor = color.cgColor
            }
            CATransaction.commit()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        let reduced = presentation?.reduced ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(reduced)
        CATransaction.setAnimationDuration(0.12)
        hoverLayer.opacity = 0.04
        chevronLayer.opacity = 0.85
        CATransaction.commit()
    }

    override func mouseExited(with event: NSEvent) {
        let reduced = presentation?.reduced ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(reduced)
        CATransaction.setAnimationDuration(0.12)
        hoverLayer.opacity = 0
        chevronLayer.opacity = 0.55
        CATransaction.commit()
    }

    func update(from header: ProcessRowHeader) {
        let item = header.item
        let signature = RenderSignature(
            primaryID: item.primary.id,
            name: item.name,
            membersCount: item.memberCount,
            threads: item.threads,
            cpuTenths: header.cpuTenths,
            cpuBand: header.cpuBand,
            memoryKey: header.memoryKey,
            sort: header.sort,
            barPercent: header.barPercent,
            expanded: header.expanded
        )
        let prev = lastSignature
        let identityChanged = prev?.primaryID != signature.primaryID || prev?.name != signature.name
        presentation = header
        guard signature != prev else { return }
        lastSignature = signature

        if identityChanged {
            icon = header.model.icon(for: item.primary)
            if case .symbol(let sName, let tint)? = icon {
                symbolImage = ProcessIconCache.shared.symbolImage(name: sName, tint: tint)
            } else {
                symbolImage = nil
            }
        }

        let barStyleKey = header.sort == .cpu ? header.cpuBand : 3
        if barStyleKey != lastBarStyleKey {
            lastBarStyleKey = barStyleKey
            updateColors(barOnly: true)
        }
        let visibleBarPercent = header.barPercent >= 3 ? header.barPercent : 0
        if lastBarPercent != visibleBarPercent || identityChanged {
            if header.reduced { barLayer.removeAllAnimations() }
            let animateBar = lastBarPercent >= 0 && !identityChanged && window != nil && bounds.width > 0 && !header.reduced
            let showBar = visibleBarPercent > 0
            let scale = showBar ? CGFloat(visibleBarPercent) / 100 : 0.001
            CATransaction.begin()
            CATransaction.setDisableActions(!animateBar)
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(Self.barTiming)
            barLayer.transform = CATransform3DMakeScale(scale, 1, 1)
            barLayer.opacity = showBar ? 1 : 0
            CATransaction.commit()
            lastBarPercent = visibleBarPercent
        }

        let targetTransform = header.expanded ? CATransform3DMakeRotation(.pi / 2, 0, 0, 1) : CATransform3DIdentity
        if lastExpanded != header.expanded || identityChanged {
            let animate = lastExpanded != nil && !identityChanged && window != nil && !header.reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(0.26)
            CATransaction.setAnimationTimingFunction(Self.chevronTiming)
            chevronLayer.transform = targetTransform
            CATransaction.commit()
            lastExpanded = header.expanded
            setAccessibilityExpanded(header.expanded)
        }

        let metaChanged = identityChanged || prev?.membersCount != signature.membersCount || prev?.threads != signature.threads
        let cpuChanged = prev == nil || prev?.cpuTenths != signature.cpuTenths
        let memChanged = prev == nil || prev?.memoryKey != signature.memoryKey
        let textChanged = identityChanged || metaChanged || cpuChanged || memChanged || prev?.sort != signature.sort || prev?.cpuBand != signature.cpuBand

        if identityChanged || prev?.membersCount != signature.membersCount {
            name = item.name
            groupBadge = item.isGroup ? "×\(item.memberCount)" : nil
            if let groupBadge {
                nameWidth = (name as NSString).size(withAttributes: Self.titleMeasureAttrs).width
                badgeWidth = ceil((groupBadge as NSString).size(withAttributes: Self.countBadgeAttrs).width) + 10
            }
            setAccessibilityLabel(groupBadge.map { "\(name) \($0)" } ?? name)
        }
        if metaChanged {
            meta = item.isGroup ? L("%d 个实例 · %d 线程", item.memberCount, item.threads)
                : L("PID %d · %d 线程", Int(item.primary.pid), item.threads)
        }
        if cpuChanged {
            let value = header.cpuTenths
            cpu = value >= 1000 ? "\(value / 10)%" : "\(value / 10).\(value % 10)%"
        }
        if memChanged {
            memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        }
        if cpuChanged || memChanged || prev?.sort != signature.sort {
            let memoryFirst = header.sort == .memory
            let primary = memoryFirst ? memory : cpu
            let secondary = memoryFirst ? "\(cpu) CPU" : memory
            if primaryText != primary {
                primaryText = primary
                primaryWidth = (primary as NSString).size(withAttributes: Self.primaryMeasureAttrs).width
            }
            if secondaryText != secondary {
                secondaryText = secondary
                secondaryWidth = (secondary as NSString).size(withAttributes: Self.secondaryMeasureAttrs).width
            }
        }
        if metaChanged || cpuChanged || memChanged {
            setAccessibilityValue("\(meta), CPU \(cpu), \(L("内存")) \(memory)")
        }
        if textChanged { needsDisplay = true }
    }

    @objc private func press() { presentation?.onPress() }

    override func draw(_ dirtyRect: NSRect) {
        guard let header = presentation else { return }
        let leading: CGFloat = 9
        let trailing = bounds.width - 9
        let labelX = leading + 26
        let metricRight = trailing - 18
        let memoryFirst = header.sort == .memory
        let metricColW = max(primaryWidth, secondaryWidth)
        let titleMaxWidth = max(0, metricRight - metricColW - 12 - labelX)

        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }

        if let icon { drawIcon(icon, in: NSRect(x: leading, y: 13, width: 18, height: 18)) }

        if let badge = groupBadge {
            let nameSpace = max(0, titleMaxWidth - badgeWidth - 5)
            let drawnNameW = min(nameWidth, nameSpace)
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: nameSpace, height: 16), withAttributes: Self.titleDrawAttrs)
            if nameSpace > 0 {
                let pillRect = NSRect(x: labelX + drawnNameW + 5, y: 7.5, width: badgeWidth, height: 14)
                NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 7, yRadius: 7).fill()
                (badge as NSString).draw(at: NSPoint(x: pillRect.minX + 5, y: pillRect.minY + 1), withAttributes: Self.countBadgeAttrs)
            }
        } else {
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: titleMaxWidth, height: 16), withAttributes: Self.titleDrawAttrs)
        }

        (meta as NSString).draw(in: NSRect(x: labelX, y: 24.5, width: titleMaxWidth, height: 13), withAttributes: Self.metaDrawAttrs)

        let cpuColor: NSColor = header.cpuBand == 2 ? .systemRed
            : header.cpuBand == 1 ? .systemOrange
            : (memoryFirst ? .secondaryLabelColor : .labelColor)
        let primaryColor: NSColor = memoryFirst ? .labelColor : cpuColor
        let secondaryColor: NSColor = memoryFirst ? cpuColor : .secondaryLabelColor

        drawText(primaryText, font: Self.primaryMetricFont, color: primaryColor,
                 at: NSPoint(x: metricRight - primaryWidth, y: 6.5))
        drawText(secondaryText, font: Self.secondaryMetricFont, color: secondaryColor,
                 at: NSPoint(x: metricRight - secondaryWidth, y: 24.5))
    }

    private func drawText(_ text: String, font: NSFont, color: NSColor, at point: NSPoint) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (text as NSString).draw(at: point, withAttributes: attributes)
    }

    private func drawIcon(_ icon: ProcessIcon, in rect: NSRect) {
        switch icon {
        case .image(let image):
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .symbol(_, let tint):
            let color = NSColor(tint)
            drawIconBackground(color, in: rect)
            symbolImage?.draw(in: rect.insetBy(dx: 4, dy: 4), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .badge(let text, let tint, _):
            let color = NSColor(tint)
            drawIconBackground(color, in: rect)
            let width = (text as NSString).size(withAttributes: [.font: Self.badgeFont]).width
            drawText(text, font: Self.badgeFont, color: color, at: NSPoint(x: rect.midX - width / 2, y: rect.minY + 3.5))
        }
    }

    private func drawIconBackground(_ color: NSColor, in rect: NSRect) {
        color.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5).fill()
    }
}
