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
    var members: [ProcessRow] = []
    let cpuPercent: Double
    let memoryBytes: UInt64
    let threads: Int

    var name: String { primary.name }
    var isGroup: Bool { members.count > 1 }
}

private func processCPUTenths(_ percent: Double) -> Int {
    percent >= 99.95 ? Int(percent.rounded()) * 10 : Int((percent * 10).rounded())
}

@MainActor
final class ProcessesModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { rebuild() } } }
    @Published var sort: ProcessSort = .cpu { didSet { if sort != oldValue { rebuild() } } }
    @Published var groupByName = false { didSet { if groupByName != oldValue { selection = nil; rebuild() } } }
    @Published private(set) var items: [ProcessDisplayItem] = []
    @Published private(set) var totalProcessCount: Int?
    @Published var selection: ProcessDisplayItem.ID?
    @Published var directory = ""
    @Published var commandLine = ""
    @Published var selectedPath = ""
    @Published var copiedField: String?
    @Published var processAction = ProcessActionState()
    @Published var isPaused = false { didSet { if isPaused != oldValue { onPausedChange?(isPaused) } } }
    @Published private(set) var displayLimit = 40

    private var snapshot: [ProcessRow]?
    private var pathCache: [ProcessRow.ID: String] = [:]
    private var configured = false
    private var defaults = Config.Ports()
    private let iconCache = ProcessIconCache()
    var onRescan: (() -> Void)?
    var onPausedChange: ((Bool) -> Void)?

    func configure(_ config: Config.Ports) {
        let nextSort = ProcessSort(rawValue: config.processSort) ?? .cpu
        let nextLimit = min(200, max(10, config.processLimit))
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
        rebuild()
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
        if selection == item.id { selection = nil; return }
        selection = item.id
        guard !item.isGroup else {
            directory = ""
            commandLine = ""
            selectedPath = ""
            return
        }
        loadDetails(for: item.primary)
    }

    private func loadDetails(for row: ProcessRow) {
        selectedPath = resolvedPath(for: row)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        directory = ticker_process_cwd(row.pid, row.start, &buffer, buffer.count) == 0 && buffer[0] != 0
            ? String(cString: buffer) : ""
        var cmdBuf = [CChar](repeating: 0, count: 2048)
        if ticker_process_details(row.pid, row.start, &cmdBuf, cmdBuf.count, nil) == 0 {
            commandLine = cmdBuf[0] != 0 ? String(cString: cmdBuf) : ""
        } else {
            commandLine = ""
        }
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
        iconCache.clear()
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

    private func rebuild() {
        guard let snapshot else {
            if !items.isEmpty { items = [] }
            return
        }
        let terms = query.split(whereSeparator: \.isWhitespace).map { (text: String($0), pid: Int32($0)) }
        let filtered = terms.isEmpty ? snapshot : snapshot.filter { row in
            terms.allSatisfy { term in
                row.pid == term.pid || row.name.localizedCaseInsensitiveContains(term.text)
            }
        }
        let sort = self.sort
        let limit = sort == .name ? Int.max : displayLimit
        let memoryFirst = sort == .memory
        func rankMembers(_ lhs: ProcessRow, _ rhs: ProcessRow) -> Bool {
            Self.ranksBefore(cpu: lhs.cpuPercent, memory: lhs.memoryBytes, pid: lhs.pid,
                             cpu: rhs.cpuPercent, memory: rhs.memoryBytes, pid: rhs.pid,
                             memoryFirst: memoryFirst)
        }
        var top: [ProcessDisplayItem]
        if groupByName {
            let buckets = Dictionary(grouping: filtered, by: \.name)
            let groups = buckets.compactMap { name, bucket -> ProcessDisplayItem? in
                // Rank members only against their own group. Keep the accumulation order
                // aligned with member rank so the displayed CPU total is identical.
                let members = bucket.count > 1 ? bucket.sorted(by: rankMembers) : bucket
                guard var primary = members.first else { return nil }
                var cpu = 0.0
                var memory: UInt64 = 0
                var threads = 0
                for member in members {
                    if member.pid < primary.pid { primary = member }
                    cpu += member.cpuPercent
                    memory &+= member.memoryBytes
                    threads += member.threads
                }
                return ProcessDisplayItem(id: .name(name), primary: primary, members: members,
                                          cpuPercent: cpu, memoryBytes: memory, threads: threads)
            }.sorted {
                if sort == .name {
                    let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                    if order != .orderedSame { return order == .orderedAscending }
                }
                return Self.ranksBefore(cpu: $0.cpuPercent, memory: $0.memoryBytes, pid: $0.primary.pid,
                                        cpu: $1.cpuPercent, memory: $1.memoryBytes, pid: $1.primary.pid,
                                        memoryFirst: memoryFirst)
            }
            top = Array(groups.prefix(limit))
            if let selection, !top.contains(where: { $0.id == selection }),
               let pinned = groups.first(where: { $0.id == selection }) {
                top.append(pinned)
            }
        } else {
            let ranked = filtered.sorted { lhs, rhs in
                if sort == .name, lhs.name != rhs.name {
                    let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                    if order != .orderedSame { return order == .orderedAscending }
                }
                return rankMembers(lhs, rhs)
            }
            top = ranked.prefix(limit).map { ProcessDisplayItem(id: .process($0.id), primary: $0,
                cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes, threads: $0.threads) }
            if ranked.count > limit, case let .process(id)? = selection,
               !top.contains(where: { $0.id == .process(id) }),
               let pinned = ranked.first(where: { $0.id == id }) {
                top.append(ProcessDisplayItem(id: .process(id), primary: pinned,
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
        if items != top { items = top }
    }

}

struct ProcessesSubView: View {
    @ObservedObject var model: ProcessesModel
    @Namespace private var sortNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SearchFieldBar(placeholder: L("搜索进程名或 PID"), text: $model.query)
                toolbar
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            processList
            ProcessActionBanners(state: $model.processAction, detail: L("该进程及其占用资源将被终止。"), onRescan: model.onRescan)
            UserScopeFooter(
                text: model.sort == .name
                    ? L("仅显示当前用户 %@ 的全部进程", NSUserName())
                    : L("仅显示当前用户 %@ 的前 %d 项进程", NSUserName(), model.displayLimit),
                paused: model.isPaused
            )
            .padding(.horizontal, 10)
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
                countText: model.totalProcessCount.map { "\(model.items.count)/\($0)" },
                isPaused: $model.isPaused
            ) {
                model.onRescan?()
            }
        }
    }

    @ViewBuilder private var processList: some View {
        if model.items.isEmpty {
            EmptyStateView(
                icon: model.query.isEmpty ? "cpu" : "magnifyingglass",
                title: model.totalProcessCount == nil ? L("正在扫描进程…") : L("没有符合筛选条件的进程"),
                detail: model.totalProcessCount == nil ? L("正在建立基线，稍后显示 CPU 与内存占用")
                    : model.query.isEmpty ? nil : L("尝试更换进程名或 PID 关键词"),
                actionTitle: model.query.isEmpty ? nil : L("清空搜索"),
                action: model.query.isEmpty ? nil : { model.query = "" }
            )
            .frame(maxHeight: .infinity, alignment: .top)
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
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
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
            && lhs.item.name == rhs.item.name && lhs.item.members.count == rhs.item.members.count
            && lhs.item.threads == rhs.item.threads && lhs.item.memoryBytes == rhs.item.memoryBytes
            && lhs.cpuTenths == rhs.cpuTenths && lhs.cpuBand == rhs.cpuBand
            && lhs.expanded == rhs.expanded && lhs.sort == rhs.sort && lhs.barPercent == rhs.barPercent
            && (!lhs.expanded || (lhs.directory == rhs.directory && lhs.commandLine == rhs.commandLine
                && lhs.path == rhs.path && lhs.copiedField == rhs.copiedField && lhs.busy == rhs.busy
                && lhs.item.members.prefix(12).elementsEqual(rhs.item.members.prefix(12))))
    }

    private var cpuTenths: Int { processCPUTenths(item.cpuPercent) }
    private var cpuBand: Int { item.cpuPercent >= 100 ? 2 : item.cpuPercent >= 50 ? 1 : 0 }

    private func end(_ row: ProcessRow) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) { model.requestEnd(row) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProcessRowHeader(item: item, model: model, expanded: expanded, sort: sort,
                             barPercent: barPercent, cpuTenths: cpuTenths, cpuBand: cpuBand) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) { model.select(item) }
            }
            .frame(height: 44)
            if expanded { expandedContent }
        }
        .cardSurface(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(expanded ? 0.88 : 0.58),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.08)
        )
    }

    private var expandedContent: AnyView {
        if item.isGroup {
            return AnyView(VStack(alignment: .leading, spacing: 0) {
                Divider().opacity(0.5).padding(.horizontal, 9)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(item.members.prefix(12)) { member in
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
                    if item.members.count > 12 {
                        Text(L("另有 %d 个较低占用实例", item.members.count - 12))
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
                    ProcessDetailLine(title: L("启动命令"), value: commandLine, copyKey: "cmd", copiedField: copiedField, onCopy: { model.copy($0, field: $1) })
                }
                ProcessDetailLine(title: L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory, copyKey: directory.isEmpty ? nil : "cwd", copiedField: copiedField, onCopy: { model.copy($0, field: $1) })
                ProcessDetailLine(title: L("可执行文件"), value: path.isEmpty ? L("无法读取") : path, copyKey: path.isEmpty ? nil : "path", copiedField: copiedField, onCopy: { model.copy($0, field: $1) })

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
    private static let collapsedChevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
    private static let expandedChevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)

    private var presentation: ProcessRowHeader?
    private var icon: ProcessIcon?
    private var symbolImage: NSImage?
    private var name = ""
    private var groupBadge: String?
    private var meta = ""
    private var cpu = ""
    private var memory = ""
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        target = self
        action = #selector(press)
        focusRingType = .default
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    func update(from header: ProcessRowHeader) {
        let item = header.item
        if presentation?.item.primary.id != item.primary.id || presentation?.item.name != item.name {
            icon = header.model.icon(for: item.primary)
            if case .symbol(let name, let tint)? = icon {
                let configuration = NSImage.SymbolConfiguration(paletteColors: [NSColor(tint)])
                symbolImage = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration)
            } else {
                symbolImage = nil
            }
        }
        presentation = header
        name = item.name
        groupBadge = item.isGroup ? "×\(item.members.count)" : nil
        meta = item.isGroup ? L("%d 个实例 · %d 线程", item.members.count, item.threads)
            : L("PID %d · %d 线程", Int(item.primary.pid), item.threads)
        let value = header.cpuTenths
        cpu = value >= 1000 ? "\(value / 10)%" : "\(value / 10).\(value % 10)%"
        memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        setAccessibilityLabel(groupBadge.map { "\(name) \($0)" } ?? name)
        setAccessibilityValue("\(meta), CPU \(cpu), \(L("内存")) \(memory)")
        setAccessibilityExpanded(header.expanded)
        needsDisplay = true
    }

    @objc private func press() { presentation?.onPress() }

    override func draw(_ dirtyRect: NSRect) {
        guard let header = presentation else { return }
        let leading: CGFloat = 9
        let trailing = bounds.width - 9
        let labelX = leading + 26
        let metricRight = trailing - 18
        let memoryFirst = header.sort == .memory
        let primaryText = memoryFirst ? memory : cpu
        let secondaryText = memoryFirst ? "\(cpu) CPU" : memory
        let primaryAttrs: [NSAttributedString.Key: Any] = [.font: Self.primaryMetricFont]
        let secondaryAttrs: [NSAttributedString.Key: Any] = [.font: Self.secondaryMetricFont]
        let metricColW = max(
            (primaryText as NSString).size(withAttributes: primaryAttrs).width,
            (secondaryText as NSString).size(withAttributes: secondaryAttrs).width
        )
        let titleMaxWidth = max(0, metricRight - metricColW - 12 - labelX)

        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.03).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }

        // Subtle load meter tucked along the bottom edge (skipped when expanded to keep divider clean).
        if !header.expanded && header.barPercent >= 3 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).addClip()
            let barW = max(12, bounds.width * CGFloat(header.barPercent) / 100)
            let barColor: NSColor
            if header.sort == .cpu {
                barColor = header.cpuBand == 2 ? NSColor.systemRed.withAlphaComponent(0.55)
                    : header.cpuBand == 1 ? NSColor.systemOrange.withAlphaComponent(0.5)
                    : NSColor.controlAccentColor.withAlphaComponent(0.28)
            } else {
                barColor = NSColor.systemTeal.withAlphaComponent(0.32)
            }
            barColor.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: bounds.height - 2, width: barW, height: 2)).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        if let icon { drawIcon(icon, in: NSRect(x: leading, y: 13, width: 18, height: 18)) }

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: Self.nameStyle
        ]
        if let badge = groupBadge {
            let badgeAttrs: [NSAttributedString.Key: Any] = [.font: Self.countBadgeFont, .foregroundColor: NSColor.controlAccentColor]
            let badgeTextW = (badge as NSString).size(withAttributes: badgeAttrs).width
            let pillW = ceil(badgeTextW) + 10
            let nameSpace = max(0, titleMaxWidth - pillW - 5)
            let rawNameW = (name as NSString).size(withAttributes: [.font: Self.titleFont]).width
            let drawnNameW = min(rawNameW, nameSpace)
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: nameSpace, height: 16), withAttributes: titleAttrs)
            if nameSpace > 0 {
                let pillRect = NSRect(x: labelX + drawnNameW + 5, y: 7.5, width: pillW, height: 14)
                NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 7, yRadius: 7).fill()
                (badge as NSString).draw(at: NSPoint(x: pillRect.minX + 5, y: pillRect.minY + 1), withAttributes: badgeAttrs)
            }
        } else {
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: titleMaxWidth, height: 16), withAttributes: titleAttrs)
        }

        (meta as NSString).draw(in: NSRect(x: labelX, y: 24.5, width: titleMaxWidth, height: 13), withAttributes: [
            .font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: Self.nameStyle
        ])

        let cpuColor: NSColor = header.cpuBand == 2 ? .systemRed
            : header.cpuBand == 1 ? .systemOrange
            : (memoryFirst ? .secondaryLabelColor : .labelColor)
        let primaryColor: NSColor = memoryFirst ? .labelColor : cpuColor
        let secondaryColor: NSColor = memoryFirst ? cpuColor : .secondaryLabelColor

        drawText(primaryText, font: Self.primaryMetricFont, color: primaryColor,
                 at: NSPoint(x: metricRight, y: 6.5), trailing: true)
        drawText(secondaryText, font: Self.secondaryMetricFont, color: secondaryColor,
                 at: NSPoint(x: metricRight, y: 24.5), trailing: true)

        let chevron = header.expanded ? Self.expandedChevron : Self.collapsedChevron
        chevron?.draw(in: NSRect(x: trailing - 8, y: 17, width: 8, height: 10), from: .zero, operation: .sourceOver, fraction: hovered ? 0.85 : 0.55, respectFlipped: true, hints: nil)
    }

    private func drawText(_ text: String, font: NSFont, color: NSColor, at point: NSPoint, trailing: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let value = text as NSString
        let x = trailing ? point.x - value.size(withAttributes: attributes).width : point.x
        value.draw(at: NSPoint(x: x, y: point.y), withAttributes: attributes)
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
