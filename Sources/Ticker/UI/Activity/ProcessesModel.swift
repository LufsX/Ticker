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

enum ProcessSortColumn: String, Equatable, Identifiable {
    case name
    case pid
    case cpu
    case memory
    case diskIO
    case wakeups

    var id: Self { self }

    init(_ sort: ProcessSort) {
        switch sort {
        case .cpu: self = .cpu
        case .memory: self = .memory
        case .name: self = .name
        }
    }

    static let pickerCases: [ProcessSortColumn] = [.cpu, .memory, .diskIO, .wakeups, .name]

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存")
        case .diskIO: return L("磁盘 I/O")
        case .wakeups: return L("唤醒/秒")
        case .name: return L("名称")
        case .pid: return "PID"
        }
    }

    var compactTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存")
        case .diskIO: return "I/O"
        case .wakeups: return L("唤醒/秒")
        case .name: return L("名称")
        case .pid: return "PID"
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
    let diskReadPerSec: Double
    let diskWritePerSec: Double
    let wakeupsPerSec: Double

    static func single(_ row: ProcessRow, id: ID? = nil) -> Self {
        Self(
            id: id ?? .process(row.id),
            primary: row,
            memberCount: 1,
            previewMembers: [],
            cpuPercent: row.cpuPercent,
            memoryBytes: row.memoryBytes,
            threads: row.threads,
            diskReadPerSec: row.diskReadPerSec,
            diskWritePerSec: row.diskWritePerSec,
            wakeupsPerSec: row.wakeupsPerSec
        )
    }

    var diskIOPerSec: Double { diskReadPerSec + diskWritePerSec }
    var name: String { primary.name }
    var isGroup: Bool { memberCount > 1 }

    @inline(never)
    static func visuallyMatches(_ a: ProcessDisplayItem, _ b: ProcessDisplayItem, includeDetail: Bool) -> Bool {
        let aBand = a.cpuPercent >= 100 ? 2 : (a.cpuPercent >= 50 ? 1 : 0)
        let bBand = b.cpuPercent >= 100 ? 2 : (b.cpuPercent >= 50 ? 1 : 0)
        guard a.id == b.id, a.primary.id == b.primary.id, a.name == b.name,
              a.memberCount == b.memberCount, a.threads == b.threads,
              aBand == bBand,
              processCPUTenths(a.cpuPercent) == processCPUTenths(b.cpuPercent),
              memoryDisplayKey(a.memoryBytes) == memoryDisplayKey(b.memoryBytes),
              diskRateDisplayKey(a.diskIOPerSec) == diskRateDisplayKey(b.diskIOPerSec),
              wakeupsDisplayKey(a.wakeupsPerSec) == wakeupsDisplayKey(b.wakeupsPerSec) else {
            return false
        }
        guard includeDetail else { return true }
        guard diskRateDisplayKey(a.diskReadPerSec) == diskRateDisplayKey(b.diskReadPerSec),
              diskRateDisplayKey(a.diskWritePerSec) == diskRateDisplayKey(b.diskWritePerSec) else {
            return false
        }
        if a.isGroup {
            let am = a.previewMembers, bm = b.previewMembers
            guard am.count == bm.count else { return false }
            for j in 0..<am.count {
                let ma = am[j], mb = bm[j]
                if ma.id != mb.id
                    || processCPUTenths(ma.cpuPercent) != processCPUTenths(mb.cpuPercent)
                    || memoryDisplayKey(ma.memoryBytes) != memoryDisplayKey(mb.memoryBytes) {
                    return false
                }
            }
        }
        return true
    }
}

@inline(never)
func diskRateDisplayKey(_ bytesPerSec: Double) -> Int {
    guard bytesPerSec.isFinite, bytesPerSec >= 1 else { return 0 }
    var value = bytesPerSec
    var unit = 0
    while value >= (unit == 0 ? 1000 : 999.95), unit < 4 {
        value /= 1000
        unit += 1
    }
    let scaled = unit > 0 ? Int((value * 10).rounded()) : Int(value.rounded())
    return ((unit + 1) << 16) | scaled
}

