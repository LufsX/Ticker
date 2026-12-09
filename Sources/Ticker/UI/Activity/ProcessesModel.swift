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

enum ProcessSortColumn: Equatable {
    case name
    case pid
    case cpu
    case memory

    init(_ sort: ProcessSort) {
        switch sort {
        case .cpu: self = .cpu
        case .memory: self = .memory
        case .name: self = .name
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

func processCPUTenths(_ percent: Double) -> Int {
    percent >= 99.95 ? Int(percent.rounded()) * 10 : Int((percent * 10).rounded())
}

/// Matches `MetricFormat.display("mem.used", ...)` precision without allocating strings,
/// so tiny page-level fluctuations that render identically skip SwiftUI and AppKit redraws.
func memoryDisplayKey(_ bytes: UInt64) -> Int {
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
func fastNameCompare(_ lhs: String, _ rhs: String) -> ComparisonResult {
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
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            searchTerms = query.split(whereSeparator: \.isWhitespace).map { (String($0), Int32($0)) }
            rebuild(userInitiated: true)
        }
    }
    private struct SortOrder: Equatable {
        let metric: ProcessSort
        var ascending: Bool
        var byPID = false
    }

    private var sortOrder = SortOrder(metric: .cpu, ascending: false)
    var sort: ProcessSort {
        get { sortOrder.metric }
        set {
            let order = SortOrder(metric: newValue, ascending: newValue == .name)
            guard sortOrder != order else { return }
            sortOrder = order
            rebuild(userInitiated: true)
        }
    }
    var sortAscending: Bool { sortOrder.ascending }
    var activeSortColumn: ProcessSortColumn { sortOrder.byPID ? .pid : ProcessSortColumn(sortOrder.metric) }
    var groupByName = false {
        didSet {
            guard groupByName != oldValue else { return }
            selection = nil
            retainedGroupID = nil
            if activeSortColumn == .pid { sortOrder.ascending = !groupByName }
            rebuild(userInitiated: true)
        }
    }
    private(set) var items: [ProcessDisplayItem] = []
    private(set) var topCPUItems: [ProcessDisplayItem] = []
    private(set) var visibleProcessCount = 0
    private(set) var orderRevision = 0
    private(set) var iconRevision = 0
    private(set) var totalProcessCount: Int?
    var selection: ProcessDisplayItem.ID?
    var directory = ""
    var commandLine = ""
    var selectedPath = ""
    var copiedField: String?
    var processAction = ProcessActionState()
    var isPaused = false { didSet { if isPaused != oldValue { onPausedChange?(isPaused) } } }
    private(set) var displayLimit = 40
    @ObservationIgnored private(set) var isScrolling = false

    private struct GroupBucket {
        var head: Int
        var count = 1
    }

    @ObservationIgnored private var snapshot: [ProcessRow]?
    @ObservationIgnored private var deferredRows: [ProcessRow]?
    @ObservationIgnored private var hasDeferredRows = false
    @ObservationIgnored private var searchTerms: [(text: String, pid: Int32?)] = []
    @ObservationIgnored private var pathCache: [ProcessRow.ID: String] = [:]
    @ObservationIgnored private var inFlightPaths = Set<ProcessRow.ID>()
    @ObservationIgnored private var pendingPathQueue: [(id: ProcessRow.ID, pid: Int32, start: UInt64)] = []
    @ObservationIgnored private var pathBatchScheduled = false
    @ObservationIgnored private var pendingIconRevisionBump = false
    @ObservationIgnored private var groupIndexByName: [String: Int] = [:]
    @ObservationIgnored private var groupBuckets: [GroupBucket] = []
    @ObservationIgnored private var previousGroupMember: [Int] = []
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

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        guard !scrolling else { return }
        if hasDeferredRows {
            let pending = deferredRows
            deferredRows = nil
            hasDeferredRows = false
            update(pending)
        }
        if pendingIconRevisionBump {
            pendingIconRevisionBump = false
            iconRevision &+= 1
        }
    }

    func update(_ rows: [ProcessRow]?) {
        if isScrolling && rows != nil {
            deferredRows = rows
            hasDeferredRows = true
            return
        }
        guard rows != snapshot else { return }
        snapshot = rows
        if let rows {
            if totalProcessCount != rows.count { totalProcessCount = rows.count }
            if pathCache.count > rows.count + 32 {
                let live = Set(rows.lazy.map(\.id))
                pathCache = pathCache.filter { live.contains($0.key) }
            }
            updateTopCPUItems(from: rows)
        } else {
            if totalProcessCount != nil { totalProcessCount = nil }
            if !topCPUItems.isEmpty { topCPUItems = [] }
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

    /// Non-blocking icon resolution for scrolling lists: returns cached icons immediately and resolves
    /// unknown PID paths + `.app` icons in coalesced off-main-thread batches.
    func icon(for row: ProcessRow) -> ProcessIcon {
        if let cachedPath = pathCache[row.id] {
            return iconCache.icon(name: row.name, path: cachedPath)
        }
        enqueuePathResolution(for: row)
        return iconCache.icon(name: row.name, path: "")
    }

    private func enqueuePathResolution(for row: ProcessRow) {
        guard pathCache[row.id] == nil, inFlightPaths.insert(row.id).inserted else { return }
        pendingPathQueue.append((row.id, row.pid, row.start))
        guard !pathBatchScheduled else { return }
        pathBatchScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushPathBatch() }
        }
    }

    private func flushPathBatch() {
        pathBatchScheduled = false
        guard !pendingPathQueue.isEmpty else { return }
        let batch = pendingPathQueue
        pendingPathQueue.removeAll(keepingCapacity: true)
        ProcessIconCache.loaderQueue.async { [weak self] in
            var resolved: [(id: ProcessRow.ID, path: String, appBundle: String?, cgIcon: CGImage?)] = []
            resolved.reserveCapacity(batch.count)
            var loadedApps: [String: CGImage] = [:]
            for item in batch {
                let path = ProcessScanner.resolvePath(pid: item.pid, start: item.start)
                let appBundle = ProcessIconCache.enclosingAppPath(for: path)
                var cg: CGImage?
                if let appBundle {
                    if let seen = loadedApps[appBundle] {
                        cg = seen
                    } else if let decoded = ProcessIconCache.loadRasterizedAppIconCG(appBundle) {
                        loadedApps[appBundle] = decoded
                        cg = decoded
                    }
                }
                resolved.append((item.id, path, appBundle, cg))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    var anyNewAppIcon = false
                    for entry in resolved {
                        self.inFlightPaths.remove(entry.id)
                        self.pathCache[entry.id] = entry.path
                        if let appBundle = entry.appBundle, let cg = entry.cgIcon {
                            self.iconCache.storeRasterizedAppIcon(cg, for: appBundle)
                            anyNewAppIcon = true
                        }
                    }
                    if anyNewAppIcon {
                        if self.isScrolling {
                            self.pendingIconRevisionBump = true
                        } else {
                            self.iconRevision &+= 1
                        }
                    }
                }
            }
        }
    }

