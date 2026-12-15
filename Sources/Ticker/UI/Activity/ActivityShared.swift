import AppKit
import SwiftUI

enum ProcessIcon {
    case image(NSImage)
    case symbol(String, Color)
    case badge(String, Color, Bool) // text, tint, hexagon
}

@MainActor @Observable
final class ProcessIconCache {
    static let shared = ProcessIconCache()
    static let currentUserName = NSUserName()
    private static let loaderQueue = DispatchQueue(label: "com.ticker.icon-loader", qos: .userInitiated)
    private static let maxAppIcons = 96
    private nonisolated static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Incremented in coalesced batches when async app icons finish decoding off-main-thread.
    private(set) var revision = 0
    @ObservationIgnored private var generation = 0

    @ObservationIgnored private var appIcons: [String: NSImage] = [:]
    @ObservationIgnored private var appIconOrder: [String] = []
    @ObservationIgnored private var pathAppCache: [String: String] = [:]
    @ObservationIgnored private var companionCache: [String: String] = [:]
    @ObservationIgnored private var cliCache: [String: ProcessIcon] = [:]
    @ObservationIgnored private var symbolImages: [String: NSImage] = [:]
    @ObservationIgnored private var inFlightAppPaths = Set<String>()
    @ObservationIgnored private var inFlightCompanions = Set<String>()
    @ObservationIgnored private var pendingBundleQueue: [String] = []
    @ObservationIgnored private var batchScheduled = false

    func clear() {
        generation &+= 1
        appIcons.removeAll()
        appIconOrder.removeAll()
        pathAppCache.removeAll()
        companionCache.removeAll()
        cliCache.removeAll()
        symbolImages.removeAll()
        inFlightAppPaths.removeAll()
        inFlightCompanions.removeAll()
        pendingBundleQueue.removeAll()
        batchScheduled = false
    }