@inline(never)
func wakeupsDisplayKey(_ wakeupsPerSec: Double) -> Int {
    guard wakeupsPerSec.isFinite, wakeupsPerSec >= 0.5 else { return 0 }
    if wakeupsPerSec < 999.5 {
        return Int(wakeupsPerSec.rounded())
    }
    return 1_000_000 + Int((wakeupsPerSec / 100).rounded())
}

@inline(never)
func formatProcessDiskRate(_ bytesPerSec: Double) -> String {
    guard bytesPerSec.isFinite, bytesPerSec >= 1 else { return "—" }
    return MetricFormat.display("disk.io", bytesPerSec)
}

@inline(never)
func formatProcessWakeups(_ wakeupsPerSec: Double) -> String {
    guard wakeupsPerSec.isFinite, wakeupsPerSec >= 0.5 else { return "—" }
    if wakeupsPerSec < 999.5 {
        return "\(Int(wakeupsPerSec.rounded()))/s"
    }
    let k = wakeupsPerSec / 1000
    if k >= 99.95 {
        return "\(Int(k.rounded()))k/s"
    }
    let tenths = Int((k * 10).rounded())
    return "\(tenths / 10).\(tenths % 10)k/s"
}

func processCPUTenths(_ percent: Double) -> Int {
    percent >= 99.95 ? Int(percent.rounded()) * 10 : Int((percent * 10).rounded())
}

