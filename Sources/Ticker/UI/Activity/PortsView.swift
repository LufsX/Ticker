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
final class PortsModel {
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
    var processAction = ProcessActionState()
    var isPaused = false { didSet { if isPaused != oldValue { onPausedChange?(isPaused) } } }

    @ObservationIgnored private var snapshot: [PortRow]?
    @ObservationIgnored private var deferredRows: [PortRow]?
    @ObservationIgnored private var hasDeferredRows = false
    @ObservationIgnored private(set) var isScrolling = false
    @ObservationIgnored private var searchTerms: [SearchTerm] = []
    @ObservationIgnored private var excluded = Set<Int>()
    @ObservationIgnored private var configured = false
    @ObservationIgnored private(set) var defaults = Config.Ports()
    private let username = ProcessIconCache.currentUserName.lowercased()
    private let uid = getuid()
    private let iconCache = ProcessIconCache.shared
    @ObservationIgnored var onRescan: (() -> Void)?
    @ObservationIgnored var onPausedChange: ((Bool) -> Void)?

    private static let ephemeralPortStart = 49152
    private static let devProcList: StaticString = """
    node bun deno npm pnpm yarn vite next nuxt astro svelte esbuild webpack rspack rsbuild turbopack parcel tsx ts-node storybook \
    python python3 uvicorn gunicorn flask django fastapi streamlit gradio jupyter ruby rails puma sidekiq php php-fpm java gradle mvn \
    go air cargo rustc dotnet beam.smp elixir mix swift hugo zola jekyll mkdocs caddy nginx traefik haproxy envoy mitmproxy mitmweb whistle \
    postgres postmaster mysqld mariadbd redis-server valkey-server mongod memcached minio nats-server clickhouse etcd consul vault \
    qdrant meilisearch milvus surreal pocketbase ollama llama-server vllm docker com.docker.backend orbstack colima limactl kubectl k3s kind \
    cloudflared ngrok frpc frps vite-node wrangler workerd
    """
    private static let devHintList: StaticString =
        "/nvm/ /.nvm/ /fnm/ /.fnm/ /volta/ /.volta/ /.bun/ /.deno/ /pyenv/ /.pyenv/ /.venv/ /venv/ /node_modules/ /pnpm/ /.cargo/ /go/bin/ /target/debug/ /target/release/ /.build/ /var/folders/"