    func symbolImage(name: String, tint: Color) -> NSImage? {
        let key = "\(name)|\(tint.description)"
        if let cached = symbolImages[key] { return cached }
        let configuration = NSImage.SymbolConfiguration(paletteColors: [NSColor(tint)])
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }
        if symbolImages.count >= 64 { symbolImages.removeAll(keepingCapacity: true) }
        symbolImages[key] = image
        return image
    }

    nonisolated static func enclosingAppPath(for path: String) -> String? {
        if let range = path.range(of: ".app/") { return String(path[..<range.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    nonisolated private static func companionCandidates(for lowerName: String) -> [String]? {
        if lowerName.contains("orb") {
            return ["/Applications/OrbStack.app"]
        } else if lowerName.contains("docker") {
            return ["/Applications/Docker.app", "/Applications/OrbStack.app"]
        } else if lowerName == "postgres" || lowerName == "postmaster" {
            return ["/Applications/Postgres.app"]
        }
        return nil
    }

    private static func badge(_ tag: String, _ rgb: UInt32, _ hex: Bool = false) -> ProcessIcon {
        .badge(tag, Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, opacity: 1), hex)
    }

    static func cliBadge(for lowerName: String) -> ProcessIcon {
        if lowerName == "swift" { return .symbol("swift", .orange) }
        if lowerName.hasPrefix("node-") || tickerInDelimitedSet(lowerName, "node npm pnpm yarn vite vite-node next nuxt esbuild webpack turbopack storybook wrangler workerd") {
            return badge("JS", 0x389E45, true)
        }
        if lowerName == "bun" { return badge("Bn", 0xE08F38) }
        if tickerInDelimitedSet(lowerName, "deno tsx ts-node") { return badge("TS", 0x3078C7) }
        if lowerName.hasPrefix("python3.") || tickerInDelimitedSet(lowerName, "python python3 uvicorn gunicorn flask django") {
            return badge("Py", 0x3878AD)
        }
        if tickerInDelimitedSet(lowerName, "go air") { return badge("Go", 0x00ADD9) }
        if tickerInDelimitedSet(lowerName, "cargo rustc") { return badge("Rs", 0xCF422B) }
        if tickerInDelimitedSet(lowerName, "ruby rails puma") { return badge("Rb", 0xCC332E) }
        if tickerInDelimitedSet(lowerName, "php php-fpm") { return badge("Ph", 0x787AB5) }
        if tickerInDelimitedSet(lowerName, "java gradle mvn") { return badge("Jv", 0xE67000) }
        if tickerContainsAnyToken(lowerName, "redis mongo sql postgres maria memcache etcd clickhouse") {
            return .symbol("cylinder.split.1x2.fill", .teal)
        }
        if tickerContainsAnyToken(lowerName, "nginx caddy cloudflared ngrok") {
            return .symbol("globe", .cyan)
        }
        if lowerName == "ssh" || lowerName == "sshd" { return .symbol("lock.shield.fill", .orange) }
        if tickerContainsAnyToken(lowerName, "docker orb colima kubectl") {
            return .symbol("shippingbox.fill", .blue)
        }
        return .symbol("terminal.fill", .secondary)
    }

    /// Thread-safe 36x36 downscale using pure CoreGraphics (safe on background queues).
    private nonisolated static func loadRasterizedAppIconCG(_ appBundle: String) -> CGImage? {
        autoreleasepool {
            let source = NSWorkspace.shared.icon(forFile: appBundle)
            var rect = NSRect(x: 0, y: 0, width: 36, height: 36)
            guard let srcCG = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            guard let ctx = CGContext(
                data: nil,
                width: 36,
                height: 36,
                bitsPerComponent: 8,
                bytesPerRow: 36 * 4,
                space: srgbSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return srcCG }
            ctx.interpolationQuality = .high
            ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: 36, height: 36))
            return ctx.makeImage() ?? srcCG
        }
    }

    private func storeRasterizedAppIcon(_ cgImage: CGImage, for appBundle: String) {
        if appIcons[appBundle] != nil { return }
        if appIcons.count >= Self.maxAppIcons {
            let dropCount = max(1, appIconOrder.count / 4)
            for key in appIconOrder.prefix(dropCount) { appIcons.removeValue(forKey: key) }
            appIconOrder.removeFirst(min(dropCount, appIconOrder.count))
        }
        appIcons[appBundle] = NSImage(cgImage: cgImage, size: NSSize(width: 18, height: 18))
        appIconOrder.append(appBundle)
    }

    private func cachedEnclosingAppPath(for path: String) -> String? {
        guard !path.isEmpty else { return nil }
        if let cached = pathAppCache[path] {
            return cached.isEmpty ? nil : cached
        }
        let resolved = Self.enclosingAppPath(for: path) ?? ""
        if pathAppCache.count >= 512 { pathAppCache.removeAll(keepingCapacity: true) }
        pathAppCache[path] = resolved
        return resolved.isEmpty ? nil : resolved
    }

    /// Non-blocking icon lookup for scroll rows. Never performs disk I/O or IconServices XPC on the main thread;
    /// cache misses return an instant lightweight fallback and decode the real app icon in a coalesced background batch.
    func icon(name: String, path: String) -> ProcessIcon {
        if let appBundle = cachedEnclosingAppPath(for: path) {
            if let cached = appIcons[appBundle] { return .image(cached) }
            enqueueAppIcon(appBundle)
            return .symbol("app.fill", .secondary)
        }
        let isAlreadyLowerASCII = name.utf8.allSatisfy { $0 < 128 && ($0 < 65 || $0 > 90) }
        let lowerName = isAlreadyLowerASCII ? name : name.lowercased()
        if let cached = cliCache[lowerName] { return cached }
        if let companion = companionCache[lowerName] {
            if !companion.isEmpty {
                if let cached = appIcons[companion] {
                    let resolved = ProcessIcon.image(cached)
                    storeCLI(resolved, for: lowerName)
                    return resolved
                }
                enqueueAppIcon(companion)
            }
        } else if let candidates = Self.companionCandidates(for: lowerName), !inFlightCompanions.contains(lowerName) {
            inFlightCompanions.insert(lowerName)
            let generation = self.generation
            Self.loaderQueue.async {
                let found = candidates.first { FileManager.default.fileExists(atPath: $0) }
                let cg = found.flatMap(Self.loadRasterizedAppIconCG)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let cache = ProcessIconCache.shared
                        guard cache.generation == generation else { return }
                        cache.inFlightCompanions.remove(lowerName)
                        cache.companionCache[lowerName] = found ?? ""
                        if let found, let cg {
                            cache.storeRasterizedAppIcon(cg, for: found)
                            cache.cliCache.removeValue(forKey: lowerName)
                            cache.revision &+= 1
                        }
                    }
                }
            }
        }
        let badge = Self.cliBadge(for: lowerName)
        if Self.companionCandidates(for: lowerName) == nil {
            storeCLI(badge, for: lowerName)
        }
        return badge
    }

    /// Returns true if the enclosing `.app` icon is already cached; otherwise enqueues
    /// an asynchronous decode (deduplicated with in-flight loads) and returns false.
    @discardableResult
    func requestAppIcon(for path: String) -> Bool {
        guard let appBundle = cachedEnclosingAppPath(for: path) else { return false }
        if appIcons[appBundle] != nil { return true }
        enqueueAppIcon(appBundle)
        return false
    }

    func prefetchAppIcons(for rows: ArraySlice<PortRow>) {
        for row in rows {
            if let appBundle = cachedEnclosingAppPath(for: row.path), appIcons[appBundle] == nil {
                enqueueAppIcon(appBundle)
            }
        }
    }

    private func storeCLI(_ icon: ProcessIcon, for lowerName: String) {
        if cliCache.count >= 512 { cliCache.removeAll(keepingCapacity: true) }
        cliCache[lowerName] = icon
    }

    private func enqueueAppIcon(_ appBundle: String) {
        guard appIcons[appBundle] == nil, inFlightAppPaths.insert(appBundle).inserted else { return }
        pendingBundleQueue.append(appBundle)
        guard !batchScheduled else { return }
        batchScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushAppIconBatch() }
        }
    }

    private func flushAppIconBatch() {
        batchScheduled = false
        guard !pendingBundleQueue.isEmpty else { return }
        let generation = self.generation
        let batch = pendingBundleQueue
        pendingBundleQueue.removeAll(keepingCapacity: true)
        Self.loaderQueue.async {
            var decoded: [(String, CGImage)] = []
            decoded.reserveCapacity(batch.count)
            for appBundle in batch {
                if let cg = Self.loadRasterizedAppIconCG(appBundle) {
                    decoded.append((appBundle, cg))
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let cache = ProcessIconCache.shared
                    guard cache.generation == generation else { return }
                    for path in batch { cache.inFlightAppPaths.remove(path) }
                    guard !decoded.isEmpty else { return }
                    for (appBundle, cg) in decoded {
                        cache.storeRasterizedAppIcon(cg, for: appBundle)
                    }
                    cache.revision &+= 1
                }
            }
        }
    }
}

private struct HexagonShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX, cy = rect.midY
        let r = min(rect.width, rect.height) * 0.48
        var path = Path()
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3) - .pi / 2
            let pt = CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

struct ProcessIconView: View {
    let icon: ProcessIcon

    @inline(never)
    var body: AnyView {
        switch icon {
        case .image(let image):
            return AnyView(Image(nsImage: image)
                .resizable()
                .frame(width: 18, height: 18))
        case .symbol(let name, let tint):
            return AnyView(Image(systemName: name)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)))
        case .badge(let label, let tint, let hexagon):
            let bg: AnyView = hexagon
                ? AnyView(HexagonShape()
                    .fill(tint.opacity(0.18))
                    .overlay(HexagonShape().stroke(tint.opacity(0.65), lineWidth: 0.9)))
                : AnyView(RoundedCardSurface(radius: 4.5, fill: tint.opacity(0.16), stroke: tint.opacity(0.45), lineWidth: 0.75))
            return AnyView(ZStack {
                bg
                Text(label)
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
            .frame(width: 18, height: 18))
        }
    }
}

struct ScrollDeferredBuffer<Element> {
    private(set) var isScrolling = false
    private var isFrozen = false
    private var freezeDeadline: TimeInterval = 0
    private var freezeFlushWork: DispatchWorkItem?
    private var deferred: [Element]?

