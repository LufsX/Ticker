import AppKit
import os
import SwiftUI

enum ProcessSort: String, CaseIterable, Identifiable {
    case cpu
    case memory
    case power
    case name

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存")
        case .power: return L("功耗")
        case .name: return L("名称")
        }
    }
}

enum ProcessSortColumn: String, Equatable, Identifiable {
    case name
    case pid
    case cpu
    case memory
    case power
    case diskIO
    case wakeups

    var id: Self { self }

    init(_ sort: ProcessSort) {
        switch sort {
        case .cpu: self = .cpu
        case .memory: self = .memory
        case .power: self = .power
        case .name: self = .name
        }
    }

    static let pickerCases: [ProcessSortColumn] = [.cpu, .memory, .power, .diskIO, .wakeups, .name]

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L("内存")
        case .power: return L("功耗")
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
        case .power: return L("功耗")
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
    let powerWatts: Double
    let peakMemoryBytes: UInt64
    var peakTitle: String { isGroup ? L("峰值合计") : L("峰值内存") }
    var peakText: String { peakMemoryBytes > 0 ? MetricFormat.display("mem.used", Double(peakMemoryBytes)) : "—" }
    let neuralMemoryBytes: UInt64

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
            wakeupsPerSec: row.wakeupsPerSec,
            powerWatts: row.powerWatts,
            peakMemoryBytes: row.peakMemoryBytes,
            neuralMemoryBytes: row.neuralMemoryBytes
        )
    }

    var diskIOPerSec: Double { diskReadPerSec + diskWritePerSec }
    var name: String { primary.name }
    var isGroup: Bool { memberCount > 1 }
    var metaSummary: String {
        if isGroup { return L("%d 个实例 · %d 线程", memberCount, threads) }
        let base = L("PID %d · %d 线程", Int(primary.pid), threads)
        return primary.nice > 0 ? L("%@ · Nice +%d", base, Int(primary.nice)) : base
    }

    @inline(never)
    static func visuallyMatches(_ a: ProcessDisplayItem, _ b: ProcessDisplayItem, includeDetail: Bool,
                                collapsedColumn: ProcessSortColumn? = nil) -> Bool {
        guard a.id == b.id, a.primary.id == b.primary.id, a.name == b.name,
              a.primary.isStopped == b.primary.isStopped, a.primary.nice == b.primary.nice,
              a.memberCount == b.memberCount, a.threads == b.threads,
              processCPUBand(a.cpuPercent) == processCPUBand(b.cpuPercent),
              processCPUTenths(a.cpuPercent) == processCPUTenths(b.cpuPercent),
              memoryDisplayKey(a.memoryBytes) == memoryDisplayKey(b.memoryBytes) else {
            return false
        }
        // Only a collapsed popover row can skip hidden rates. Keep both in the model
        // so expanding a row or switching columns immediately shows the latest values.
        if let collapsedColumn, !includeDetail {
            return a.headerRateKey(for: collapsedColumn) == b.headerRateKey(for: collapsedColumn)
        }
        guard diskRateDisplayKey(a.diskIOPerSec) == diskRateDisplayKey(b.diskIOPerSec),
              wakeupsDisplayKey(a.wakeupsPerSec) == wakeupsDisplayKey(b.wakeupsPerSec),
              powerDisplayKey(a.powerWatts) == powerDisplayKey(b.powerWatts) else {
            return false
        }
        guard includeDetail else { return true }
        guard diskRateDisplayKey(a.diskReadPerSec) == diskRateDisplayKey(b.diskReadPerSec),
              diskRateDisplayKey(a.diskWritePerSec) == diskRateDisplayKey(b.diskWritePerSec),
              memoryDisplayKey(a.peakMemoryBytes) == memoryDisplayKey(b.peakMemoryBytes),
              memoryDisplayKey(a.neuralMemoryBytes) == memoryDisplayKey(b.neuralMemoryBytes) else {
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

    func headerRateKey(for column: ProcessSortColumn) -> Int {
        switch column {
        case .power: return powerDisplayKey(powerWatts)
        case .diskIO: return diskRateDisplayKey(diskIOPerSec)
        case .wakeups: return wakeupsDisplayKey(wakeupsPerSec)
        default: return 0
        }
    }
}

@inline(never)
func powerDisplayKey(_ watts: Double) -> Int {
    guard watts.isFinite, watts >= 0.005 else { return 0 }
    if watts < 1.0 {
        return Int((watts * 1000).rounded())
    }
    return 1_000_000 + Int((watts * 100).rounded())
}

@inline(never)
func formatProcessPower(_ watts: Double) -> String {
    guard watts.isFinite, watts >= 0.005 else { return "—" }
    if watts < 0.9995 {
        return "\(Int((watts * 1000).rounded())) mW"
    }
    return MetricFormat.compactWatts(watts)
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

func processCPUBand(_ percent: Double) -> Int {
    percent >= 100 ? 2 : (percent >= 50 ? 1 : 0)
}

func formatProcessCPUTenths(_ tenths: Int) -> String {
    tenths >= 1000 ? "\(tenths / 10)%" : "\(tenths / 10).\(tenths % 10)%"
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
final class ProcessesModel: ActivityActionModel {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            searchTerms = query.split(whereSeparator: \.isWhitespace).map { (String($0), Int32($0)) }
            searchMatches.removeAll(keepingCapacity: !searchTerms.isEmpty)
            if searchTerms.isEmpty { cancelSearchPathResolution() }
            rebuild(userInitiated: true)
            if !searchTerms.isEmpty { scheduleSearchPathResolution() }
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
            case .power: return .power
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
            if isPaused { scrollBuffer.discardPending() }
            onPausedChange?(isPaused)
        }
    }
    private(set) var displayLimit = 40
    @ObservationIgnored var tracksAllColumns = false
    var isScrolling: Bool { scrollBuffer.isScrolling }

    private struct GroupBucket {
        var head: Int
        var count = 1
        var primary: Int
        var metrics: SortMetrics
        var diskRead: Double
        var diskWrite: Double
        var peakMemory: UInt64
        var neuralMemory: UInt64

        init(index: Int, row: ProcessRow) {
            head = index
            primary = index
            metrics = SortMetrics(row)
            diskRead = row.diskReadPerSec
            diskWrite = row.diskWritePerSec
            peakMemory = row.peakMemoryBytes
            neuralMemory = row.neuralMemoryBytes
        }
    }

    private static let pathQueue = DispatchQueue(label: "com.ticker.process-path-resolver", qos: .userInitiated)
    private static let searchPathChunkSize = 64

    @ObservationIgnored private var snapshot: [ProcessRow]?
    @ObservationIgnored private var scrollBuffer = ScrollDeferredBuffer<ProcessRow>()
    @ObservationIgnored private var searchTerms: [(text: String, pid: Int32?)] = []
    @ObservationIgnored private var searchMatches: [ProcessRow.ID: (name: String, matches: Bool)] = [:]
    @ObservationIgnored private var pathCache: [ProcessRow.ID: String] = [:]
    @ObservationIgnored private var inFlightIconPaths = Set<ProcessRow.ID>()
    @ObservationIgnored private var pendingIconPathQueue: [ProcessRow.ID] = []
    @ObservationIgnored private var searchPathIndex = 0
    @ObservationIgnored private var iconPathBatchScheduled = false
    @ObservationIgnored private var iconPathToken: OSAllocatedUnfairLock<Bool>?
    @ObservationIgnored private var searchPathToken: OSAllocatedUnfairLock<Bool>?
    @ObservationIgnored private var pendingIconRevisionBump = false
    @ObservationIgnored private var pendingPathRebuild = false
    @ObservationIgnored private var pendingAssociatedPorts: (revision: Int, ports: [PortRow])?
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
    @ObservationIgnored var copyResetTask: Task<Void, Never>?
    private let iconCache = ProcessIconCache.shared
    @ObservationIgnored var onRescan: (() -> Void)?
    @ObservationIgnored var onPausedChange: ((Bool) -> Void)?
    @ObservationIgnored var onInspectPort: ((PortRow) -> Void)?
    @ObservationIgnored private var associatedPortsWork: DispatchWorkItem?
    @ObservationIgnored private var associatedPortsRevision = 0
    @ObservationIgnored private var cachedChildCount: (pid: Int32, count: Int)?

    deinit {
        iconPathToken?.withLock { $0 = false }
        searchPathToken?.withLock { $0 = false }
    }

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
        let result = scrollBuffer.setScrolling(scrolling)
        guard result.changed, !scrollBuffer.isDeferred else { return }
        flushDeferredUpdates(result.flushed)
    }

    func freezeForDisclosure(reduced: Bool) {
        let duration = reduced ? 0 : PanelMotion.standardDuration + 0.06
        scrollBuffer.freeze(for: duration) { [weak self] in
            guard let self else { return }
            let flushed = self.scrollBuffer.flushExpiredFreeze()
            guard !self.scrollBuffer.isDeferred else { return }
            self.flushDeferredUpdates(flushed)
        }
    }

    func rescanNow() {
        let flushed = scrollBuffer.clearFreeze()
        if !scrollBuffer.isDeferred {
            flushDeferredUpdates(flushed)
        }
        onRescan?()
    }

    private func flushDeferredUpdates(_ pendingRows: [ProcessRow]?) {
        if let pendingRows {
            update(pendingRows)
        } else {
            flushAuxiliaryPendingUpdates(allowRebuild: true)
        }
    }

    private func flushAuxiliaryPendingUpdates(allowRebuild: Bool) {
        if pendingIconRevisionBump {
            pendingIconRevisionBump = false
            iconRevision &+= 1
        }
        if let pending = pendingAssociatedPorts {
            pendingAssociatedPorts = nil
            if pending.revision == associatedPortsRevision, associatedPorts != pending.ports {
                associatedPorts = pending.ports
            }
        }
        if pendingPathRebuild {
            pendingPathRebuild = false
            if allowRebuild && !searchTerms.isEmpty {
                rebuild(userInitiated: false)
            }
        }
    }

    @ObservationIgnored private var overviewRows: [ProcessRow]?

    var hasOverviewSample: Bool { overviewRows != nil }

    func updateOverview(_ rows: [ProcessRow]) {
        scrollBuffer.reset()
        overviewRows = rows
        updateTopCPUItems(from: rows)
    }

    func restoreOverviewSample() {
        guard !isPaused, let overviewRows else { return }
        update(overviewRows)
    }

    func update(_ rows: [ProcessRow]?) {
        if scrollBuffer.deferIfScrolling(rows) { return }
        let hadOverview = overviewRows != nil || overviewPin != nil
        overviewPin = nil
        overviewRows = nil
        if rows == snapshot && !hadOverview && pendingFocusTarget == nil {
            flushAuxiliaryPendingUpdates(allowRebuild: true)
            return
        }
        snapshot = rows
        searchPathIndex = 0
        cachedChildCount = nil
        if let rows {
            reconcileRemovals(rows.lazy.map(\.id))
            if totalProcessCount != rows.count { totalProcessCount = rows.count }
            if pathCache.count > rows.count + 32 {
                let live = Set(rows.lazy.map(\.id))
                pathCache = pathCache.filter { live.contains($0.key) }
                searchMatches = searchMatches.filter { live.contains($0.key) }
            }
            if let target = pendingFocusTarget {
                pendingFocusTarget = nil
                if let matched = Self.focusMatch(target, in: rows) {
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
            cancelPathResolution()
            pathCache.removeAll()
            searchMatches.removeAll()
        }
        let now = ProcessInfo.processInfo.systemUptime
        let sampleDelta = lastSampleAt > 0 ? (now - lastSampleAt) : 3.0
        lastSampleAt = now
        rebuild(userInitiated: false, sampleInterval: sampleDelta, now: now)
        flushAuxiliaryPendingUpdates(allowRebuild: false)
        if !searchTerms.isEmpty {
            scheduleSearchPathResolution()
        }
    }

    func resolvedPath(for row: ProcessRow) -> String {
        if let cached = pathCache[row.id] { return cached }
        let path = ProcessScanner.resolvePath(pid: row.pid, start: row.start)
        pathCache[row.id] = path
        if inFlightIconPaths.remove(row.id) != nil, iconCache.requestAppIcon(for: path) {
            bumpIconRevision()
        }
        return path
    }

    /// Non-blocking icon resolution for scrolling lists: returns cached icons immediately, resolves
    /// unknown PID paths off-main-thread, and delegates `.app` icon decoding to `ProcessIconCache`.
    func icon(for row: ProcessRow) -> ProcessIcon {
        if let cachedPath = pathCache[row.id] {
            return iconCache.icon(name: row.name, path: cachedPath)
        }
        enqueueIconPathResolution(for: row)
        return iconCache.icon(name: row.name, path: "")
    }

    func suspendPathWork() {
        cancelPathResolution()
    }

    func resumeSearchPathResolutionIfNeeded() {
        if !searchTerms.isEmpty {
            scheduleSearchPathResolution()
        }
    }

    private func bumpIconRevision() {
        if scrollBuffer.isDeferred {
            pendingIconRevisionBump = true
        } else {
            iconRevision &+= 1
        }
    }

    private func cancelSearchPathResolution() {
        searchPathToken?.withLock { $0 = false }
        searchPathToken = nil
        searchPathIndex = 0
        pendingPathRebuild = false
    }

    private func cancelPathResolution() {
        iconPathToken?.withLock { $0 = false }
        iconPathToken = nil
        cancelSearchPathResolution()
        inFlightIconPaths.removeAll()
        pendingIconPathQueue.removeAll()
        iconPathBatchScheduled = false
        pendingIconRevisionBump = false
    }

    private func enqueueIconPathResolution(for row: ProcessRow) {
        guard inFlightIconPaths.insert(row.id).inserted else { return }
        pendingIconPathQueue.append(row.id)
        guard !iconPathBatchScheduled, iconPathToken == nil else { return }
        iconPathBatchScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushIconPathBatch() }
        }
    }

    private func flushIconPathBatch() {
        iconPathBatchScheduled = false
        guard iconPathToken == nil, !pendingIconPathQueue.isEmpty else { return }
        pendingIconPathQueue.removeAll { !inFlightIconPaths.contains($0) }
        let batch = pendingIconPathQueue
        pendingIconPathQueue = []
        if !batch.isEmpty { resolvePaths(batch, forIcons: true) }
    }

    private func scheduleSearchPathResolution() {
        guard !searchTerms.isEmpty, searchPathToken == nil, let rows = snapshot else { return }
        var batch: [ProcessRow.ID] = []
        while searchPathIndex < rows.count {
            let id = rows[searchPathIndex].id
            searchPathIndex += 1
            guard pathCache[id] == nil, !inFlightIconPaths.contains(id) else { continue }
            if batch.isEmpty { batch.reserveCapacity(min(rows.count, Self.searchPathChunkSize)) }
            batch.append(id)
            if batch.count >= Self.searchPathChunkSize { break }
        }
        if !batch.isEmpty { resolvePaths(batch, forIcons: false) }
    }

    private func resolvePaths(_ batch: [ProcessRow.ID], forIcons: Bool) {
        let token = OSAllocatedUnfairLock(initialState: true)
        if forIcons { iconPathToken = token } else { searchPathToken = token }
        Self.pathQueue.async { [weak self] in
            var resolved: [(id: ProcessRow.ID, path: String)] = []
            resolved.reserveCapacity(batch.count)
            for id in batch {
                guard token.withLock({ $0 }) else { return }
                resolved.append((id, ProcessScanner.resolvePath(pid: id.pid, start: id.start)))
            }
            guard token.withLock({ $0 }) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token.withLock({ $0 }) else { return }
                    self.applyResolvedPaths(resolved)
                    if forIcons {
                        self.iconPathToken = nil
                        self.flushIconPathBatch()
                    } else {
                        self.searchPathToken = nil
                        self.scheduleSearchPathResolution()
                    }
                }
            }
        }
    }

    private func applyResolvedPaths(_ resolved: [(id: ProcessRow.ID, path: String)]) {
        var anyImmediateAppIcon = false
        var anyPathMatch = false
        let terms = searchTerms
        for entry in resolved {
            guard pathCache[entry.id] == nil else { continue }
            pathCache[entry.id] = entry.path
            if !anyPathMatch && !entry.path.isEmpty && !terms.isEmpty {
                if terms.contains(where: { entry.path.localizedCaseInsensitiveContains($0.text) }) {
                    anyPathMatch = true
                }
            }
            if inFlightIconPaths.remove(entry.id) != nil, iconCache.requestAppIcon(for: entry.path) {
                anyImmediateAppIcon = true
            }
        }
        if anyImmediateAppIcon { bumpIconRevision() }
        if anyPathMatch && !terms.isEmpty {
            if scrollBuffer.isDeferred {
                pendingPathRebuild = true
            } else {
                rebuild(userInitiated: false)
            }
        }
    }

    func computeTopCPUItems() -> [ProcessDisplayItem] {
        if !topCPUItems.isEmpty { return topCPUItems }
        guard let rows = snapshot ?? overviewRows, !rows.isEmpty else { return items }
        var best: [ProcessRow] = []
        best.reserveCapacity(4)
        let higher: (ProcessRow, ProcessRow) -> Bool = {
            $0.cpuPercent > $1.cpuPercent || ($0.cpuPercent == $1.cpuPercent && $0.memoryBytes > $1.memoryBytes)
        }
        for row in rows {
            activityInsertTopK(row, into: &best, limit: 3, by: higher)
        }
        return best.map { ProcessDisplayItem.single($0) }
    }

    private func updateTopCPUItems(from rows: [ProcessRow]) {
        guard !rows.isEmpty else {
            if !topCPUItems.isEmpty { topCPUItems = [] }
            return
        }
        var best: [ProcessRow] = []
        best.reserveCapacity(4)
        let higher: (ProcessRow, ProcessRow) -> Bool = {
            $0.cpuPercent > $1.cpuPercent || ($0.cpuPercent == $1.cpuPercent && $0.memoryBytes > $1.memoryBytes)
        }
        for row in rows {
            activityInsertTopK(row, into: &best, limit: 3, by: higher)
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
        pendingFocusTarget = nil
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
        } else if !isGroup,
                  let idx = items.firstIndex(where: { $0.id == id }),
                  let latest = snapshot?.first(where: { $0.id == row.id }),
                  items[idx].primary != latest {
            items[idx] = .single(latest, id: id)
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
        if !query.isEmpty { query = "" }
        let targetID: ProcessDisplayItem.ID = groupByName ? .name(row.name) : .process(row.id)
        if let matched = items.first(where: { $0.id == targetID }) {
            applySelection(id: matched.id, row: matched.primary, isGroup: matched.isGroup, rebuildNow: matched.isGroup, userInitiated: true)
        } else {
            applySelection(id: targetID, row: row, isGroup: groupByName, rebuildNow: true, userInitiated: true)
        }
    }

    private static func focusMatch(_ target: ProcessRow.ID, in rows: [ProcessRow]) -> ProcessRow? {
        rows.first { $0.pid == target.pid && (target.start == 0 || $0.start == target.start) }
    }

    func focusProcess(pid: Int32, start: UInt64 = 0) {
        if !query.isEmpty { query = "" }
        if groupByName { groupByName = false }
        let target = ProcessRow.ID(pid: pid, start: start)
        if let row = Self.focusMatch(target, in: snapshot ?? []) {
            focusProcess(row)
        } else {
            selection = nil
            pendingFocusTarget = target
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
        pendingAssociatedPorts = nil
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
                if self.scrollBuffer.isDeferred {
                    self.pendingAssociatedPorts = (revision, ports)
                } else if self.associatedPorts != ports {
                    self.associatedPorts = ports
                }
            }
        }
        associatedPortsWork = work
        DispatchQueue.global(qos: .utility).async(execute: work)
    }

    func close() {
        isPaused = false
        scrollBuffer.reset()
        cancelPathResolution()
        processAction = ActivityActionState()
        pendingFocusTarget = nil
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
        tickProcessAction(childCount: { self.childCount(for: $0) })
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

    func toggleSuspend(_ row: ProcessRow) {
        do {
            try Killer.setSuspended(pid: row.pid, start: row.start, suspended: !row.isStopped)
            processAction.error = nil
            onRescan?()
        } catch let error as NSError {
            processAction.error = (error.code == Int(EPERM) || error.code == Int(EACCES))
                ? L("无法控制该进程：权限不足或受系统保护")
                : (error.code == Int(ESRCH) ? L("进程已退出") : error.localizedDescription)
        }
    }

    func lowerPriority(_ row: ProcessRow) {
        do {
            try Killer.lowerPriority(pid: row.pid, start: row.start, nice: 10)
            processAction.error = nil
            onRescan?()
        } catch let error as NSError {
            processAction.error = (error.code == Int(EPERM) || error.code == Int(EACCES))
                ? L("无法调整优先级：权限不足或受系统保护")
                : (error.code == Int(ESRCH) ? L("进程已退出") : error.localizedDescription)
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
        case .power: lastBaseSort = .power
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
        var power: Double

        init(_ row: ProcessRow) {
            name = row.name
            cpu = row.cpuPercent
            memory = row.memoryBytes
            pid = row.pid
            threads = row.threads
            diskIO = row.diskReadPerSec + row.diskWritePerSec
            wakeups = row.wakeupsPerSec
            power = row.powerWatts
        }
    }

    @inline(never)
    nonisolated private static func orderedBefore(
        _ lhs: SortMetrics,
        _ rhs: SortMetrics,
        column: ProcessSortColumn,
        ascending: Bool,
        byThreads: Bool
    ) -> Bool {
        switch column {
        case .name:
            if let ordered = activityCompareNames(lhs.name, rhs.name, ascending: ascending) { return ordered }
        case .pid:
            if byThreads {
                if let ordered = activityCompare(lhs.threads, rhs.threads, ascending: ascending) { return ordered }
            } else if let ordered = activityCompare(lhs.pid, rhs.pid, ascending: ascending) {
                return ordered
            }
        case .memory:
            if let ordered = activityCompare(lhs.memory, rhs.memory, ascending: ascending) { return ordered }
        case .power:
            if let ordered = activityCompare(powerDisplayKey(lhs.power), powerDisplayKey(rhs.power), ascending: ascending) {
                return ordered
            }
        case .diskIO:
            if let ordered = activityCompare(diskRateDisplayKey(lhs.diskIO), diskRateDisplayKey(rhs.diskIO), ascending: ascending) {
                return ordered
            }
        case .wakeups:
            if let ordered = activityCompare(wakeupsDisplayKey(lhs.wakeups), wakeupsDisplayKey(rhs.wakeups), ascending: ascending) {
                return ordered
            }
        case .cpu:
            break
        }
        // Keep equally displayed CPU scores in a stable order across samples.
        let reverseCPU = column == .cpu && ascending
        if let ordered = activityCompare(processCPUTenths(lhs.cpu), processCPUTenths(rhs.cpu), ascending: reverseCPU) {
            return ordered
        }
        if let ordered = activityCompare(lhs.memory, rhs.memory, ascending: reverseCPU) { return ordered }
        return lhs.pid < rhs.pid
    }

    @inline(never)
    nonisolated static func insertTopRow(
        _ row: ProcessRow,
        into dst: inout [ProcessRow],
        limit: Int,
        column: ProcessSortColumn,
        ascending: Bool
    ) {
        let key = SortMetrics(row)
        activityInsertTopK(row, into: &dst, limit: limit) { _, existing in
            orderedBefore(key, SortMetrics(existing), column: column, ascending: ascending, byThreads: false)
        }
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
        case .power: .power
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
            bucket.peakMemory = first.peakMemoryBytes
            bucket.neuralMemory = first.neuralMemoryBytes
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
                bucket.metrics.power += member.powerWatts
                bucket.diskRead += member.diskReadPerSec
                bucket.diskWrite += member.diskWritePerSec
                // No aggregate is available when any member has an unknown lifetime peak.
                if bucket.peakMemory > 0 && member.peakMemoryBytes > 0 {
                    bucket.peakMemory += member.peakMemoryBytes
                } else { bucket.peakMemory = 0 }
                bucket.neuralMemory &+= member.neuralMemoryBytes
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
                activityInsertTopK(index, into: &indexScratch, limit: limit, by: precedes)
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
                                          diskWritePerSec: bucket.diskWrite, wakeupsPerSec: totals.wakeups,
                                          powerWatts: totals.power, peakMemoryBytes: bucket.peakMemory,
                                          neuralMemoryBytes: bucket.neuralMemory))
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
        func matchesSearch(_ row: ProcessRow) -> Bool {
            if let cached = searchMatches[row.id], cached.name == row.name { return cached.matches }
            let cachedPath = pathCache[row.id]
            let matches = terms.allSatisfy { term in
                row.pid == term.pid
                    || row.name.localizedCaseInsensitiveContains(term.text)
                    || (cachedPath?.localizedCaseInsensitiveContains(term.text) == true)
            }
            if cachedPath != nil { searchMatches[row.id] = (row.name, matches) }
            return matches
        }
        let filtered = terms.isEmpty ? snapshot : snapshot.filter(matchesSearch)
        let column = self.activeSortColumn
        let ascending = self.sortAscending
        let limit = (column == .name || column == .pid || displayLimit == 0) ? Int.max : displayLimit
        defer { rankedScratch.removeAll(keepingCapacity: true) }
        var top = groupByName
            ? buildGroupedItems(from: filtered, column: column, ascending: ascending, limit: limit)
            : buildFlatItems(from: filtered, column: column, ascending: ascending, limit: limit)
        if let pin = overviewPin, terms.isEmpty || matchesSearch(pin) { top.append(.single(pin)) }
        if let selection {
            if let next = top.first(where: { $0.id == selection }) {
                if case .name = selection, !next.isGroup {
                    let old = items.first(where: { $0.id == selection })
                    if old?.isGroup == true || old?.primary.id != next.primary.id {
                        clearCopiedFeedback()
                        loadDetails(for: next.primary)
                    }
                }
            } else {
                self.selection = nil
            }
        }
        let collapsedColumn: ProcessSortColumn? = tracksAllColumns ? nil : column
        guard !Self.visuallyEqual(items, top, selected: selection ?? retainedGroupID, collapsedColumn: collapsedColumn) else { return }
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
                      (column == .memory || column == .power || column == .diskIO || column == .wakeups || top[firstDiff].cpuPercent >= 3.0) {
                lastReorderAt = now
                orderRevision &+= 1
            }
        }
        items = top
        if visibleProcessCount != top.count { visibleProcessCount = top.count }
    }

    @inline(never)
    private static func visuallyEqual(_ lhs: [ProcessDisplayItem], _ rhs: [ProcessDisplayItem],
                                      selected: ProcessDisplayItem.ID?,
                                      collapsedColumn: ProcessSortColumn? = nil) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            let a = lhs[i]
            if !ProcessDisplayItem.visuallyMatches(a, rhs[i], includeDetail: a.id == selected, collapsedColumn: collapsedColumn) {
                return false
            }
        }
        return true
    }

}