    private func updateTopCPUItems(from rows: [ProcessRow]) {
        guard !rows.isEmpty else {
            if !topCPUItems.isEmpty { topCPUItems = [] }
            return
        }
        var best: [ProcessRow] = []
        best.reserveCapacity(3)
        for row in rows {
            if best.count < 3 {
                best.append(row)
                var j = best.count - 1
                while j > 0 && (best[j].cpuPercent > best[j - 1].cpuPercent
                    || (best[j].cpuPercent == best[j - 1].cpuPercent && best[j].memoryBytes > best[j - 1].memoryBytes)) {
                    best.swapAt(j, j - 1)
                    j -= 1
                }
            } else if row.cpuPercent > best[2].cpuPercent
                || (row.cpuPercent == best[2].cpuPercent && row.memoryBytes > best[2].memoryBytes) {
                best[2] = row
                var j = 2
                while j > 0 && (best[j].cpuPercent > best[j - 1].cpuPercent
                    || (best[j].cpuPercent == best[j - 1].cpuPercent && best[j].memoryBytes > best[j - 1].memoryBytes)) {
                    best.swapAt(j, j - 1)
                    j -= 1
                }
            }
        }
        let next = best.map {
            ProcessDisplayItem(id: .process($0.id), primary: $0, memberCount: 1,
                               cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes, threads: $0.threads)
        }
        if !Self.visuallyEqual(topCPUItems, next, selected: nil) {
            topCPUItems = next
        }
    }