    var isDeferred: Bool { isScrolling || (isFrozen && ProcessInfo.processInfo.systemUptime < freezeDeadline) }

    mutating func deferIfScrolling(_ rows: [Element]?) -> Bool {
        if isFrozen && ProcessInfo.processInfo.systemUptime >= freezeDeadline {
            isFrozen = false
            freezeDeadline = 0
            freezeFlushWork?.cancel()
            freezeFlushWork = nil
            deferred = nil
        }
        guard let rows else {
            deferred = nil
            return false
        }
        guard isScrolling || isFrozen else {
            deferred = nil
            return false
        }
        deferred = rows
        return true
    }

    mutating func setScrolling(_ scrolling: Bool) -> (changed: Bool, flushed: [Element]?) {
        guard isScrolling != scrolling else { return (false, nil) }
        isScrolling = scrolling
        guard !isDeferred, let pending = deferred else { return (true, nil) }
        deferred = nil
        return (true, pending)
    }

    mutating func freeze(for duration: TimeInterval, onExpire: @escaping @MainActor () -> Void) {
        guard duration > 0 else { return }
        isFrozen = true
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = now + duration
        if deadline > freezeDeadline { freezeDeadline = deadline }
        let remaining = max(0, freezeDeadline - now)
        freezeFlushWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { onExpire() }
        }
        freezeFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    mutating func flushExpiredFreeze() -> [Element]? {
        guard isFrozen, ProcessInfo.processInfo.systemUptime >= freezeDeadline else { return nil }
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        guard !isDeferred, let pending = deferred else { return nil }
        deferred = nil
        return pending
    }

    mutating func clearFreeze() -> [Element]? {
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        guard !isDeferred, let pending = deferred else { return nil }
        deferred = nil
        return pending
    }

    mutating func discardPending() {
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        deferred = nil
    }

    mutating func clearDeferred() {
        deferred = nil
    }

    mutating func reset() {
        isScrolling = false
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        deferred = nil
    }
}

@MainActor
protocol ActivityActionModel: AnyObject {
    var copiedField: String? { get set }
    var copyResetTask: Task<Void, Never>? { get set }
    var processAction: ActivityActionState { get set }
    var onRescan: (() -> Void)? { get }
}

extension ActivityActionModel {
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

    func reconcileRemovals(_ liveIDs: some Sequence<ProcessRow.ID>) {
        guard !processAction.pendingRemovals.isEmpty else { return }
        let remaining = processAction.pendingRemovals.intersection(liveIDs)
        guard remaining.count != processAction.pendingRemovals.count else { return }
        processAction.pendingRemovals = remaining
        processAction.removalRevision &+= 1
    }

    func tickProcessAction(childCount: ((Int32) -> Int)? = nil) {
        guard processAction.waitingFor != nil else { return }
        var next = processAction
        let refresh = next.tick(childCount: childCount)
        if next != processAction { processAction = next }
        if refresh { onRescan?() }
    }
}

@MainActor @inline(never)
private func activityCopyToPasteboard(
    _ text: String,
    resetTask: inout Task<Void, Never>?,
    onReset: @escaping @MainActor () -> Void
) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
    resetTask?.cancel()
    resetTask = Task { @MainActor in
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !Task.isCancelled else { return }
        onReset()
    }
}

