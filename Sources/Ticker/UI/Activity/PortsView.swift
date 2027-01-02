import AppKit
import SwiftUI

enum TransportFilter: String {
    case all, tcp, udp

    init(config: String) {
        self = TransportFilter(rawValue: config.lowercased()) ?? .all
    }
}

enum PortSortColumn: Equatable {
    case name
    case state
    case transport
    case port
}

@MainActor @Observable
final class PortsModel: ActivityActionModel {
    struct Filters: Equatable {
        static let all = Filters(established: true)

        var query = ""
        var listening = true
        var established = false
        var devOnly = false
        var transport: TransportFilter = .all
    }

    var filters = Filters() {
        didSet {
            guard filters != oldValue else { return }
            filterRevision &+= 1
            if filters.query != oldValue.query {
                searchTerms = filters.query.lowercased().split(whereSeparator: \.isWhitespace)
                    .map { SearchTerm($0, username: username) }
            }
            filter()
        }
    }
    var selection: PortRow.ID?
    var sortColumn: PortSortColumn? = nil
    var sortAscending = true
    private(set) var filterRevision = 0
    private(set) var sortRevision = 0
    private(set) var visibleRows: [PortRow] = []
    private(set) var visibleCount = 0
    enum EmptyStateKind: Equatable {
        case scanning, noPorts, noDev, noMatch
        var message: String {
            switch self {
            case .scanning: return L("正在扫描端口…")
            case .noPorts: return L("当前用户暂无可见端口")
            case .noDev: return L("未发现开发服务")
            case .noMatch: return L("没有符合筛选条件的端口")
            }
        }
    }
    private(set) var emptyKind: EmptyStateKind = .scanning
    var emptyMessage: String { emptyKind.message }
    var directory = ""
    var commandLine = ""
    var processRSS: UInt64 = 0
    var copiedField: String?
    var processAction = ActivityActionState()
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { scrollBuffer.discardPending() }
            onPausedChange?(isPaused)
        }
    }

    @ObservationIgnored private var snapshot: [PortRow]?
    @ObservationIgnored private var scrollBuffer = ScrollDeferredBuffer<PortRow>()
    var isScrolling: Bool { scrollBuffer.isScrolling }
    @ObservationIgnored private var searchTerms: [SearchTerm] = []
    @ObservationIgnored private var excluded = Set<Int>()
    @ObservationIgnored private var sortIndicesScratch: [Int] = []
    @ObservationIgnored private var configured = false
    @ObservationIgnored private(set) var defaults = Config.Ports()
    @ObservationIgnored private var pendingFocusRow: PortRow?
    @ObservationIgnored var copyResetTask: Task<Void, Never>?
    private let username = ProcessIconCache.currentUserName.lowercased()
    private let uid = getuid()
    private let iconCache = ProcessIconCache.shared
    @ObservationIgnored var onRescan: (() -> Void)?
    @ObservationIgnored var onPausedChange: ((Bool) -> Void)?

    nonisolated private static let ephemeralPortStart = 49152
    nonisolated private static let devProcList: StaticString = """
    node bun deno npm pnpm yarn vite next nuxt astro svelte esbuild webpack rspack rsbuild turbopack parcel tsx ts-node storybook \
    python python3 uvicorn gunicorn flask django fastapi streamlit gradio jupyter ruby rails puma sidekiq php php-fpm java gradle mvn \
    go air cargo rustc dotnet beam.smp elixir mix swift hugo zola jekyll mkdocs caddy nginx traefik haproxy envoy mitmproxy mitmweb whistle \
    postgres postmaster mysqld mariadbd redis-server valkey-server mongod memcached minio nats-server clickhouse etcd consul vault \
    qdrant meilisearch milvus surreal pocketbase ollama llama-server vllm docker com.docker.backend orbstack colima limactl kubectl k3s kind \
    cloudflared ngrok frpc frps vite-node wrangler workerd
    """
    nonisolated private static let devHintList: StaticString =
        "/nvm/ /.nvm/ /fnm/ /.fnm/ /volta/ /.volta/ /.bun/ /.deno/ /pyenv/ /.pyenv/ /.venv/ /venv/ /node_modules/ /pnpm/ /.cargo/ /go/bin/ /target/debug/ /target/release/ /.build/ /var/folders/"

    /// Match dev services by process identity, dev-infrastructure app bundle, or standalone CLI listener.
    /// Excludes macOS ephemeral loopback RPC ports (49152..65535) for generic CLI/helper processes so
    /// internal IPC sockets do not spam the list while keeping all custom 1..49151 ports, wildcard (*)
    /// servers, gRPC 50051, and known dev runtimes on any port.
    nonisolated static func matchesDevService(_ row: PortRow, isListener: Bool) -> Bool {
        if tickerContainsAnyToken(row.path, "/System/ /usr/libexec/ /Library/Apple/ /sbin/ /usr/sbin/", prefixOnly: true) {
            return false
        }
        let lowerName = row.name.lowercased()
        let scope = PortScanner.bindScope(for: row.localAddress)
        let isIntentionalPort = row.localPort > 0
            && (row.localPort < ephemeralPortStart || scope == "*" || row.localPort == 50051)
        if tickerInDelimitedSet(lowerName, devProcList)
            || lowerName.hasPrefix("python3.")
            || lowerName.hasPrefix("node-")
            || (lowerName.hasPrefix("php") && lowerName.count <= 6)
            || lowerName.contains("next-server") {
            return row.localPort > 0
        }
        if let appPath = ProcessIconCache.enclosingAppPath(for: row.path) {
            let trimmed = appPath.utf8.dropLast(4)
            let start = trimmed.lastIndex(of: 0x2F).map { trimmed.index(after: $0) } ?? trimmed.startIndex
            let appStem = String(decoding: trimmed[start...], as: UTF8.self).lowercased()
            return tickerInDelimitedSet(appStem, "docker|orbstack|postgres|ollama|mamp|herd|local|devkinsta|lm studio", separator: 124) && isIntentionalPort
        }
        let lowerPath = row.path.lowercased()
        if tickerContainsAnyToken(lowerPath, devHintList) {
            return isIntentionalPort
        }
        if row.state == "LISTEN" && isIntentionalPort {
            return true
        }
        if isListener && row.localPort > 0 && row.localPort != 5353 && row.localPort < ephemeralPortStart && !row.path.isEmpty {
            return true
        }
        return false
    }

    nonisolated static func isListener(_ row: PortRow) -> Bool {
        row.state == "LISTEN" || row.state == "BOUND"
    }

    nonisolated static func isConnected(_ row: PortRow) -> Bool {
        row.state == "ESTABLISHED" || row.state == "CONNECTED"
    }

    func icon(for row: PortRow) -> ProcessIcon {
        iconCache.icon(name: row.name, path: row.path)
    }

    func select(_ row: PortRow) {
        pendingFocusRow = nil
        clearCopiedFeedback()
        if selection == row.id { selection = nil; return }
        selection = row.id
        loadDetails(for: row)
    }

    func highlight(_ row: PortRow) {
        pendingFocusRow = nil
        guard selection != row.id else { return }
        clearCopiedFeedback()
        selection = row.id
        loadDetails(for: row)
    }

    func applyScope(devOnly: Bool) {
        var next = filters
        next.query = ""
        next.listening = true
        next.devOnly = devOnly
        if next.transport != .all { next.transport = .all }
        if next != filters { filters = next }
    }

    func focusPort(_ row: PortRow, devOnly: Bool? = nil) {
        var next = filters
        next.query = ""
        let isListener = Self.isListener(row)
        let isConnected = Self.isConnected(row)
        if let devOnly {
            next.devOnly = devOnly && Self.matchesDevService(row, isListener: isListener)
        } else {
            next.devOnly = false
        }
        if isListener { next.listening = true }
        if isConnected { next.established = true }
        if next.transport != .all { next.transport = .all }
        if next != filters { filters = next }

        clearCopiedFeedback()
        if let matched = Self.focusMatch(row, in: visibleRows) {
            pendingFocusRow = nil
            selection = matched.id
            loadDetails(for: matched)
        } else {
            selection = nil
            pendingFocusRow = row
            // Navigation publishes the destination's scan demand before this request runs.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingFocusRow?.id == row.id else { return }
                self.onRescan?()
            }
        }
    }

    private func loadDetails(for row: PortRow) {
        let details = ProcessScanner.inspectDetails(pid: row.pid, start: row.start)
        directory = details.cwd
        commandLine = details.cmd
        processRSS = details.rss
    }

    private static let nonWebPorts: Set<Int> = [22, 25, 53, 389, 636, 1433, 1521, 2379, 2380, 3306, 4222, 5432, 5672, 6379, 6380, 9092, 11211, 27017]

    static func browserURL(for row: PortRow) -> URL? {
        guard row.state == "LISTEN", row.transport.hasPrefix("TCP"), row.localPort > 0,
              !nonWebPorts.contains(row.localPort) else { return nil }
        let scheme = (row.localPort == 443 || row.localPort == 8443) ? "https" : "http"
        let host: String
        switch row.localAddress {
        case "", "*", "0.0.0.0", "::", "127.0.0.1", "::1":
            host = "localhost"
        default:
            host = row.localAddress.contains(":") ? "[\(row.localAddress)]" : row.localAddress
        }
        return URL(string: "\(scheme)://\(host):\(row.localPort)")
    }

    func openInBrowser(_ row: PortRow) {
        if let url = Self.browserURL(for: row) {
            NSWorkspace.shared.open(url)
        }
    }

    static func curlCommand(for row: PortRow) -> String? {
        guard let url = browserURL(for: row) else { return nil }
        let flags = url.host?.contains(":") == true ? " --globoff" : ""
        let quoted = url.absoluteString.replacingOccurrences(of: "'", with: "'\\''")
        return "curl -i\(flags) '\(quoted)'"
    }

    func reloadProcess(_ row: PortRow) {
        processAction.requestReload(.init(pid: row.pid, start: row.start, name: row.name))
    }

    func setScrolling(_ scrolling: Bool) {
        if let pending = scrollBuffer.setScrolling(scrolling).flushed {
            update(pending)
        }
    }

    func freezeForDisclosure(reduced: Bool) {
        let duration = reduced ? 0 : PanelMotion.standardDuration + 0.06
        scrollBuffer.freeze(for: duration) { [weak self] in
            guard let self, let pending = self.scrollBuffer.flushExpiredFreeze() else { return }
            self.update(pending)
        }
    }

    func rescanNow() {
        if let pending = scrollBuffer.clearFreeze() {
            update(pending)
        }
        onRescan?()
    }

    func update(_ rows: [PortRow]?) {
        if scrollBuffer.deferIfScrolling(rows) { return }
        guard rows != snapshot || pendingFocusRow != nil else { return }
        snapshot = rows
        if let rows {
            reconcileRemovals(rows.lazy.map { ProcessRow.ID(pid: $0.pid, start: $0.start) })
        }
        filter(scanCompleted: rows != nil)
    }

    func configure(_ config: Config.Ports) {
        var next = filters
        if !configured || defaults.showListening != config.showListening { next.listening = config.showListening }
        if !configured || defaults.showEstablished != config.showEstablished { next.established = config.showEstablished }
        if !configured || defaults.devOnly != config.devOnly { next.devOnly = config.devOnly }
        if !configured || defaults.transport != config.transport { next.transport = TransportFilter(config: config.transport) }
        let newExcluded = Set(config.excludePorts)
        let exclusionsChanged = excluded != newExcluded
        excluded = newExcluded
        configured = true
        defaults = config
        if next != filters { filters = next }
        else if exclusionsChanged { filter() }
    }

    private enum SearchTerm {
        case port(ClosedRange<Int>?), user(UInt32?, currentUser: Bool), text(String, number: Int?)

        @inline(never)
        init(_ term: Substring, username: String) {
            let s = String(term)
            if s.hasPrefix("port:") {
                let parts = s.dropFirst(5).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, let lo = Int(parts[0]), let hi = Int(parts[1]), lo > 0, hi >= lo {
                    self = .port(lo...hi)
                } else if parts.count == 1, let p = Int(parts[0]), p > 0 {
                    self = .port(p...p)
                } else {
                    self = .port(nil)
                }
            } else if s.hasPrefix("user:") {
                let user = String(s.dropFirst(5))
                self = .user(UInt32(user), currentUser: user == username)
            } else {
                self = .text(s, number: Int(s))
            }
        }

        func matches(_ row: PortRow, uid: UInt32) -> Bool {
            switch self {
            case .port(let range):
                guard let range else { return false }
                return range.contains(row.localPort) || (row.remotePort > 0 && range.contains(row.remotePort))
            case .user(let id, let currentUser):
                return row.uid == id || (currentUser && row.uid == uid)
            case .text(let text, let num):
                if let num, Int(row.pid) == num || row.localPort == num { return true }
                return row.name == text || row.name.localizedCaseInsensitiveContains(text)
                    || row.path.localizedCaseInsensitiveContains(text)
            }
        }
    }

    private struct DualStackKey: Hashable {
        let pid: Int32
        let start: UInt64
        let localPort: Int
        let transport: String
        let state: String
        let scope: String
    }

    private static func dualStackKey(_ row: PortRow) -> DualStackKey? {
        guard isListener(row), row.localPort > 0 else { return nil }
        let scope = PortScanner.bindScope(for: row.localAddress)
        guard scope == "localhost" || scope == "*" else { return nil }
        return DualStackKey(pid: row.pid, start: row.start, localPort: row.localPort,
                            transport: row.transport, state: row.state, scope: scope)
    }

    private static func focusMatch(_ target: PortRow, in rows: [PortRow]) -> PortRow? {
        if let exact = rows.first(where: { $0.id == target.id }) { return exact }
        guard let key = dualStackKey(target) else { return nil }
        return rows.first { dualStackKey($0) == key }
    }

    @inline(never)
    private func filter(scanCompleted: Bool = false) {
        let filters = self.filters
        let terms = searchTerms
        var protection: [Int32: (start: UInt64, isProtected: Bool)] = [:]
        var matches: [PortRow] = []
        var listenerIndex: [DualStackKey: Int] = [:]
        for row in snapshot ?? [] {
            let isListener = Self.isListener(row)
            let isConnected = Self.isConnected(row)
            guard (filters.listening && isListener) || (filters.established && isConnected),
                  !excluded.contains(row.localPort) else { continue }
            switch filters.transport {
            case .all: break
            case .tcp: guard row.transport.hasPrefix("TCP") else { continue }
            case .udp: guard row.transport.hasPrefix("UDP") else { continue }
            }
            guard terms.allSatisfy({ $0.matches(row, uid: uid) }) else { continue }
            if filters.devOnly {
                guard Self.matchesDevService(row, isListener: isListener) else { continue }
                if protection[row.pid]?.start != row.start {
                    protection[row.pid] = (row.start, Killer.isProtected(pid: row.pid, start: row.start))
                }
                if protection[row.pid]?.isProtected == true { continue }
            }
            // Preserve order while merging dual-stack listeners, preferring IPv4.
            guard let key = Self.dualStackKey(row) else {
                matches.append(row)
                continue
            }
            if let existingIdx = listenerIndex[key] {
                // Prefer IPv4 over IPv6 when collapsing identical dual-stack listeners.
                if matches[existingIdx].localAddress.contains(":") && !row.localAddress.contains(":") {
                    matches[existingIdx] = row
                }
            } else {
                listenerIndex[key] = matches.count
                matches.append(row)
            }
        }
        if let sortColumn {
            let ascending = self.sortAscending
            activitySortIndices(&sortIndicesScratch, count: matches.count) { a, b in
                Self.orderedBefore(matches[a], matches[b], column: sortColumn, ascending: ascending)
            }
            matches = sortIndicesScratch.map { matches[$0] }
        }
        if let pending = pendingFocusRow {
            if let matched = Self.focusMatch(pending, in: matches) {
                pendingFocusRow = nil
                if selection != matched.id {
                    clearCopiedFeedback()
                    selection = matched.id
                    loadDetails(for: matched)
                }
            } else if scanCompleted {
                pendingFocusRow = nil
            }
        }
        if let selection, !matches.contains(where: { $0.id == selection }) { self.selection = nil }
        if visibleRows != matches { visibleRows = matches }
        if visibleCount != matches.count { visibleCount = matches.count }
        if !matches.isEmpty {
            iconCache.prefetchAppIcons(for: matches.prefix(32))
        } else {
            let kind: EmptyStateKind = snapshot == nil ? .scanning
                : (snapshot?.isEmpty == true ? .noPorts
                    : (filters.devOnly && filters.query.isEmpty ? .noDev : .noMatch))
            if kind != emptyKind { emptyKind = kind }
        }
    }

    func close() {
        isPaused = false
        scrollBuffer.reset()
        pendingFocusRow = nil
        sortIndicesScratch.removeAll()
        processAction = ActivityActionState()
        selection = nil
        clearCopiedFeedback()
        directory = ""
        commandLine = ""
        processRSS = 0
        update(nil)
    }

    func tick() {
        tickProcessAction()
    }

    func requestEnd(_ row: PortRow) {
        if processAction.request(.init(pid: row.pid, start: row.start, name: row.name), config: defaults) { onRescan?() }
    }

    func toggleSort(_ column: PortSortColumn) {
        if sortColumn == column {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = true
        }
        sortRevision &+= 1
        filter()
    }

    @inline(never)
    private static func orderedBefore(_ lhs: PortRow, _ rhs: PortRow, column: PortSortColumn, ascending: Bool) -> Bool {
        switch column {
        case .name:
            if let ordered = activityCompareNames(lhs.name, rhs.name, ascending: ascending) { return ordered }
        case .state:
            let lListen = Self.isListener(lhs)
            let rListen = Self.isListener(rhs)
            if lListen != rListen { return ascending ? lListen : rListen }
            if let ordered = activityCompare(lhs.state, rhs.state, ascending: ascending) { return ordered }
            if let ordered = activityCompare(PortScanner.bindScope(for: lhs.localAddress),
                                             PortScanner.bindScope(for: rhs.localAddress),
                                             ascending: ascending) { return ordered }
        case .transport:
            if let ordered = activityCompare(lhs.transport, rhs.transport, ascending: ascending) { return ordered }
        case .port:
            if let ordered = activityCompare(lhs.localPort, rhs.localPort, ascending: ascending) { return ordered }
        }
        if lhs.localPort != rhs.localPort { return lhs.localPort < rhs.localPort }
        if column != .name, let ordered = activityCompareNames(lhs.name, rhs.name) { return ordered }
        if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
        if lhs.transport != rhs.transport { return lhs.transport < rhs.transport }
        if lhs.localAddress != rhs.localAddress { return lhs.localAddress < rhs.localAddress }
        return lhs.remotePort < rhs.remotePort
    }

}