/// Matches `MetricFormat.display("mem.used", ...)` precision without allocating strings,
/// so tiny page-level fluctuations that render identically skip SwiftUI and AppKit redraws.
@inline(never)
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
        var column: ProcessSortColumn
        var ascending: Bool
    }

    private var sortOrder = SortOrder(column: .cpu, ascending: false)
    @ObservationIgnored private var lastBaseSort: ProcessSort = .cpu
    var sort: ProcessSort {
        get {
            switch sortOrder.column {
            case .cpu: return .cpu
            case .memory: return .memory
            case .name: return .name
            case .pid, .diskIO, .wakeups: return lastBaseSort
            }
        }
        set {
            lastBaseSort = newValue
            let order = SortOrder(column: ProcessSortColumn(newValue), ascending: newValue == .name)
            guard sortOrder != order else { return }
            sortOrder = order
            rebuild(userInitiated: true)
        }
    }
    var sortAscending: Bool { sortOrder.ascending }
    var activeSortColumn: ProcessSortColumn { sortOrder.column }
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
    var selection: ProcessDisplayItem.ID? {
        didSet {
            if selection != oldValue {
                clearAssociatedPorts()
                if let pin = overviewPin, selection != .process(pin.id) {
                    overviewPin = nil
                    items.removeAll { $0.id == .process(pin.id) }
                    visibleProcessCount = items.count
                }
            }
        }
    }
    private(set) var associatedPorts: [PortRow] = []
    var directory = ""
    var commandLine = ""
    var selectedPath = ""
    var copiedField: String?
    var processAction = ActivityActionState()
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused {
                deferredRows = nil
                hasDeferredRows = false
            }
            onPausedChange?(isPaused)
        }
    }
    private(set) var displayLimit = 40
    @ObservationIgnored private(set) var isScrolling = false

    private struct GroupBucket {
        var head: Int
        var count = 1
        var primary: Int
        var metrics: SortMetrics
        var diskRead: Double
        var diskWrite: Double

        init(index: Int, row: ProcessRow) {
            head = index
            primary = index
            metrics = SortMetrics(row)
            diskRead = row.diskReadPerSec
            diskWrite = row.diskWritePerSec
        }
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
    @ObservationIgnored private var indexScratch: [Int] = []
    @ObservationIgnored private var lastSampleAt: Double = 0
    @ObservationIgnored private var lastReorderAt: Double = 0
    @ObservationIgnored private var retainedGroupID: ProcessDisplayItem.ID?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var defaults = Config.Ports()
    @ObservationIgnored private var pendingFocusTarget: ProcessRow.ID?
    @ObservationIgnored private var pendingFocusPID: Int32?
    @ObservationIgnored private var copyResetTask: Task<Void, Never>?
    private let iconCache = ProcessIconCache.shared
    @ObservationIgnored var onRescan: (() -> Void)?
    @ObservationIgnored var onPausedChange: ((Bool) -> Void)?
    @ObservationIgnored var onInspectPort: ((PortRow) -> Void)?
    @ObservationIgnored private var associatedPortsWork: DispatchWorkItem?
    @ObservationIgnored private var associatedPortsRevision = 0
    @ObservationIgnored private var cachedChildCount: (pid: Int32, count: Int)?
    @ObservationIgnored private var pathGeneration = 0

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

    @ObservationIgnored private var overviewRows: [ProcessRow]?

    var hasOverviewSample: Bool { overviewRows != nil }

    func updateOverview(_ rows: [ProcessRow]) {
        deferredRows = nil
        hasDeferredRows = false
        isScrolling = false
        overviewRows = rows
        updateTopCPUItems(from: rows)
    }

    func restoreOverviewSample() {
        guard !isPaused, let overviewRows else { return }
        update(overviewRows)
    }

    func update(_ rows: [ProcessRow]?) {
        if isScrolling && rows != nil {
            deferredRows = rows
            hasDeferredRows = true
            return
        }
        let hadOverview = overviewRows != nil || overviewPin != nil
        overviewPin = nil
        overviewRows = nil
        guard rows != snapshot || hadOverview else { return }
        snapshot = rows
        cachedChildCount = nil
        if let rows {
            if totalProcessCount != rows.count { totalProcessCount = rows.count }
            if pathCache.count > rows.count + 32 {
                let live = Set(rows.lazy.map(\.id))
                pathCache = pathCache.filter { live.contains($0.key) }
            }
            updateTopCPUItems(from: rows)
            if pendingFocusTarget != nil || pendingFocusPID != nil {
                let matched = pendingFocusTarget.flatMap { id in rows.first { $0.id == id } }
                    ?? pendingFocusPID.flatMap { pid in rows.first { $0.pid == pid } }
                pendingFocusTarget = nil
                pendingFocusPID = nil
                if let matched {
                    applySelection(
                        id: groupByName ? .name(matched.name) : .process(matched.id),
                        row: matched,
                        isGroup: groupByName
                    )
                }
            }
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
        let generation = pathGeneration
        let cacheGeneration = iconCache.generation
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
                    guard let self, self.pathGeneration == generation else { return }
                    var anyNewAppIcon = false
                    var anyNewPath = false
                    for entry in resolved {
                        self.inFlightPaths.remove(entry.id)
                        if self.pathCache[entry.id] == nil && !entry.path.isEmpty {
                            anyNewPath = true
                        }
                        self.pathCache[entry.id] = entry.path
                        if let appBundle = entry.appBundle, let cg = entry.cgIcon, self.iconCache.generation == cacheGeneration {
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
                    if anyNewPath && !self.query.isEmpty && !self.isScrolling {
                        self.rebuild(userInitiated: false)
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
        let higher: (ProcessRow, ProcessRow) -> Bool = {
            $0.cpuPercent > $1.cpuPercent || ($0.cpuPercent == $1.cpuPercent && $0.memoryBytes > $1.memoryBytes)
        }
        for row in rows {
            if best.count < 3 {
                best.append(row)
            } else if higher(row, best[2]) {
                best[2] = row
            } else {
                continue
            }
            var j = best.count - 1
            while j > 0 && higher(best[j], best[j - 1]) {
                best.swapAt(j, j - 1)
                j -= 1
            }
        }
        let next = best.map { ProcessDisplayItem.single($0) }
        if !Self.visuallyEqual(topCPUItems, next, selected: nil) {
            topCPUItems = next
        }
    }

    func parentProcess(for row: ProcessRow) -> ProcessRow? {
        guard row.ppid > 0, row.ppid != row.pid, let snapshot else { return nil }
        return snapshot.first { $0.pid == row.ppid }
    }

    @inline(never)
    func childCount(for pid: Int32) -> Int {
        guard pid > 0, let snapshot else { return 0 }
        if let cachedChildCount, cachedChildCount.pid == pid { return cachedChildCount.count }
        var childrenByParent: [Int32: [Int32]] = [:]
        for row in snapshot where row.pid > 0 && row.ppid > 0 && row.pid != row.ppid {
            childrenByParent[row.ppid, default: []].append(row.pid)
        }
        var visited: Set<Int32> = [pid]
        var queue: [Int32] = [pid]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            if let children = childrenByParent[current] {
                for child in children where visited.insert(child).inserted {
                    queue.append(child)
                }
            }
        }
        let count = visited.count - 1
        cachedChildCount = (pid, count)
        return count
    }

    private func applySelection(
        id: ProcessDisplayItem.ID,
        row: ProcessRow,
        isGroup: Bool,
        rebuildNow: Bool = false,
        userInitiated: Bool = false
    ) {
        clearCopiedFeedback()
        selection = id
        if isGroup {
            retainedGroupID = id
            directory = ""
            commandLine = ""
            selectedPath = ""
        } else {
            loadDetails(for: row)
        }
        if rebuildNow {
            rebuild(userInitiated: userInitiated)
        }
    }

    // An explicit jump can target a process started after the list was paused.
    // Pin only that row while selected and keep the frozen snapshot for sorting and filtering.
    @ObservationIgnored private var overviewPin: ProcessRow?

    func focusOverviewProcess(_ row: ProcessRow) {
        if isPaused, snapshot?.contains(where: { $0.id == row.id }) != true {
            if !query.isEmpty { query = "" }
            let id = ProcessDisplayItem.ID.process(row.id)
            applySelection(id: id, row: row, isGroup: false)
            overviewPin = row
            rebuild(userInitiated: true)
        } else {
            focusProcess(row)
        }
    }

    func focusProcess(_ row: ProcessRow) {
        pendingFocusTarget = nil
        pendingFocusPID = nil
        if !query.isEmpty { query = "" }
        let targetID: ProcessDisplayItem.ID = groupByName ? .name(row.name) : .process(row.id)
        if let matched = items.first(where: { $0.id == targetID }) {
            applySelection(id: matched.id, row: matched.primary, isGroup: matched.isGroup, rebuildNow: matched.isGroup, userInitiated: true)
        } else {
            applySelection(id: targetID, row: row, isGroup: groupByName, rebuildNow: true, userInitiated: true)
        }
    }

    func focusProcess(pid: Int32, start: UInt64 = 0) {
        if !query.isEmpty { query = "" }
        if groupByName { groupByName = false }
        if let row = snapshot?.first(where: { $0.pid == pid && (start == 0 || $0.start == start) })
            ?? snapshot?.first(where: { $0.pid == pid }) {
            focusProcess(row)
        } else {
            pendingFocusTarget = start > 0 ? ProcessRow.ID(pid: pid, start: start) : nil
            pendingFocusPID = pid
            onRescan?()
        }
    }

    func highlight(_ item: ProcessDisplayItem) {
        guard selection != item.id else { return }
        applySelection(id: item.id, row: item.primary, isGroup: item.isGroup, rebuildNow: item.isGroup)
    }

    func select(_ item: ProcessDisplayItem) {
        if selection == item.id {
            clearCopiedFeedback()
            selection = nil
            return
        }
        applySelection(id: item.id, row: item.primary, isGroup: item.isGroup, rebuildNow: item.isGroup)
    }

    private func loadDetails(for row: ProcessRow) {
        selectedPath = resolvedPath(for: row)
        let details = ProcessScanner.inspectDetails(pid: row.pid, start: row.start)
        directory = details.cwd
        commandLine = details.cmd
        loadAssociatedPorts(for: row.id)
    }

    private func clearAssociatedPorts() {
        associatedPortsRevision &+= 1
        associatedPortsWork?.cancel()
        associatedPortsWork = nil
        if !associatedPorts.isEmpty { associatedPorts = [] }
    }

    private func loadAssociatedPorts(for id: ProcessRow.ID) {
        clearAssociatedPorts()
        let revision = associatedPortsRevision
        let work = DispatchWorkItem { [weak self] in
            let ports = PortScanner.listeningPorts(for: id)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.associatedPortsRevision == revision else { return }
                self.associatedPortsWork = nil
                if self.associatedPorts != ports { self.associatedPorts = ports }
            }
        }
        associatedPortsWork = work
        DispatchQueue.global(qos: .utility).async(execute: work)
    }

    func copy(_ text: String, field: String) {
        copiedField = field
        activityCopyToPasteboard(text, resetTask: &copyResetTask) { [weak self] in
            guard let self else { return }
            if self.copiedField == field { self.copiedField = nil }
            self.copyResetTask = nil
        }
    }

    func clearCopiedFeedback() {
        copyResetTask?.cancel()
        copyResetTask = nil
        if copiedField != nil { copiedField = nil }
    }

    func revealInFinder(_ path: String) {
        activityRevealInFinder(path)
    }

    func close() {
        isPaused = false
        isScrolling = false
        deferredRows = nil
        hasDeferredRows = false
        pendingIconRevisionBump = false
        pathGeneration &+= 1
        inFlightPaths.removeAll()
        pendingPathQueue.removeAll()
        pathBatchScheduled = false
        processAction = ActivityActionState()
        pendingFocusTarget = nil
        pendingFocusPID = nil
        selection = nil
        clearAssociatedPorts()
        clearCopiedFeedback()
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
        indexScratch.removeAll()
        update(nil)
    }

    func tick() {
        guard processAction.waitingFor != nil else { return }
        var next = processAction
        let refresh = next.tick(childCount: { self.childCount(for: $0) })
        if next != processAction { processAction = next }
        if refresh { onRescan?() }
    }

    func requestEnd(_ row: ProcessRow) {
        if processAction.request(.init(pid: row.pid, start: row.start, name: row.name), config: defaults) {
            onRescan?()
        }
    }

    func requestEndTree(_ row: ProcessRow) {
        let count = childCount(for: row.pid)
        if processAction.request(.init(pid: row.pid, start: row.start, name: row.name), config: defaults, treeChildCount: count) {
            onRescan?()
        }
    }

    func confirmAction() {
        if processAction.confirm(treeRows: snapshot ?? []) {
            onRescan?()
        }
    }

    func requestForceAction() {
        let remaining = processAction.waitingFor.map { childCount(for: $0.pid) } ?? 0
        processAction.requestForce(remainingChildren: remaining)
    }

    func selectSortColumn(_ column: ProcessSortColumn) {
        switch column {
        case .cpu: lastBaseSort = .cpu
        case .memory: lastBaseSort = .memory
        case .name: lastBaseSort = .name
        case .pid, .diskIO, .wakeups: break
        }
        let defaultAscending = (column == .name) || (column == .pid && !groupByName)
        let order = SortOrder(column: column, ascending: defaultAscending)
        guard sortOrder != order else { return }
        sortOrder = order
        rebuild(userInitiated: true)
    }

    func toggleColumnSort(_ column: ProcessSortColumn) {
        if activeSortColumn == column {
            sortOrder.ascending.toggle()
            rebuild(userInitiated: true)
        } else {
            selectSortColumn(column)
        }
    }

    private struct SortMetrics {
        let name: String
        var cpu: Double
        var memory: UInt64
        var pid: Int32
        var threads: Int
        var diskIO: Double
        var wakeups: Double

        init(_ row: ProcessRow) {
            name = row.name
            cpu = row.cpuPercent
            memory = row.memoryBytes
            pid = row.pid
            threads = row.threads
            diskIO = row.diskReadPerSec + row.diskWritePerSec
            wakeups = row.wakeupsPerSec
        }
    }

    @inline(never)
    private static func orderedBefore(
        _ lhs: SortMetrics,
        _ rhs: SortMetrics,
        column: ProcessSortColumn,
        ascending: Bool,
        byThreads: Bool
    ) -> Bool {
        switch column {
        case .name:
            if lhs.name != rhs.name {
                let order = fastNameCompare(lhs.name, rhs.name)
                if order != .orderedSame {
                    return ascending ? (order == .orderedAscending) : (order == .orderedDescending)
                }
            }
        case .pid:
            if byThreads {
                if lhs.threads != rhs.threads { return ascending ? (lhs.threads < rhs.threads) : (lhs.threads > rhs.threads) }
            } else if lhs.pid != rhs.pid {
                return ascending ? (lhs.pid < rhs.pid) : (lhs.pid > rhs.pid)
            }
        case .memory:
            if lhs.memory != rhs.memory { return ascending ? (lhs.memory < rhs.memory) : (lhs.memory > rhs.memory) }
        case .diskIO:
            let l = diskRateDisplayKey(lhs.diskIO), r = diskRateDisplayKey(rhs.diskIO)
            if l != r { return ascending ? (l < r) : (l > r) }
        case .wakeups:
            let l = wakeupsDisplayKey(lhs.wakeups), r = wakeupsDisplayKey(rhs.wakeups)
            if l != r { return ascending ? (l < r) : (l > r) }
        case .cpu:
            break
        }
        // Keep equally displayed CPU scores in a stable order across samples.
        let reverseCPU = column == .cpu && ascending
        let lhsScore = processCPUTenths(lhs.cpu)
        let rhsScore = processCPUTenths(rhs.cpu)
        if lhsScore != rhsScore { return reverseCPU ? lhsScore < rhsScore : lhsScore > rhsScore }
        if lhs.memory != rhs.memory { return reverseCPU ? lhs.memory < rhs.memory : lhs.memory > rhs.memory }
        return lhs.pid < rhs.pid
    }

    @inline(never)
    private static func insertTopRow(
        _ row: ProcessRow,
        into dst: inout [ProcessRow],
        limit: Int,
        column: ProcessSortColumn,
        ascending: Bool
    ) {
        let key = SortMetrics(row)
        if dst.count == limit && !orderedBefore(key, SortMetrics(dst[limit - 1]), column: column, ascending: ascending, byThreads: false) {
            return
        }
        var lo = 0, hi = dst.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if orderedBefore(key, SortMetrics(dst[mid]), column: column, ascending: ascending, byThreads: false) {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        dst.insert(row, at: lo)
        if dst.count > limit { dst.removeLast() }
    }

    @inline(never)
    private func buildGroupedItems(
        from filtered: [ProcessRow],
        column: ProcessSortColumn,
        ascending: Bool,
        limit: Int
    ) -> [ProcessDisplayItem] {
        let memberColumn: ProcessSortColumn = switch column {
        case .memory: .memory
        case .diskIO: .diskIO
        case .wakeups: .wakeups
        default: .cpu
        }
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
                groupBuckets.append(GroupBucket(index: index, row: row))
                previousGroupMember.append(-1)
            }
        }
        // Visit members in their existing order to preserve floating-point sums and ties.
        for i in groupBuckets.indices where groupBuckets[i].count > 1 {
            var bucket = groupBuckets[i]
            let first = filtered[bucket.head]
            bucket.metrics = SortMetrics(first)
            bucket.primary = bucket.head
            bucket.diskRead = first.diskReadPerSec
            bucket.diskWrite = first.diskWritePerSec
            var index = previousGroupMember[bucket.head]
            while index >= 0 {
                let member = filtered[index]
                if member.pid < bucket.metrics.pid {
                    bucket.primary = index
                    bucket.metrics.pid = member.pid
                }
                bucket.metrics.cpu += member.cpuPercent
                bucket.metrics.memory &+= member.memoryBytes
                bucket.metrics.threads += member.threads
                bucket.metrics.wakeups += member.wakeupsPerSec
                bucket.diskRead += member.diskReadPerSec
                bucket.diskWrite += member.diskWritePerSec
                index = previousGroupMember[index]
            }
            bucket.metrics.diskIO = bucket.diskRead + bucket.diskWrite
            groupBuckets[i] = bucket
        }
        func precedes(_ a: Int, _ b: Int) -> Bool {
            Self.orderedBefore(groupBuckets[a].metrics, groupBuckets[b].metrics,
                               column: column, ascending: ascending, byThreads: true)
        }
        if limit < groupBuckets.count {
            indexScratch.removeAll(keepingCapacity: true)
            indexScratch.reserveCapacity(limit + 1)
            for index in groupBuckets.indices {
                if indexScratch.count == limit, !precedes(index, indexScratch[limit - 1]) { continue }
                var lo = 0, hi = indexScratch.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if precedes(index, indexScratch[mid]) { hi = mid } else { lo = mid + 1 }
                }
                indexScratch.insert(index, at: lo)
                if indexScratch.count > limit { indexScratch.removeLast() }
            }
            if case let .name(name)? = selection, let pinned = groupIndexByName[name], !indexScratch.contains(pinned) {
                indexScratch.append(pinned)
            }
        } else {
            activitySortIndices(&indexScratch, count: groupBuckets.count, by: precedes)
        }
        let activeGroupID = selection ?? retainedGroupID
        var top: [ProcessDisplayItem] = []
        top.reserveCapacity(indexScratch.count)
        for index in indexScratch {
            let bucket = groupBuckets[index], primary = filtered[bucket.primary]
            let id = ProcessDisplayItem.ID.name(primary.name)
            if bucket.count == 1 {
                top.append(.single(primary, id: id))
                continue
            }
            let expanded = activeGroupID == id
            if expanded {
                rankedScratch.removeAll(keepingCapacity: true)
                var member = bucket.head
                while member >= 0 {
                    Self.insertTopRow(filtered[member], into: &rankedScratch, limit: 12, column: memberColumn, ascending: false)
                    member = previousGroupMember[member]
                }
            }
            let totals = bucket.metrics
            top.append(ProcessDisplayItem(id: id, primary: primary, memberCount: bucket.count,
                                          previewMembers: expanded ? rankedScratch : [], cpuPercent: totals.cpu,
                                          memoryBytes: totals.memory, threads: totals.threads, diskReadPerSec: bucket.diskRead,
                                          diskWritePerSec: bucket.diskWrite, wakeupsPerSec: totals.wakeups))
        }
        return top
    }

    @inline(never)
    private func buildFlatItems(
        from filtered: [ProcessRow],
        column: ProcessSortColumn,
        ascending: Bool,
        limit: Int
    ) -> [ProcessDisplayItem] {
        var pinnedRow: ProcessRow?
        let targetSelID: ProcessRow.ID?
        if case let .process(id)? = selection { targetSelID = id } else { targetSelID = nil }
        var top: [ProcessDisplayItem] = []
        if limit < filtered.count / 2 {
            // Partial top-K selection avoids full O(N log N) sort over ~400 processes on 0.25s ticks.
            rankedScratch.removeAll(keepingCapacity: true)
            rankedScratch.reserveCapacity(limit + 1)
            for row in filtered {
                if row.id == targetSelID { pinnedRow = row }
                Self.insertTopRow(row, into: &rankedScratch, limit: limit, column: column, ascending: ascending)
            }
            top.reserveCapacity(rankedScratch.count + 1)
            for row in rankedScratch { top.append(.single(row)) }
        } else {
            activitySortIndices(&indexScratch, count: filtered.count) { a, b in
                Self.orderedBefore(SortMetrics(filtered[a]), SortMetrics(filtered[b]), column: column, ascending: ascending, byThreads: false)
            }
            let take = min(limit, indexScratch.count)
            top.reserveCapacity(take + 1)
            var foundSelected = false
            for i in 0..<take {
                let row = filtered[indexScratch[i]]
                if row.id == targetSelID { foundSelected = true }
                top.append(.single(row))
            }
            if !foundSelected, let targetSelID {
                pinnedRow = filtered.first { $0.id == targetSelID }
            }
        }
        if let pinned = pinnedRow, !top.contains(where: { $0.id == .process(pinned.id) }) {
            top.append(.single(pinned))
        }
        return top
    }

    @inline(never)
    private func rebuild(userInitiated: Bool = false, sampleInterval: Double = 3.0, now: Double = 0) {
        guard snapshot != nil || overviewPin != nil else {
            if !items.isEmpty {
                items = []
                visibleProcessCount = 0
            }
            return
        }
        let snapshot = snapshot ?? []
        let terms = searchTerms
        let filtered = terms.isEmpty ? snapshot : snapshot.filter { row in
            let cachedPath = pathCache[row.id]
            return terms.allSatisfy { term in
                row.pid == term.pid
                    || row.name.localizedCaseInsensitiveContains(term.text)
                    || (cachedPath?.localizedCaseInsensitiveContains(term.text) == true)
            }
        }
        let column = self.activeSortColumn
        let ascending = self.sortAscending
        let limit = (column == .name || column == .pid || displayLimit == 0) ? Int.max : displayLimit
        defer { rankedScratch.removeAll(keepingCapacity: true) }
        var top = groupByName
            ? buildGroupedItems(from: filtered, column: column, ascending: ascending, limit: limit)
            : buildFlatItems(from: filtered, column: column, ascending: ascending, limit: limit)
        if let pin = overviewPin { top.append(.single(pin)) }
        if let selection {
            if let next = top.first(where: { $0.id == selection }) {
                if let old = items.first(where: { $0.id == selection }),
                   !next.isGroup && (old.isGroup || old.primary.id != next.primary.id) {
                    clearCopiedFeedback()
                    loadDetails(for: next.primary)
                }
            } else {
                self.selection = nil
            }
        }
        guard !Self.visuallyEqual(items, top, selected: selection ?? retainedGroupID) else { return }
        let commonCount = min(top.count, items.count)
        var firstDiff = commonCount
        for i in 0..<commonCount where top[i].id != items[i].id {
            firstDiff = i
            break
        }
        if (firstDiff < commonCount || top.count != items.count), !items.isEmpty, !top.isEmpty {
            if userInitiated {
                orderRevision &+= 1
            } else if firstDiff < min(5, top.count),
                      sampleInterval >= 1.0,
                      (now - lastReorderAt) >= 4.5,
                      (column == .memory || column == .diskIO || column == .wakeups || top[firstDiff].cpuPercent >= 3.0) {
                lastReorderAt = now
                orderRevision &+= 1
            }
        }
        items = top
        if visibleProcessCount != top.count { visibleProcessCount = top.count }
    }

    @inline(never)
    private static func visuallyEqual(_ lhs: [ProcessDisplayItem], _ rhs: [ProcessDisplayItem],
                                      selected: ProcessDisplayItem.ID?) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            let a = lhs[i]
            if !ProcessDisplayItem.visuallyMatches(a, rhs[i], includeDetail: a.id == selected) {
                return false
            }
        }
        return true
    }

}