    func focusProcess(_ row: ProcessRow) {
        if !query.isEmpty { query = "" }
        sort = .cpu
        let targetID: ProcessDisplayItem.ID = groupByName ? .name(row.name.lowercased()) : .process(row.id)
        if let matched = items.first(where: { $0.id == targetID }) {
            copiedField = nil
            selection = matched.id
            if matched.isGroup {
                retainedGroupID = matched.id
                directory = ""
                commandLine = ""
                selectedPath = ""
            } else {
                loadDetails(for: matched.primary)
            }
        } else {
            copiedField = nil
            selection = targetID
            if !groupByName { loadDetails(for: row) }
            rebuild(userInitiated: true)
        }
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
        isScrolling = false
        deferredRows = nil
        hasDeferredRows = false
        pendingIconRevisionBump = false
        inFlightPaths.removeAll()
        pendingPathQueue.removeAll()
        pathBatchScheduled = false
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
        previousGroupMember.removeAll()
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

    func toggleColumnSort(_ column: ProcessSortColumn) {
        if activeSortColumn == column {
            sortOrder.ascending.toggle()
        } else {
            switch column {
            case .name: sortOrder = SortOrder(metric: .name, ascending: true)
            case .pid: sortOrder = SortOrder(metric: sort, ascending: !groupByName, byPID: true)
            case .cpu: sortOrder = SortOrder(metric: .cpu, ascending: false)
            case .memory: sortOrder = SortOrder(metric: .memory, ascending: false)
            }
        }
        rebuild(userInitiated: true)
    }

    @inline(never)
    private static func orderedBefore(
        column: ProcessSortColumn,
        ascending: Bool,
        byThreads: Bool,
        lhsName: String, lhsCPU: Double, lhsMemory: UInt64, lhsPID: Int32, lhsThreads: Int,
        rhsName: String, rhsCPU: Double, rhsMemory: UInt64, rhsPID: Int32, rhsThreads: Int
    ) -> Bool {
        switch column {
        case .name:
            if lhsName != rhsName {
                let order = fastNameCompare(lhsName, rhsName)
                if order != .orderedSame {
                    return ascending ? (order == .orderedAscending) : (order == .orderedDescending)
                }
            }
        case .pid:
            if byThreads {
                if lhsThreads != rhsThreads {
                    return ascending ? (lhsThreads < rhsThreads) : (lhsThreads > rhsThreads)
                }
            } else if lhsPID != rhsPID {
                return ascending ? (lhsPID < rhsPID) : (lhsPID > rhsPID)
            }
        case .memory:
            if lhsMemory != rhsMemory {
                return ascending ? (lhsMemory < rhsMemory) : (lhsMemory > rhsMemory)
            }
        case .cpu:
            break
        }
        // Keep equally displayed CPU scores in a stable order across samples.
        let reverseCPU = column == .cpu && ascending
        let lhsScore = processCPUTenths(lhsCPU)
        let rhsScore = processCPUTenths(rhsCPU)
        if lhsScore != rhsScore { return reverseCPU ? lhsScore < rhsScore : lhsScore > rhsScore }
        if lhsMemory != rhsMemory { return reverseCPU ? lhsMemory < rhsMemory : lhsMemory > rhsMemory }
        return lhsPID < rhsPID
    }

    @inline(never)
    private static func sortProcessRows(
        _ rows: inout [ProcessRow],
        column: ProcessSortColumn,
        ascending: Bool,
        byThreads: Bool = false
    ) {
        rows.sort { lhs, rhs in
            orderedBefore(
                column: column, ascending: ascending, byThreads: byThreads,
                lhsName: lhs.name, lhsCPU: lhs.cpuPercent, lhsMemory: lhs.memoryBytes, lhsPID: lhs.pid, lhsThreads: lhs.threads,
                rhsName: rhs.name, rhsCPU: rhs.cpuPercent, rhsMemory: rhs.memoryBytes, rhsPID: rhs.pid, rhsThreads: rhs.threads
            )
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
        let terms = searchTerms
        let filtered = terms.isEmpty ? snapshot : snapshot.filter { row in
            terms.allSatisfy { term in
                row.pid == term.pid || row.name.localizedCaseInsensitiveContains(term.text)
            }
        }
        let column = self.activeSortColumn
        let ascending = self.sortAscending
        let limit = (column == .name || column == .pid || displayLimit == 0) ? Int.max : displayLimit
        let memberColumn: ProcessSortColumn = column == .memory ? .memory : .cpu
        defer { rankedScratch.removeAll(keepingCapacity: true) }
        var top: [ProcessDisplayItem]
        if groupByName {
            groupIndexByName.removeAll(keepingCapacity: true)
            groupBuckets.removeAll(keepingCapacity: true)
            previousGroupMember.removeAll(keepingCapacity: true)
            previousGroupMember.reserveCapacity(filtered.count)
            for (index, row) in filtered.enumerated() {
                if let idx = groupIndexByName[row.name] {
                    previousGroupMember.append(groupBuckets[idx].head)
                    groupBuckets[idx].head = index
                    groupBuckets[idx].count += 1
                } else {
                    groupIndexByName[row.name] = groupBuckets.count
                    groupBuckets.append(GroupBucket(head: index))
                    previousGroupMember.append(-1)
                }
            }
            var groups: [ProcessDisplayItem] = []
            groups.reserveCapacity(groupBuckets.count)
            let activeGroupID = selection ?? retainedGroupID
            for bucket in groupBuckets {
                let head = filtered[bucket.head]
                if bucket.count == 1 {
                    groups.append(ProcessDisplayItem(id: .name(head.name), primary: head, memberCount: 1,
                                                     cpuPercent: head.cpuPercent, memoryBytes: head.memoryBytes, threads: head.threads))
                } else {
                    let id = ProcessDisplayItem.ID.name(head.name)
                    if activeGroupID == id {
                        // Only sort members when this group is expanded to display its top-12 members.
                        rankedScratch.removeAll(keepingCapacity: true)
                        var index = bucket.head
                        while index >= 0 {
                            rankedScratch.append(filtered[index])
                            index = previousGroupMember[index]
                        }
                        Self.sortProcessRows(&rankedScratch, column: memberColumn, ascending: false)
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
                        let preview = Array(rankedScratch.prefix(12))
                        groups.append(ProcessDisplayItem(id: id, primary: primary, memberCount: rankedScratch.count,
                                                         previewMembers: preview, cpuPercent: cpu,
                                                         memoryBytes: memory, threads: threads))
                    } else {
                        var primary = head
                        var cpu = 0.0
                        var memory: UInt64 = 0
                        var threads = 0
                        var index = bucket.head
                        while index >= 0 {
                            let member = filtered[index]
                            if member.pid < primary.pid { primary = member }
                            cpu += member.cpuPercent
                            memory &+= member.memoryBytes
                            threads += member.threads
                            index = previousGroupMember[index]
                        }
                        groups.append(ProcessDisplayItem(id: id, primary: primary, memberCount: bucket.count,
                                                         previewMembers: [], cpuPercent: cpu,
                                                         memoryBytes: memory, threads: threads))
                    }
                }
            }
            groups.sort {
                Self.orderedBefore(
                    column: column, ascending: ascending, byThreads: true,
                    lhsName: $0.name, lhsCPU: $0.cpuPercent, lhsMemory: $0.memoryBytes, lhsPID: $0.primary.pid, lhsThreads: $0.threads,
                    rhsName: $1.name, rhsCPU: $1.cpuPercent, rhsMemory: $1.memoryBytes, rhsPID: $1.primary.pid, rhsThreads: $1.threads
                )
            }
            top = groups.count > limit ? Array(groups.prefix(limit)) : groups
            if let selection, !top.contains(where: { $0.id == selection }),
               let pinned = groups.first(where: { $0.id == selection }) {
                top.append(pinned)
            }
        } else {
            let isBefore: (ProcessRow, ProcessRow) -> Bool = { a, b in
                Self.orderedBefore(
                    column: column, ascending: ascending, byThreads: false,
                    lhsName: a.name, lhsCPU: a.cpuPercent, lhsMemory: a.memoryBytes, lhsPID: a.pid, lhsThreads: a.threads,
                    rhsName: b.name, rhsCPU: b.cpuPercent, rhsMemory: b.memoryBytes, rhsPID: b.pid, rhsThreads: b.threads
                )
            }
            var pinnedRow: ProcessRow?
            let targetSelID: ProcessRow.ID?
            if case let .process(id)? = selection { targetSelID = id } else { targetSelID = nil }
            if limit < filtered.count / 2 {
                // Partial top-K selection avoids full O(N log N) sort over ~400 processes on 0.25s ticks.
                rankedScratch.removeAll(keepingCapacity: true)
                rankedScratch.reserveCapacity(limit + 1)
                for row in filtered {
                    if row.id == targetSelID { pinnedRow = row }
                    if rankedScratch.count == limit && !isBefore(row, rankedScratch[limit - 1]) {
                        continue
                    }
                    var lo = 0, hi = rankedScratch.count
                    while lo < hi {
                        let mid = (lo + hi) >> 1
                        if isBefore(row, rankedScratch[mid]) { hi = mid } else { lo = mid + 1 }
                    }
                    rankedScratch.insert(row, at: lo)
                    if rankedScratch.count > limit { rankedScratch.removeLast() }
                }
            } else {
                rankedScratch.append(contentsOf: filtered)
                Self.sortProcessRows(&rankedScratch, column: column, ascending: ascending)
                if rankedScratch.count > limit, let targetSelID {
                    pinnedRow = rankedScratch.first { $0.id == targetSelID }
                }
            }
            let slice = rankedScratch.prefix(limit)
            top = []
            top.reserveCapacity(slice.count + 1)
            for row in slice {
                top.append(ProcessDisplayItem(id: .process(row.id), primary: row, memberCount: 1,
                                              cpuPercent: row.cpuPercent, memoryBytes: row.memoryBytes, threads: row.threads))
            }
            if let pinned = pinnedRow, !top.contains(where: { $0.id == .process(pinned.id) }) {
                top.append(ProcessDisplayItem(id: .process(pinned.id), primary: pinned, memberCount: 1,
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