@MainActor @inline(never)
private func activityRevealInFinder(_ path: String) {
    guard !path.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

@inline(__always)
func activityCompare<T: Comparable>(_ lhs: T, _ rhs: T, ascending: Bool) -> Bool? {
    guard lhs != rhs else { return nil }
    return ascending ? (lhs < rhs) : (lhs > rhs)
}

@inline(__always)
func activityCompareNames(_ lhs: String, _ rhs: String, ascending: Bool = true) -> Bool? {
    guard lhs != rhs else { return nil }
    let order = fastNameCompare(lhs, rhs)
    guard order != .orderedSame else { return nil }
    return ascending ? (order == .orderedAscending) : (order == .orderedDescending)
}

@inline(__always)
func activityInsertTopK<T>(
    _ element: T,
    into dst: inout [T],
    limit: Int,
    by isBefore: (T, T) -> Bool
) {
    guard limit > 0 else { return }
    if dst.count == limit, !isBefore(element, dst[limit - 1]) { return }
    var lo = 0, hi = dst.count
    while lo < hi {
        let mid = (lo + hi) >> 1
        if isBefore(element, dst[mid]) {
            hi = mid
        } else {
            lo = mid + 1
        }
    }
    dst.insert(element, at: lo)
    if dst.count > limit { dst.removeLast() }
}

@inline(never)
func activitySortIndices(_ indices: inout [Int], count: Int, by isBefore: (Int, Int) -> Bool) {
    indices.removeAll(keepingCapacity: true)
    indices.reserveCapacity(count)
    for i in 0..<count { indices.append(i) }
    indices.sort(by: isBefore)
}

@MainActor @inline(never)
func activityMoveWindowSelection<Item: Identifiable>(
    items: [Item],
    selection: Item.ID?,
    delta: Int,
    reduced: Bool,
    highlight: (Item) -> Void
) -> Bool {
    guard !items.isEmpty else { return false }
    let current = selection.flatMap { sel in items.firstIndex { $0.id == sel } }
    let nextIdx = current.map { min(items.count - 1, max(0, $0 + delta)) }
        ?? (delta >= 0 ? 0 : items.count - 1)
    withAnimation(PanelMotion.snappy(reduced: reduced)) {
        highlight(items[nextIdx])
    }
    return true
}

@MainActor @inline(never)
func activityHandleWindowEscape(
    hasConfirmation: Bool,
    hasQuery: Bool,
    hasSelection: Bool,
    searchFocused: Bool,
    reduced: Bool,
    cancelConfirmation: () -> Void,
    clearQuery: () -> Void,
    clearSelection: () -> Void,
    blurSearch: () -> Void
) -> Bool {
    if hasConfirmation {
        withAnimation(PanelMotion.quick(reduced: reduced), cancelConfirmation)
        return true
    }
    if hasQuery {
        withAnimation(PanelMotion.quick(reduced: reduced), clearQuery)
        return true
    }
    if hasSelection {
        withAnimation(PanelMotion.snappy(reduced: reduced), clearSelection)
        return true
    }
    if searchFocused {
        blurSearch()
        return true
    }
    return false
}

struct ActivityActionState: Equatable {
    typealias Target = ProcessActionState.Target

    var confirmation: Target?
    private(set) var waitingFor: Target?
    private(set) var force = false
    private(set) var treeChildCount = 0
    var error: String?
    private struct TreeTarget: Equatable {
        let pid: Int32
        let start: UInt64
    }

    // A scan can arrive after waitingFor clears or the user selects another row.
    fileprivate var pendingRemovals: Set<ProcessRow.ID> = []
    fileprivate(set) var removalRevision = 0
    private var deadline: TimeInterval = 0
    private var treeTargets: [TreeTarget] = []

    var isBusy: Bool { confirmation != nil || waitingFor != nil }

    private mutating func resetWaitingState() {
        waitingFor = nil
        treeChildCount = 0
        treeTargets.removeAll(keepingCapacity: false)
    }

    private mutating func pruneTreeTargets(rootPID: Int32) -> Int {
        treeTargets = treeTargets.filter { Killer.isAlive(pid: $0.pid, start: $0.start) }
        return treeTargets.filter { $0.pid != rootPID }.count
    }

    mutating func cancel() {
        confirmation = nil
        if waitingFor == nil { resetWaitingState() }
    }

    @inline(never)
    mutating func request(_ target: Target, config: Config.Ports, treeChildCount: Int = 0) -> Bool {
        error = nil
        if treeChildCount > 0 { resetWaitingState() }
        self.treeChildCount = treeChildCount
        force = !config.gracefulFirst
        if force || config.confirmBeforeKill || treeChildCount > 0 {
            confirmation = target
            return false
        }
        return send(target, treeRows: nil)
    }

    @inline(never)
    mutating func requestForce(remainingChildren: Int = 0) {
        guard let target = waitingFor else { return }
        waitingFor = nil
        if !treeTargets.isEmpty {
            let trackedDescendants = pruneTreeTargets(rootPID: target.pid)
            treeChildCount = max(remainingChildren, trackedDescendants)
        } else if treeChildCount > 0 {
            treeChildCount = remainingChildren
        }
        force = true
        confirmation = target
    }

    @inline(never)
    mutating func confirm(treeRows: [ProcessRow]? = nil) -> Bool {
        guard let target = confirmation else { return false }
        return send(target, treeRows: treeRows)
    }

    @inline(never)
    mutating func tick(childCount: ((Int32) -> Int)? = nil) -> Bool {
        guard let target = waitingFor else { return false }
        let trackedDescendants: Int
        let finished: Bool
        if !treeTargets.isEmpty {
            trackedDescendants = pruneTreeTargets(rootPID: target.pid)
            finished = treeTargets.isEmpty
        } else {
            trackedDescendants = 0
            finished = !Killer.isAlive(pid: target.pid, start: target.start)
        }
        if finished {
            resetWaitingState()
            if confirmation == target { confirmation = nil }
            return true
        }
        if confirmation == nil, ProcessInfo.processInfo.systemUptime >= deadline {
            let remaining = (trackedDescendants > 0 || treeChildCount > 0 || !treeTargets.isEmpty)
                ? max(trackedDescendants, childCount?(target.pid) ?? 0)
                : 0
            requestForce(remainingChildren: remaining)
        }
        return false
    }

    @inline(never)
    private mutating func send(_ target: Target, treeRows: [ProcessRow]?) -> Bool {
        confirmation = nil
        let isTree = treeChildCount > 0 || !treeTargets.isEmpty
        let priorTargets = treeTargets
        if force { resetWaitingState() }
        let failureMessage: String?
        var trackedAfterSend: [TreeTarget] = []
        if isTree, let rows = treeRows {
            let discovered = Killer.collectTreeTargets(rootPID: target.pid, rootStart: target.start, allRows: rows)
            var merged: [(pid: Int32, start: UInt64)] = []
            var seen = Set<ProcessRow.ID>()
            // Preserve previously tracked descendants first so reparented survivors are still signaled on Force Quit.
            for t in priorTargets where Killer.isAlive(pid: t.pid, start: t.start) {
                let id = ProcessRow.ID(pid: t.pid, start: t.start)
                if seen.insert(id).inserted { merged.append((t.pid, t.start)) }
            }
            for t in discovered {
                let id = ProcessRow.ID(pid: t.pid, start: t.start)
                if seen.insert(id).inserted { merged.append(t) }
            }
            if case .failure(let err) = Killer.terminateTargets(merged, rootPID: target.pid, rootStart: target.start, force: force) {
                failureMessage = err.localizedDescription
            } else {
                failureMessage = nil
                pendingRemovals.formUnion(seen)
                if !force {
                    trackedAfterSend = merged.map { TreeTarget(pid: $0.pid, start: $0.start) }
                }
            }
        } else {
            do {
                try Killer.signal(pid: target.pid, start: target.start, force: force)
                pendingRemovals.insert(.init(pid: target.pid, start: target.start))
                failureMessage = nil
            } catch {
                failureMessage = error.localizedDescription
            }
        }
        if let failureMessage {
            resetWaitingState()
            error = failureMessage
        } else if !force {
            deadline = ProcessInfo.processInfo.systemUptime + 3
            waitingFor = target
            treeTargets = trackedAfterSend
        }
        return true
    }
}

var activityDetailLabelWidth: CGFloat {
    L10n.resolved == .en ? 68 : 58
}

@MainActor @inline(never)
private func makeProcessDetailRow(
    title: String,
    alignment: VerticalAlignment,
    content: AnyView
) -> AnyView {
    erasedHStack(alignment: alignment, spacing: 6) {
        Text(title)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .frame(width: activityDetailLabelWidth, alignment: .leading)
        content
    }
}

@MainActor
func processDetailRow(
    title: String,
    alignment: VerticalAlignment = .center,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeProcessDetailRow(title: title, alignment: alignment, content: content())
}

@MainActor @inline(never)
func processDetailLine(title: String, value: String, copyKey: String?, copiedField: String?,
                       reduced: Bool, onCopy: @escaping (String, String) -> Void) -> AnyView {
    let copied = copyKey != nil && copiedField == copyKey
    return processDetailRow(title: title, alignment: .top) {
        Text(value)
            .font(.system(size: 11).monospaced())
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .lineLimit(2)
            .truncationMode(.middle)
        Spacer(minLength: 4)
        if let copyKey {
            Button {
                withAnimation(PanelMotion.quick(reduced: reduced)) {
                    onCopy(value, copyKey)
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                    .foregroundStyle(copied ? .green : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .animation(PanelMotion.quick(reduced: reduced), value: copied)
            .help(copied ? L("已复制") : L("复制%@", title))
        }
    }
}

@MainActor @inline(never)
func activityCompactProcessDetails(
    commandLine: String,
    directory: String,
    path: String,
    copiedField: String?,
    reduced: Bool,
    onCopy: @escaping (String, String) -> Void
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 6) {
        if !commandLine.isEmpty {
            processDetailLine(title: L("启动命令"), value: commandLine, copyKey: "cmd",
                              copiedField: copiedField, reduced: reduced, onCopy: onCopy)
        }
        processDetailLine(title: L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory,
                          copyKey: directory.isEmpty ? nil : "cwd", copiedField: copiedField,
                          reduced: reduced, onCopy: onCopy)
        processDetailLine(title: L("可执行文件"), value: path.isEmpty ? L("无法读取") : path,
                          copyKey: path.isEmpty ? nil : "path", copiedField: copiedField,
                          reduced: reduced, onCopy: onCopy)
    }
}

@inline(never)
func searchFieldBar(
    placeholder: String,
    text: Binding<String>,
    reduced: Bool,
    focusBinding: FocusState<Bool>.Binding? = nil
) -> CardBox {
    CardBox(
        radius: 8.5,
        fill: Color(nsColor: .textBackgroundColor).opacity(0.85),
        stroke: Color.primary.opacity(0.11),
        hPad: 9,
        vPad: 6.5
    ) {
        erasedHStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            if let focusBinding {
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused(focusBinding)
            } else {
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            if !text.wrappedValue.isEmpty {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) { text.wrappedValue = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .transition(PanelMotion.badge(reduced: reduced))
                .help(L("清空搜索"))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: text.wrappedValue.isEmpty)
    }
}

struct ActivityToolbarTrailing: View {
    let countText: String?
    @Binding var isPaused: Bool
    let onRefresh: () -> Void

    @State private var spin = 0.0
    @State private var pauseHovered = false
    @State private var refreshHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private var pauseButton: AnyView {
        AnyView(Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) { isPaused.toggle() }
        } label: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isPaused ? Color.orange : (pauseHovered ? .primary : .secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 22)
                .background(
                    isPaused
                        ? Color.orange.opacity(pauseHovered ? 0.22 : 0.14)
                        : (pauseHovered ? Color.primary.opacity(0.06) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .animation(PanelMotion.quick(reduced: reduced), value: pauseHovered)
                .animation(PanelMotion.quick(reduced: reduced), value: isPaused)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { pauseHovered = $0 }
        .help(isPaused ? L("恢复自动刷新") : L("暂停自动刷新")))
    }

    @inline(never)
    private var refreshButton: AnyView {
        AnyView(Button {
            if !reduced {
                withAnimation(PanelMotion.spinCurve) { spin += 360 }
            }
            onRefresh()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(refreshHovered ? .primary : .secondary)
                .rotationEffect(.degrees(reduced ? 0 : spin))
                .frame(width: 24, height: 22)
                .background(
                    refreshHovered ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .animation(PanelMotion.quick(reduced: reduced), value: refreshHovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { refreshHovered = $0 }
        .help(L("刷新")))
    }

    @inline(never)
    var body: AnyView {
        erasedHStack(spacing: 6) {
            if let countText {
                Text(countText)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            erasedHStack(spacing: 0) {
                pauseButton
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 0.75, height: 11)
                refreshButton
            }
            .padding(1.5)
            .background(SegmentSurface(radius: 7.5))
        }
    }
}

@inline(never)
func userScopeFooter(text: String, paused: Bool = false, reduced: Bool, horizontalPadding: CGFloat = 10) -> AnyView {
    AnyView(erasedVStack(spacing: 6) {
        Divider().opacity(0.45)
        erasedHStack(spacing: 5) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if paused {
                StatusPill(text: L("已暂停"), color: .orange)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: paused)
    }
    .padding(.horizontal, horizontalPadding))
}

@inline(never)
func activityPopoverShell(
    placeholder: String,
    query: Binding<String>,
    toolbar: AnyView,
    list: AnyView,
    actionBanners: AnyView,
    footerText: String,
    paused: Bool,
    reduced: Bool
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 0) {
        erasedVStack(alignment: .leading, spacing: 8) {
            searchFieldBar(placeholder: placeholder, text: query, reduced: reduced)
            toolbar
        }
        .padding(horizontal: 10, bottom: 6)
        list
            .overlay(alignment: .bottom) { actionBanners }
        userScopeFooter(text: footerText, paused: paused, reduced: reduced)
    }
}

@inline(never)
func activityWindowShell(
    toolbar: AnyView,
    table: AnyView,
    inspector: AnyView,
    actionBanners: AnyView,
    footerText: String,
    paused: Bool,
    reduced: Bool,
    onFocusSearch: @escaping () -> Void,
    onRefresh: @escaping () -> Void,
    onEscape: @escaping () -> Bool,
    onMoveSelection: @escaping (Int) -> Bool
) -> AnyView {
    let split = AnyView(erasedHStack(spacing: 0) {
        table
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        Divider().opacity(0.38)
        inspector
            .frame(width: 316)
            .frame(maxHeight: .infinity)
            .clipped()
            .overlay(alignment: .bottom) { actionBanners }
    }
    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity))

    let keyHandler = AnyView(WindowActivityKeyHandler(
        onFocusSearch: onFocusSearch,
        onRefresh: onRefresh,
        onEscape: onEscape,
        onMoveSelection: onMoveSelection
    )
    .frame(width: 0, height: 0)
    .allowsHitTesting(false))

    return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
        toolbar
            .padding(horizontal: 18, vertical: 10)
        Divider().opacity(0.38)
        split
        userScopeFooter(
            text: footerText,
            paused: paused,
            reduced: reduced,
            horizontalPadding: 18
        )
        .padding(.bottom, 8)
    }
    .background(keyHandler))
}

@MainActor @inline(never)
func activityPopoverListContainer(
    isEmpty: Bool,
    emptyTransition: AnyTransition,
    emptyAnimation: Animation?,
    hoverTracker: ScrollRowHoverTracker,
    onScrollingChanged: @escaping (Bool) -> Void,
    empty: () -> AnyView,
    content: () -> AnyView
) -> AnyView {
    AnyView(erasedZStack(alignment: .top) {
        if isEmpty {
            empty()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(emptyTransition)
        } else {
            ScrollView {
                content()
                    .padding(horizontal: 10, top: 2, bottom: 6)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .trackScrollActivity(hoverTracker)
            }
            .onAppear { hoverTracker.onScrollingChanged = onScrollingChanged }
            .transition(.opacity)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(emptyAnimation, value: isEmpty))
}

@MainActor @inline(never)
func activityWindowTableContainer<Selection: Hashable>(
    header: AnyView,
    isEmpty: Bool,
    emptyTransition: AnyTransition,
    emptyAnimation: Animation?,
    selection: Selection?,
    scrollOnInitialSelection: Bool = false,
    reduced: Bool,
    hoverTracker: ScrollRowHoverTracker,
    onScrollingChanged: @escaping (Bool) -> Void,
    empty: () -> AnyView,
    content: () -> AnyView
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 0) {
        header
        Divider().opacity(0.30)

        erasedZStack(alignment: .top) {
            if isEmpty {
                empty()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(emptyTransition)
            } else {
                let listContent = content()
                ScrollViewReader { proxy in
                    ScrollView {
                        listContent
                            .padding(horizontal: 12, vertical: 6)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .trackScrollActivity(hoverTracker)
                    }
                    .onChange(of: selection, initial: scrollOnInitialSelection) { _, next in
                        guard let next else { return }
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            proxy.scrollTo(next)
                        }
                    }
                }
                .onAppear { hoverTracker.onScrollingChanged = onScrollingChanged }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(emptyAnimation, value: isEmpty)
    }
}

// MARK: - Window-Mode Inspector Helpers

struct WindowRowBackground: View {
    let selected: Bool
    let hovered: Bool

    @inline(never)
    var body: AnyView {
        if selected {
            return AnyView(RoundedCardSurface(radius: 7.5, fill: Color.accentColor.opacity(0.13), stroke: Color.accentColor.opacity(0.35), lineWidth: 0.75))
        }
        if hovered {
            return AnyView(RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(Color.primary.opacity(0.045)))
        }
        return AnyView(EmptyView())
    }
}

struct WindowSortableColumnHeader: View {
    let title: String
    let active: Bool
    let ascending: Bool
    let alignment: Alignment
    let reduced: Bool
    let action: () -> Void

    @State private var hovered = false

    @inline(never)
    private var sortChevron: AnyView {
        AnyView(Image(systemName: "chevron.up")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .rotationEffect(.degrees(ascending ? 0 : 180))
            .animation(PanelMotion.tactile(reduced: reduced), value: ascending))
    }

    @inline(never)
    var body: AnyView {
        let titleColor: Color = active ? .primary : (hovered ? .secondary : .secondary.opacity(0.68))
        return AnyView(Button {
            withAnimation(PanelMotion.tactile(reduced: reduced), action)
        } label: {
            erasedHStack(spacing: 3) {
                if alignment == .trailing && active {
                    sortChevron
                }
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if alignment != .trailing && active {
                    sortChevron
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(active ? L("点击切换正序或逆序") : L("按%@排序", title)))
    }
}

@MainActor @inline(never)
func activityInspectorTitleRow(
    icon: ProcessIcon,
    title: String,
    subtitleSpacing: CGFloat = 2,
    reduced: Bool,
    onClearSelection: @escaping () -> Void,
    subtitle: () -> AnyView
) -> AnyView {
    erasedHStack(alignment: .top, spacing: 10) {
        ProcessIconView(icon: icon)
            .scaleEffect(1.3)
            .frame(width: 24, height: 24)
            .padding(.top, 1)

        erasedVStack(alignment: .leading, spacing: subtitleSpacing) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            subtitle()
        }

        Spacer(minLength: 4)

        activityInspectorClearSelection(reduced: reduced, action: onClearSelection)
    }
}

@MainActor @inline(never)
func activityInspectorScaffold(
    header: AnyView,
    body: AnyView,
    footer: AnyView? = nil
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 0) {
        header
            .padding(14)
        Divider().opacity(0.35)
        ScrollView {
            body
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .stabilizeVerticalScroll()
        }
        if let footer {
            Divider().opacity(0.35)
            footer
                .padding(horizontal: 14, vertical: 10)
        }
    }
}

@inline(never)
func activityInspectorClearSelection(reduced: Bool, action: @escaping () -> Void) -> AnyView {
    AnyView(Button {
        withAnimation(PanelMotion.snappy(reduced: reduced), action)
    } label: {
        Image(systemName: "xmark")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(Color.primary.opacity(0.05), in: Circle())
    }
    .buttonStyle(.plain)
    .help(L("取消选择")))
}

@inline(never)
func activityInspectorEndAction(isProtected: Bool, busy: Bool, compact: Bool = false, action: @escaping () -> Void) -> AnyView {
    if isProtected {
        return AnyView(Label(L("系统保护进程"), systemImage: "lock.shield")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(horizontal: compact ? 7 : 8, vertical: compact ? 3 : 4)
            .background(Color.primary.opacity(0.05), in: Capsule()))
    }
    return AnyView(ActionButton(title: L("结束进程…"), icon: "xmark.circle", destructive: true, action: action)
        .tint(.red)
        .disabled(busy))
}

@inline(never)
func activityInspectorProcessDetails(
    commandLine: String,
    directory: String,
    path: String,
    copiedField: String?,
    reduced: Bool,
    onCopy: @escaping (String, String) -> Void
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 11) {
        if !commandLine.isEmpty {
            activityInspectorDetailBlock(title: L("启动命令"), value: commandLine, copyKey: "cmd",
                                         copiedField: copiedField, reduced: reduced, onCopy: onCopy)
        }
        activityInspectorDetailBlock(title: L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory,
                                     copyKey: directory.isEmpty ? nil : "cwd", copiedField: copiedField,
                                     reduced: reduced, onCopy: onCopy)
        activityInspectorDetailBlock(title: L("可执行文件"), value: path.isEmpty ? L("无法读取") : path,
                                     copyKey: path.isEmpty ? nil : "path", copiedField: copiedField,
                                     reduced: reduced, onCopy: onCopy)
    }
}

@inline(never)
private func inspectorCopyButton(
    title: String,
    value: String,
    copyKey: String,
    copied: Bool,
    reduced: Bool,
    onCopy: @escaping (String, String) -> Void
) -> AnyView {
    AnyView(Button {
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            onCopy(value, copyKey)
        }
    } label: {
        erasedHStack(spacing: 3) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 9.5, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
            Text(copied ? L("已复制") : L("复制"))
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(copied ? .green : .secondary)
        .padding(horizontal: 5.5, vertical: 2)
        .background(Color.primary.opacity(copied ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
    }
    .buttonStyle(.plain)
    .animation(PanelMotion.quick(reduced: reduced), value: copied)
    .help(copied ? L("已复制") : L("复制%@", title)))
}

@inline(never)
func activityInspectorDetailBlock(
    title: String,
    value: String,
    copyKey: String? = nil,
    copiedField: String? = nil,
    reduced: Bool = false,
    onCopy: @escaping (String, String) -> Void = { _, _ in },
    valueStyle: HierarchicalShapeStyle? = nil,
    monospaced: Bool = true
) -> AnyView {
    let copied = copyKey != nil && copiedField == copyKey
    let header = erasedHStack(spacing: 6) {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
        Spacer(minLength: 4)
        if let copyKey {
            inspectorCopyButton(title: title, value: value, copyKey: copyKey, copied: copied, reduced: reduced, onCopy: onCopy)
        }
    }
    let baseFont = Font.system(size: 11)
    let bodyText = AnyView(Text(value)
        .font(monospaced ? baseFont.monospaced() : baseFont.monospacedDigit())
        .foregroundStyle(valueStyle ?? (copyKey == nil && value == L("无法读取") ? .tertiary : .primary))
        .textSelection(.enabled)
        .lineLimit(6)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(horizontal: 8, vertical: 6)
        .background(RoundedCardSurface(radius: 6.5, fill: Color.primary.opacity(0.038), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)))
    return erasedVStack(alignment: .leading, spacing: 4) {
        header
        bodyText
    }
}

@inline(never)
func activityInspectorMetricTile(title: String, value: String, valueColor: Color = .primary) -> AnyView {
    AnyView(erasedVStack(alignment: .leading, spacing: 2) {
        Text(title)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        Text(value)
            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(valueColor)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(horizontal: 9, vertical: 7)
    .background(RoundedCardSurface(radius: 7.5, fill: Color.primary.opacity(0.04), stroke: Color.primary.opacity(0.07), lineWidth: 0.5)))
}

@inline(never)
func activityInspectorMetricRow(
    _ tiles: [(title: String, value: String, color: Color)],
    spacing: CGFloat = 8
) -> AnyView {
    erasedHStack(spacing: spacing) {
        ForEach(tiles.indices, id: \.self) { i in
            activityInspectorMetricTile(
                title: tiles[i].title,
                value: tiles[i].value,
                valueColor: tiles[i].color
            )
        }
    }
}

@inline(never)
func activityInspectorEmptyView(
    icon: String,
    title: String,
    detail: String,
    stats: [(title: String, value: String)]
) -> AnyView {
    AnyView(erasedVStack(alignment: .leading, spacing: 14) {
        if !stats.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(stats.indices, id: \.self) { i in
                    activityInspectorMetricTile(title: stats[i].title, value: stats[i].value)
                }
            }
        }
        Spacer(minLength: 12)
        erasedVStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        Spacer(minLength: 24)
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
}

@inline(never)
func processPortChipsRow(
    ports: [PortRow],
    reduced: Bool,
    onInspect: ((PortRow) -> Void)?
) -> AnyView {
    let visible = Array(ports.prefix(3))
    let overflow = max(0, ports.count - visible.count)
    return erasedHStack(spacing: 4) {
        ForEach(visible) { port in
            ProcessPortChip(port: port, reduced: reduced, onInspect: onInspect)
        }
        if overflow > 0 {
            Text("+\(overflow)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(horizontal: 5.5, vertical: 3)
                .background(
                    RoundedCardSurface(
                        radius: 5.5,
                        fill: Color.primary.opacity(0.04),
                        stroke: Color.primary.opacity(0.08),
                        lineWidth: 0.5
                    )
                )
                .help(ports.dropFirst(3).map { ":\($0.localPort) \($0.transport)" }.joined(separator: ", "))
        }
    }
}

struct ProcessPortChip: View {
    let port: PortRow
    let reduced: Bool
    let onInspect: ((PortRow) -> Void)?

    @State private var hovered = false

    @inline(never)
    private func chipLabel(interactive: Bool) -> AnyView {
        let tint: Color = port.transport.hasPrefix("UDP") ? .purple : .green
        return AnyView(erasedHStack(spacing: 4) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(":\(port.localPort)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
            Text(port.transport)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            if interactive {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(hovered ? Color.accentColor : Color.secondary)
            }
        }
        .padding(horizontal: 6.5, vertical: 3)
        .background(
            RoundedCardSurface(
                radius: 5.5,
                fill: hovered && interactive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045),
                stroke: hovered && interactive ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.09),
                lineWidth: 0.5
            )
        )
        .animation(PanelMotion.micro(reduced: reduced), value: hovered))
    }

    @inline(never)
    var body: AnyView {
        if let onInspect {
            return AnyView(Button { onInspect(port) } label: { chipLabel(interactive: true) }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .help(L("在端口页查看")))
        }
        return chipLabel(interactive: false)
    }
}

struct WindowActivityKeyHandler: NSViewRepresentable {
    let onFocusSearch: () -> Void
    let onRefresh: () -> Void
    let onEscape: () -> Bool
    let onMoveSelection: (Int) -> Bool

    func makeNSView(context: Context) -> KeyMonitorView {
        let view = KeyMonitorView(frame: .zero)
        view.handler = self
        return view
    }

    func updateNSView(_ nsView: KeyMonitorView, context: Context) {
        nsView.handler = self
    }

    static func dismantleNSView(_ nsView: KeyMonitorView, coordinator: ()) {
        nsView.removeMonitor()
    }

    final class KeyMonitorView: NSView {
        private var monitor: Any?
        var handler: WindowActivityKeyHandler?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    self?.handle(event) ?? event
                }
            } else {
                removeMonitor()
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let hostWindow = window,
                  event.window === hostWindow,
                  hostWindow.isKeyWindow,
                  hostWindow.attachedSheet == nil,
                  let handler else {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
                if key == "f" { handler.onFocusSearch(); return nil }
                if key == "r" { handler.onRefresh(); return nil }
            }
            guard mods.isEmpty else { return event }
            let editor = hostWindow.firstResponder as? NSTextView
            if editor?.hasMarkedText() == true { return event }
            switch event.keyCode {
            case 53:
                return handler.onEscape() ? nil : event
            case 126, 125:
                guard editor == nil else { return event }
                return handler.onMoveSelection(event.keyCode == 126 ? -1 : 1) ? nil : event
            default:
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

struct ProcessActionBannersView: View {
    @Binding var state: ActivityActionState
    let detail: String
    let reduced: Bool
    let onRescan: (() -> Void)?
    var onConfirm: (() -> Void)? = nil
    var onForce: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var bannerTransition: AnyTransition {
        reduced
            ? .opacity
            : .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.98))
    }

    @inline(never)
    private func bannerCardBackground(tint: Color, strokeAlpha: Double) -> AnyView {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return AnyView(shape
            .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.94 : 0.96))
            .overlay(shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.09)))
            .overlay(shape.strokeBorder(tint.opacity(strokeAlpha), lineWidth: 0.75))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 10, x: 0, y: 4))
    }

    @inline(never)
    private func confirmationActions(color: Color, force: Bool) -> AnyView {
        erasedHStack(spacing: 6) {
            Spacer()
            Button(L("取消")) { state.cancel() }
                .buttonStyle(TickerButtonStyle())
            Button(force ? L("强制结束") : L("确认结束"), role: .destructive) {
                if let onConfirm {
                    onConfirm()
                } else if state.confirm() {
                    onRescan?()
                }
            }
            .buttonStyle(TickerButtonStyle(prominent: true, tint: color))
        }
    }

    @inline(never)
    private func confirmationBanner(row: ActivityActionState.Target, cur: ActivityActionState) -> AnyView {
        let color: Color = cur.force ? .red : .orange
        let isTree = cur.treeChildCount > 0
        let titleText = isTree
            ? (cur.force
                ? L("强制结束进程树（含 %d 个子进程）", cur.treeChildCount)
                : L("结束进程树（含 %d 个子进程）", cur.treeChildCount))
            : "\(cur.force ? L("强制结束 (SIGKILL)") : L("请求退出 (SIGTERM)")) \(row.name)"
        let subtitleText = isTree
            ? "PID \(row.pid) · \(row.name) · \(L("该进程及其所有子进程将被终止。"))"
            : "PID \(row.pid) · " + detail
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            erasedHStack(spacing: 6) {
                Image(systemName: cur.force ? "bolt.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(color)
                Text(titleText)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(subtitleText)
                .font(.caption)
                .foregroundStyle(.secondary)
            confirmationActions(color: color, force: cur.force)
        }
        .padding(10)
        .background(bannerCardBackground(tint: color, strokeAlpha: 0.36)))
    }

    @inline(never)
    private func waitingBanner(row: ActivityActionState.Target, isTree: Bool) -> AnyView {
        AnyView(erasedHStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(isTree
                ? L("正在等待进程树 %@（PID %d）退出…", row.name, Int(row.pid))
                : L("正在等待 %@（PID %d）退出…", row.name, Int(row.pid)))
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Button(L("立即强制")) {
                if let onForce { onForce() } else { state.requestForce() }
            }
            .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
        }
        .padding(horizontal: 10, vertical: 8)
        .background(bannerCardBackground(tint: .accentColor, strokeAlpha: 0.30)))
    }

    @inline(never)
    private func errorBanner(_ error: String) -> AnyView {
        AnyView(erasedHStack(spacing: 6) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            Text(error).font(.caption).foregroundStyle(.red)
            Spacer()
            Button(action: { state.error = nil }) {
                Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(horizontal: 10, vertical: 8)
        .background(bannerCardBackground(tint: .red, strokeAlpha: 0.34)))
    }

    @inline(never)
    var body: AnyView {
        let cur = state
        return AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            if let row = cur.confirmation {
                confirmationBanner(row: row, cur: cur)
                    .id("confirm-\(row.pid)-\(cur.force)-\(cur.treeChildCount)")
                    .transition(bannerTransition)
            }
            if let row = cur.waitingFor {
                let isTree = cur.treeChildCount > 0
                waitingBanner(row: row, isTree: isTree)
                    .id("wait-\(row.pid)-\(isTree)")
                    .transition(bannerTransition)
            }
            if let error = cur.error {
                errorBanner(error)
                    .id("err-\(error)")
                    .transition(bannerTransition)
            }
        }
        .padding(horizontal: 10, bottom: 8)
        .animation(PanelMotion.tactile(reduced: reduced), value: cur))
    }
}