struct PortsView: View {
    let model: PortsModel
    let processes: ProcessesModel
    let activityState: PanelActivityState
    let onSelectSubPage: (ActivitySubPage) -> Void
    let onReleaseSubPage: (ActivitySubPage) -> Void
    @ViewState private var hoveredSubPage: ActivitySubPage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func sideSlide(trailing: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        let distance: CGFloat = trailing ? 14 : -14
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: distance)),
            removal: .opacity.combined(with: .offset(x: distance * 0.45))
        )
    }

    @inline(never)
    var body: AnyView {
        let subPage = activityState.subPage
        return erasedVStack(alignment: .leading, spacing: 8) {
            subPageSwitcher(subPage: subPage)
                .erasedPadding(.horizontal, 10)
            erasedZStack(alignment: .topLeading) {
                if subPage == .processes {
                    ProcessesSubView(model: processes)
                        .id(ActivitySubPage.processes)
                        .erasedTransition(sideSlide(trailing: true))
                        .erasedOnDisappear { onReleaseSubPage(.processes) }
                } else {
                    PortSubView(model: model)
                        .id(ActivitySubPage.ports)
                        .erasedTransition(sideSlide(trailing: false))
                        .erasedOnDisappear { onReleaseSubPage(.ports) }
                }
            }
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .erasedClipped()
            .erasedMotion(.stage, reduced: reduced, value: subPage)
        }
        .erasedPadding(.vertical, 10)
    }

    @inline(never)
    private func subPageButton(_ item: ActivitySubPage, subPage: ActivitySubPage) -> AnyView {
        let active = subPage == item
        let isHovered = hoveredSubPage == item && !active
        return erasedPlainButton {
            withAnimation(PanelMotion.stage(reduced: reduced)) {
                onSelectSubPage(item)
            }
        } label: {
            erasedHStack(spacing: 5) {
                uiIcon(item == .ports ? "network" : "cpu", size: 10.5, weight: active ? .semibold : .regular, color: active ? .accentColor : (isHovered ? .primary : .secondary))
                uiText(item.title, size: 11.5, weight: active ? .semibold : .medium, color: active ? .primary : (isHovered ? primaryInk(0.85) : .secondary))
            }
            .erasedFlexFrame(maxWidth: .infinity)
            .erasedPadding(.vertical, 4.5)
            .erasedRoundedFill(isHovered ? primaryInk(0.045) : Color.clear, radius: 6.5)
            .erasedMotion(.quick, reduced: reduced, value: isHovered)
            .erasedContentRect()
        }
        .erasedOnHover { over in
            hoveredSubPage = over ? item : (hoveredSubPage == item ? nil : hoveredSubPage)
        }
    }

    @inline(never)
    private func subPageSwitcher(subPage: ActivitySubPage) -> AnyView {
        let items = ActivitySubPage.allCases
        let selectedIndex = items.firstIndex(of: subPage) ?? 0
        let spacing: CGFloat = 2
        return AnyView(erasedZStack(alignment: .leading) {
            SlidingTrackHighlight(
                count: items.count,
                selectedIndex: selectedIndex,
                spacing: spacing,
                surface: AnyView(SegmentSurface(radius: 6.5, selected: true).shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5))
            )

            erasedHStack(spacing: spacing) {
                ForEach(items) { item in
                    subPageButton(item, subPage: subPage)
                }
            }
        }
        .erasedFixedSize(horizontal: false, vertical: true)
        .erasedPadding(2)
        .background(SegmentSurface(radius: 8.5)))
    }

}