    /// Match dev services by process identity, dev-infrastructure app bundle, or standalone CLI listener.
    /// Excludes macOS ephemeral loopback RPC ports (49152..65535) for generic CLI/helper processes so
    /// internal IPC sockets do not spam the list while keeping all custom 1..49151 ports, wildcard (*)
    /// servers, gRPC 50051, and known dev runtimes on any port.
    private static func matchesDevService(_ row: PortRow, isListener: Bool) -> Bool {
        if tickerContainsAnyToken(row.path, "/System/ /usr/libexec/ /Library/Apple/ /sbin/ /usr/sbin/", prefixOnly: true) {
            return false
        }
        let lowerName = row.name.lowercased()
        let scope = bindScope(for: row.localAddress)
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
            let appStem = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent.lowercased()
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

    static func bindScope(for address: String) -> String {
        switch address {
        case "127.0.0.1", "::1": return "localhost"
        case "", "*", "0.0.0.0", "::": return "*"
        default: return address
        }
    }

    func icon(for row: PortRow) -> ProcessIcon {
        iconCache.icon(name: row.name, path: row.path)
    }

    func select(_ row: PortRow) {
        copiedField = nil
        if selection == row.id { selection = nil; return }
        selection = row.id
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

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        guard !scrolling, hasDeferredRows else { return }
        let pending = deferredRows
        deferredRows = nil
        hasDeferredRows = false
        update(pending)
    }

    func update(_ rows: [PortRow]?) {
        if isScrolling && rows != nil {
            deferredRows = rows
            hasDeferredRows = true
            return
        }
        guard rows != snapshot else { return }
        snapshot = rows
        filter()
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

        init(_ term: Substring, username: String) {
            if term.hasPrefix("port:") {
                let spec = term.dropFirst(5)
                if let dash = spec.firstIndex(of: "-"),
                   let lo = Int(spec[..<dash]), let hi = Int(spec[spec.index(after: dash)...]), lo > 0, hi >= lo {
                    self = .port(lo...hi)
                } else if let p = Int(spec), p > 0 {
                    self = .port(p...p)
                } else {
                    self = .port(nil)
                }
            } else if term.hasPrefix("user:") {
                let user = term.dropFirst(5)
                self = .user(UInt32(user), currentUser: user == username)
            } else {
                let s = String(term)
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

    private func filter() {
        let filters = self.filters
        let terms = searchTerms
        var protection: [Int32: (start: UInt64, isProtected: Bool)] = [:]
        var matches: [PortRow] = []
        var listenerIndex: [DualStackKey: Int] = [:]
        for row in snapshot ?? [] {
            let isListener = row.state == "LISTEN" || row.state == "BOUND"
            let isConnected = row.state == "ESTABLISHED" || row.state == "CONNECTED"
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
            guard isListener && row.localPort > 0 else {
                matches.append(row)
                continue
            }
            let scope = Self.bindScope(for: row.localAddress)
            guard scope == "localhost" || scope == "*" else {
                matches.append(row)
                continue
            }
            let key = DualStackKey(pid: row.pid, start: row.start, localPort: row.localPort,
                                   transport: row.transport, state: row.state, scope: scope)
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
            matches.sort { Self.orderedBefore($0, $1, column: sortColumn, ascending: ascending) }
        }
        if let selection, !matches.contains(where: { $0.id == selection }) { self.selection = nil }
        if visibleRows != matches { visibleRows = matches }
        if visibleCount != matches.count { visibleCount = matches.count }
        if !matches.isEmpty {
            iconCache.prefetchAppIcons(for: matches.prefix(32).map(\.path))
        }
        if matches.isEmpty {
            let kind: EmptyStateKind
            if snapshot == nil {
                kind = .scanning
            } else if snapshot?.isEmpty == true {
                kind = .noPorts
            } else if filters.devOnly && filters.query.isEmpty {
                kind = .noDev
            } else {
                kind = .noMatch
            }
            if kind != emptyKind { emptyKind = kind }
        }
    }

    func close() {
        isPaused = false
        isScrolling = false
        deferredRows = nil
        hasDeferredRows = false
        processAction = ProcessActionState()
        selection = nil
        copiedField = nil
        directory = ""
        commandLine = ""
        processRSS = 0
        update(nil)
    }

    func tick() {
        guard processAction.waitingFor != nil else { return }
        var next = processAction
        let refresh = next.tick()
        if next != processAction { processAction = next }
        if refresh { onRescan?() }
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
            if lhs.name != rhs.name {
                let order = fastNameCompare(lhs.name, rhs.name)
                if order != .orderedSame {
                    return ascending ? order == .orderedAscending : order == .orderedDescending
                }
            }
        case .state:
            let lListen = lhs.state == "LISTEN" || lhs.state == "BOUND"
            let rListen = rhs.state == "LISTEN" || rhs.state == "BOUND"
            if lListen != rListen {
                return ascending ? lListen : rListen
            }
            if lhs.state != rhs.state {
                return ascending ? (lhs.state < rhs.state) : (lhs.state > rhs.state)
            }
            let lScope = bindScope(for: lhs.localAddress)
            let rScope = bindScope(for: rhs.localAddress)
            if lScope != rScope {
                return ascending ? (lScope < rScope) : (lScope > rScope)
            }
        case .transport:
            if lhs.transport != rhs.transport {
                return ascending ? (lhs.transport < rhs.transport) : (lhs.transport > rhs.transport)
            }
        case .port:
            if lhs.localPort != rhs.localPort {
                return ascending ? (lhs.localPort < rhs.localPort) : (lhs.localPort > rhs.localPort)
            }
        }
        if lhs.localPort != rhs.localPort { return lhs.localPort < rhs.localPort }
        if column != .name, lhs.name != rhs.name {
            let order = fastNameCompare(lhs.name, rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
        }
        if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
        if lhs.transport != rhs.transport { return lhs.transport < rhs.transport }
        if lhs.localAddress != rhs.localAddress { return lhs.localAddress < rhs.localAddress }
        return lhs.remotePort < rhs.remotePort
    }

}

struct PortsView: View {
    let model: PortsModel
    let processes: ProcessesModel
    let subPage: ActivitySubPage
    let onSelectSubPage: (ActivitySubPage) -> Void
    let onReleaseSubPage: (ActivitySubPage) -> Void
    @State private var hoveredSubPage: ActivitySubPage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let slide = PanelMotion.slide(direction: subPage == .processes ? 1 : -1, distance: 14, reduced: reduced)
        VStack(alignment: .leading, spacing: 8) {
            subPageSwitcher
                .padding(.horizontal, 10)
            ZStack(alignment: .topLeading) {
                if subPage == .processes {
                    ProcessesSubView(model: processes)
                        .id(ActivitySubPage.processes)
                        .transition(slide)
                        .onDisappear { onReleaseSubPage(.processes) }
                } else {
                    PortSubView(model: model)
                        .id(ActivitySubPage.ports)
                        .transition(slide)
                        .onDisappear { onReleaseSubPage(.ports) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .animation(PanelMotion.stage(reduced: reduced), value: subPage)
        }
        .padding(.vertical, 10)
    }

    @inline(never)
    private var subPageSwitcher: AnyView {
        let items = ActivitySubPage.allCases
        let selectedIndex = items.firstIndex(of: subPage) ?? 0
        let spacing: CGFloat = 2
        return AnyView(ZStack(alignment: .leading) {
            GeometryReader { geo in
                let slotWidth = max(1, (geo.size.width - spacing * CGFloat(items.count - 1)) / CGFloat(items.count))
                SegmentSurface(radius: 6.5, selected: true)
                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                    .frame(width: slotWidth, height: geo.size.height)
                    .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                    .animation(PanelMotion.tactile(reduced: reduced), value: selectedIndex)
            }

            HStack(spacing: spacing) {
                ForEach(items) { item in
                    let active = subPage == item
                    let isHovered = hoveredSubPage == item && !active
                    Button {
                        onSelectSubPage(item)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item == .ports ? "network" : "cpu")
                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                            Text(item.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.primary : (isHovered ? Color.primary.opacity(0.85) : Color.secondary))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(isHovered ? Color.primary.opacity(0.045) : Color.clear)
                        )
                        .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        hoveredSubPage = over ? item : (hoveredSubPage == item ? nil : hoveredSubPage)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(2)
        .background(SegmentSurface(radius: 8.5)))
    }

}
