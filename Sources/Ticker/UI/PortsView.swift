import AppKit
import SwiftUI

enum ProcessIcon {
    case image(NSImage)
    case symbol(String, Color)
    case badge(String, Color, Bool) // text, tint, hexagon
}

enum TransportFilter: String {
    case all, tcp, udp

    init(config: String) {
        self = TransportFilter(rawValue: config.lowercased()) ?? .all
    }
}

@MainActor
final class PortsModel: ObservableObject {
    struct Filters: Equatable {
        static let all = Filters(established: true)

        var query = ""
        var listening = true
        var established = false
        var devOnly = false
        var transport: TransportFilter = .all
    }

    @Published var filters = Filters() {
        didSet { if filters != oldValue { filter() } }
    }
    @Published var selection: PortRow.ID?
    @Published var waitingFor: PortRow?
    @Published private(set) var visibleRows: [PortRow] = []
    enum EmptyStateKind: Equatable {
        case scanning, noPorts, noDev, noMatch
        var message: String {
            switch self {
            case .scanning: return L("正在扫描端口…")
            case .noPorts: return L("当前用户没有可见端口")
            case .noDev: return L("未发现运行中的开发服务")
            case .noMatch: return L("没有符合筛选条件的端口")
            }
        }
    }
    @Published private(set) var emptyKind: EmptyStateKind = .scanning
    var emptyMessage: String { emptyKind.message }
    @Published var confirmation: PortRow?
    @Published var force = false
    @Published var error: String?
    @Published var directory = ""
    @Published var copiedField: String?

    private var snapshot: [PortRow]?
    private var excluded = Set<Int>()
    private var configured = false
    private(set) var defaults = Config.Ports()
    private let username = NSUserName().lowercased()
    private let uid = getuid()
    private var deadline: TimeInterval = 0
    private var iconCache: [String: ProcessIcon] = [:]
    var onRescan: (() -> Void)?

    private static let devProcessNames: Set<String> = [
        "node", "bun", "deno", "npm", "pnpm", "yarn", "vite", "next", "nuxt", "esbuild",
        "webpack", "turbopack", "tsx", "ts-node", "python", "python3", "uvicorn", "gunicorn",
        "flask", "django", "ruby", "rails", "puma", "php", "php-fpm", "java", "gradle",
        "mvn", "go", "air", "cargo", "rustc", "dotnet", "beam.smp", "elixir", "mix",
        "swift", "hugo", "jekyll", "caddy", "nginx", "storybook",
        "postgres", "postmaster", "mysqld", "mariadbd", "redis-server", "mongod",
        "memcached", "minio", "nats-server", "clickhouse", "etcd",
        "docker", "com.docker.backend", "orbstack", "colima", "limactl", "kubectl",
        "cloudflared", "ngrok", "vite-node", "wrangler", "workerd"
    ]

    private static let devPathHints = [
        "/nvm/", "/.nvm/", "/fnm/", "/.fnm/", "/volta/", "/.volta/", "/.bun/", "/.deno/",
        "/pyenv/", "/.pyenv/", "/.venv/", "/venv/", "/node_modules/", "/pnpm/",
        "/.cargo/", "/go/bin/", "/target/debug/", "/target/release/"
    ]

    private static let devPortRanges: [ClosedRange<Int>] = [
        3000...3099, 5170...5199, 5432...5433, 6379...6379,
        8000...8099, 8800...8899, 9000...9099, 9229...9229, 27017...27017
    ]

    private static func matchesDevService(_ row: PortRow, isListener: Bool) -> Bool {
        if row.path.hasPrefix("/System/") || row.path.hasPrefix("/usr/libexec/") || row.path.hasPrefix("/Library/Apple/") {
            return false
        }
        let lowerName = row.name.lowercased()
        if devProcessNames.contains(lowerName)
            || lowerName.hasPrefix("python3.")
            || lowerName.hasPrefix("node-")
            || (lowerName.hasPrefix("php") && lowerName.count <= 6) {
            return true
        }
        let lowerPath = row.path.lowercased()
        if devPathHints.contains(where: { lowerPath.contains($0) }) { return true }
        // Only apply port-range matching to standalone CLI binaries (never desktop .app bundles like QQ/ControlCenter).
        if isListener && devPortRanges.contains(where: { $0.contains(row.localPort) }) && enclosingAppPath(for: row.path) == nil {
            return true
        }
        return false
    }

    private static func enclosingAppPath(for path: String) -> String? {
        if let range = path.range(of: ".app/") { return String(path[..<range.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    private static func companionAppPath(for lowerName: String) -> String? {
        let candidates: [String]
        if lowerName.contains("orb") {
            candidates = ["/Applications/OrbStack.app"]
        } else if lowerName.contains("docker") {
            candidates = ["/Applications/Docker.app", "/Applications/OrbStack.app"]
        } else if lowerName == "postgres" || lowerName == "postmaster" {
            candidates = ["/Applications/Postgres.app"]
        } else {
            return nil
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func cliBadge(for lowerName: String) -> ProcessIcon {
        switch lowerName {
        case "node", "npm", "pnpm", "yarn", "vite", "vite-node", "next", "nuxt", "esbuild", "webpack", "turbopack", "storybook", "wrangler", "workerd":
            return .badge("JS", Color(red: 0.22, green: 0.62, blue: 0.27), true)
        case "bun":
            return .badge("Bn", Color(red: 0.88, green: 0.56, blue: 0.22), false)
        case "deno", "tsx", "ts-node":
            return .badge("TS", Color(red: 0.19, green: 0.47, blue: 0.78), false)
        case "python", "python3", "uvicorn", "gunicorn", "flask", "django":
            return .badge("Py", Color(red: 0.22, green: 0.47, blue: 0.68), false)
        case "go", "air":
            return .badge("Go", Color(red: 0.0, green: 0.68, blue: 0.85), false)
        case "cargo", "rustc":
            return .badge("Rs", Color(red: 0.81, green: 0.26, blue: 0.17), false)
        case "ruby", "rails", "puma":
            return .badge("Rb", Color(red: 0.80, green: 0.20, blue: 0.18), false)
        case "php", "php-fpm":
            return .badge("Ph", Color(red: 0.47, green: 0.48, blue: 0.71), false)
        case "java", "gradle", "mvn":
            return .badge("Jv", Color(red: 0.90, green: 0.44, blue: 0.0), false)
        case "swift":
            return .symbol("swift", .orange)
        default:
            if lowerName.hasPrefix("python3.") {
                return .badge("Py", Color(red: 0.22, green: 0.47, blue: 0.68), false)
            }
            if lowerName.hasPrefix("node-") {
                return .badge("JS", Color(red: 0.22, green: 0.62, blue: 0.27), true)
            }
            if lowerName.contains("redis") || lowerName.contains("mongo") || lowerName.contains("sql")
                || lowerName.contains("postgres") || lowerName.contains("maria") || lowerName.contains("memcache")
                || lowerName.contains("etcd") || lowerName.contains("clickhouse") {
                return .symbol("cylinder.split.1x2.fill", .teal)
            }
            if lowerName.contains("nginx") || lowerName.contains("caddy") || lowerName.contains("cloudflared") || lowerName.contains("ngrok") {
                return .symbol("globe", .cyan)
            }
            if lowerName == "ssh" || lowerName == "sshd" {
                return .symbol("lock.shield.fill", .orange)
            }
            if lowerName.contains("docker") || lowerName.contains("orb") || lowerName.contains("colima") || lowerName.contains("kubectl") {
                return .symbol("shippingbox.fill", .blue)
            }
            return .symbol("terminal.fill", .secondary)
        }
    }

    private static func rasterize(_ source: NSImage) -> NSImage {
        autoreleasepool {
            let pixels = 36
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixels,
                pixelsHigh: pixels,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                source.size = NSSize(width: 18, height: 18)
                return source
            }
            rep.size = NSSize(width: 18, height: 18)
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                source.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18), from: .zero, operation: .copy, fraction: 1)
            }
            NSGraphicsContext.restoreGraphicsState()
            let small = NSImage(size: NSSize(width: 18, height: 18))
            small.addRepresentation(rep)
            return small
        }
    }

    func icon(for row: PortRow) -> ProcessIcon {
        let lowerName = row.name.lowercased()
        let appBundle = Self.enclosingAppPath(for: row.path)
        let cacheKey = appBundle ?? "cli:\(lowerName)"
        if let cached = iconCache[cacheKey] { return cached }
        if iconCache.count >= 64 { iconCache.removeAll(keepingCapacity: true) }

        let resolved: ProcessIcon
        if let appBundle = appBundle ?? Self.companionAppPath(for: lowerName) {
            resolved = .image(Self.rasterize(NSWorkspace.shared.icon(forFile: appBundle)))
        } else {
            resolved = Self.cliBadge(for: lowerName)
        }
        iconCache[cacheKey] = resolved
        return resolved
    }

    func select(_ row: PortRow) {
        copiedField = nil
        if selection == row.id { selection = nil; return }
        selection = row.id
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        directory = ticker_process_cwd(row.pid, row.start, &buffer, buffer.count) == 0 && buffer[0] != 0
            ? String(cString: buffer) : ""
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

    func update(_ rows: [PortRow]?) {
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
        case port(Int?), user(UInt32?, currentUser: Bool), text(String)

        init(_ term: Substring, username: String) {
            if term.hasPrefix("port:") { self = .port(Int(term.dropFirst(5))) }
            else if term.hasPrefix("user:") {
                let user = term.dropFirst(5)
                self = .user(UInt32(user), currentUser: user == username)
            } else { self = .text(String(term)) }
        }

        func matches(_ row: PortRow, uid: UInt32) -> Bool {
            switch self {
            case .port(let port):
                guard let port, port > 0 else { return false }
                return port == row.localPort || port == row.remotePort
            case .user(let id, let currentUser):
                return row.uid == id || (currentUser && row.uid == uid)
            case .text(let text):
                return row.name == text || row.name.localizedCaseInsensitiveContains(text)
                    || String(row.pid) == text || String(row.localPort) == text
            }
        }
    }

    private func filter() {
        let filters = self.filters
        let terms = filters.query.lowercased().split(whereSeparator: \.isWhitespace).map { SearchTerm($0, username: username) }
        var protection: [Int32: (start: UInt64, isProtected: Bool)] = [:]
        let matches = (snapshot ?? []).filter { row in
            let isListener = row.state == "LISTEN" || row.state == "BOUND"
            let isConnected = row.state == "ESTABLISHED" || row.state == "CONNECTED"
            guard (filters.listening && isListener) || (filters.established && isConnected),
                  !excluded.contains(row.localPort) else { return false }
            switch filters.transport {
            case .all: break
            case .tcp: guard row.transport.hasPrefix("TCP") else { return false }
            case .udp: guard row.transport.hasPrefix("UDP") else { return false }
            }
            guard terms.allSatisfy({ $0.matches(row, uid: uid) }) else { return false }
            guard filters.devOnly else { return true }
            guard Self.matchesDevService(row, isListener: isListener) else { return false }
            // Connections share a process identity. This result is only used for this filter pass.
            if let cached = protection[row.pid], cached.start == row.start { return !cached.isProtected }
            let protected = Killer.isProtected(pid: row.pid, start: row.start)
            protection[row.pid] = (row.start, protected)
            return !protected
        }
        if let selection, !matches.contains(where: { $0.id == selection }) { self.selection = nil }
        if visibleRows != matches { visibleRows = matches }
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
        waitingFor = nil
        confirmation = nil
        error = nil
        selection = nil
        copiedField = nil
        iconCache.removeAll()
        update(nil)
    }

    func tick() {
        guard let row = waitingFor else { return }
        if !Killer.isAlive(pid: row.pid, start: row.start) {
            waitingFor = nil
            onRescan?()
        } else if ProcessInfo.processInfo.systemUptime >= deadline {
            waitingFor = nil
            force = true
            confirmation = row
        }
    }

    func requestEnd(_ row: PortRow, force immediateForce: Bool = false) {
        error = nil
        force = immediateForce || !defaults.gracefulFirst
        if force || defaults.confirmBeforeKill { confirmation = row }
        else { send(row) }
    }

    func send(_ row: PortRow) {
        confirmation = nil
        do {
            try Killer.signal(pid: row.pid, start: row.start, force: force)
            if !force {
                deadline = ProcessInfo.processInfo.systemUptime + 3
                waitingFor = row
            } else {
                waitingFor = nil
            }
        } catch { self.error = error.localizedDescription }
        onRescan?()
    }
}

struct PortsView: View {
    @ObservedObject var model: PortsModel
    @State private var refreshSpin = 0.0
    @State private var refreshHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            searchBar
            filterToolbar
            portList
            actionBanners
            footerBar
        }
        .padding(10)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(L("搜索进程、PID 或 port:3000"), text: $model.filters.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !model.filters.query.isEmpty {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        model.filters.query = ""
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("清空搜索"))
                .transition(.opacity.combined(with: reduced ? .identity : .scale(scale: 0.85)))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: model.filters.query.isEmpty)
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75))
    }

    private var filterToolbar: some View {
        HStack(spacing: 4) {
            FilterChipButton(title: L("监听"), icon: "antenna.radiowaves.left.and.right", active: model.filters.listening) {
                model.filters.listening.toggle()
            }
            FilterChipButton(title: L("连接"), icon: "link", active: model.filters.established) {
                model.filters.established.toggle()
            }
            FilterChipButton(title: L("开发"), icon: "hammer", active: model.filters.devOnly) {
                model.filters.devOnly.toggle()
            }
            Capsule()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 12)
                .padding(.horizontal, 2)
            FilterChipButton(title: "TCP", active: model.filters.transport == .tcp) {
                model.filters.transport = model.filters.transport == .tcp ? .all : .tcp
            }
            FilterChipButton(title: "UDP", active: model.filters.transport == .udp) {
                model.filters.transport = model.filters.transport == .udp ? .all : .udp
            }
            Spacer(minLength: 2)
            StatusPill(text: "\(model.visibleRows.count)", color: .secondary)
            Button {
                withAnimation(PanelMotion.smooth(reduced: reduced)) { refreshSpin += 360 }
                model.onRescan?()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(refreshHovered ? .primary : .secondary)
                    .rotationEffect(.degrees(reduced ? 0 : refreshSpin))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(refreshHovered ? 0.1 : 0.05), in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .onHover { refreshHovered = $0 }
            .help(L("刷新"))
        }
    }

    private var portList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                if model.visibleRows.isEmpty {
                    let hasFilter = model.filters != .all
                    EmptyStateView(
                        icon: model.filters.devOnly ? "hammer" : (model.filters.query.isEmpty ? "network.slash" : "magnifyingglass"),
                        title: model.emptyMessage,
                        detail: model.filters.devOnly ? L("匹配 Node、Python、Go、数据库及本地开发服务") : (model.filters.query.isEmpty ? L("可切换筛选或检查排除端口") : L("支持进程名、PID 或 port:3000")),
                        actionTitle: hasFilter ? L("显示全部") : nil,
                        action: hasFilter ? { model.filters = .all } : nil
                    )
                } else {
                    ForEach(model.visibleRows) { row in
                        PortRowCard(
                            row: row,
                            icon: model.icon(for: row),
                            expanded: model.selection == row.id,
                            directory: model.directory,
                            copiedField: model.copiedField,
                            busy: model.waitingFor != nil || model.confirmation != nil,
                            onToggle: {
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    model.select(row)
                                }
                            },
                            onCopy: { text, field in model.copy(text, field: field) },
                            onReveal: { model.revealInFinder(row.path) },
                            onEnd: { model.requestEnd(row) }
                        )
                        .zIndex(model.selection == row.id ? 2 : 0)
                        .transition(
                            reduced
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.05)),
                                    removal: .opacity.animation(.easeOut(duration: 0.07))
                                )
                        )
                    }
                }
            }
            .padding(.vertical, 2)
            .animation(PanelMotion.reorder(reduced: reduced), value: model.filters)
        }
    }

    @ViewBuilder
    private var actionBanners: some View {
        if let row = model.confirmation {
            let color: Color = model.force ? .red : .orange
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: model.force ? "bolt.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(color)
                    Text("\(model.force ? L("强制结束 (SIGKILL)") : L("请求退出 (SIGTERM)")) \(row.name)")
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(L("PID %d · 该进程的全部网络连接将被关闭。", Int(row.pid)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { model.confirmation = nil }
                    }
                    .controlSize(.small)
                    Button(model.force ? L("强制结束") : L("确认结束"), role: .destructive) {
                        model.send(row)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(color)
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(color.opacity(0.32), lineWidth: 0.75))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }

        if let row = model.waitingFor {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("正在等待 %@（PID %d）退出…", row.name, Int(row.pid)))
                    .font(.caption)
                Spacer()
                Button(L("立即强制")) { model.requestEnd(row, force: true) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.red)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .transition(.opacity)
        }

        if let error = model.error {
            HStack(spacing: 6) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(error).font(.caption).foregroundStyle(.red)
                Spacer()
                Button { model.error = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var footerBar: some View {
        VStack(spacing: 6) {
            Divider().opacity(0.45)
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Text(L("仅显示当前用户 %@ 的端口", NSUserName()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}

private struct PortRowCard: View {
    let row: PortRow
    let icon: ProcessIcon
    let expanded: Bool
    let directory: String
    let copiedField: String?
    let busy: Bool
    let onToggle: () -> Void
    let onCopy: (String, String) -> Void
    let onReveal: () -> Void
    let onEnd: () -> Void

    @State private var hovered = false

    private var transportColor: Color {
        row.transport.hasPrefix("UDP") ? .purple : .blue
    }

    private var isProtected: Bool {
        Killer.isProtected(pid: row.pid, start: row.start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    switch icon {
                    case .image(let image):
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: 18, height: 18)
                    case .symbol(let name, let tint):
                        Image(systemName: name)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(tint)
                            .frame(width: 18, height: 18)
                            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    case .badge(let label, let tint, let hexagon):
                        ZStack {
                            if hexagon {
                                HexagonShape()
                                    .fill(tint.opacity(0.18))
                                    .overlay(HexagonShape().stroke(tint.opacity(0.65), lineWidth: 0.9))
                            } else {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(tint.opacity(0.16))
                                    .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 0.75))
                            }
                            Text(label)
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundStyle(tint)
                        }
                        .frame(width: 18, height: 18)
                    }

                    let isListener = row.state == "LISTEN" || row.state == "BOUND"
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(row.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isListener ? Color.green : Color.blue)
                                .frame(width: 5, height: 5)
                            Text("PID " + String(row.pid) + " · " + row.state)
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 6)

                    StatusPill(text: row.transport, color: transportColor)
                    Text(":" + String(row.localPort))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .frame(minWidth: 50, alignment: .trailing)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(hovered ? .secondary : .tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            StagedDisclosure(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().opacity(0.5).padding(.horizontal, 9)
                    VStack(alignment: .leading, spacing: 6) {
                        detailLine(L("本地端点"), value: row.localEndpoint, copyKey: "local")
                        if row.remotePort != 0 {
                            detailLine(L("远程端点"), value: row.remoteEndpoint, copyKey: "remote")
                        }
                        detailLine(L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory, copyKey: directory.isEmpty ? nil : "cwd")
                        detailLine(L("可执行文件"), value: row.path.isEmpty ? L("无法读取") : row.path, copyKey: row.path.isEmpty ? nil : "path")

                        HStack(spacing: 6) {
                            if !row.path.isEmpty {
                                Button {
                                    onReveal()
                                } label: {
                                    Label(L("在访达中显示"), systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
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
                                Button(role: .destructive, action: onEnd) {
                                    Label(L("结束进程…"), systemImage: "xmark.circle")
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.small)
                                .disabled(busy)
                            }
                        }
                        .padding(.top, 2)
                    }
                    .padding(9)
                    .background(Color.primary.opacity(0.025))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.88) : (hovered ? Color(nsColor: .controlBackgroundColor).opacity(0.75) : Color(nsColor: .controlBackgroundColor).opacity(0.58)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.13 : 0.08), lineWidth: 0.75)
        )
        .onHover { hovered = $0 }
    }

    private func detailLine(_ title: String, value: String, copyKey: String?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: L10n.resolved == .en ? 68 : 58, alignment: .leading)
            Text(value)
                .font(.system(size: 11).monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let copyKey {
                Button {
                    onCopy(value, copyKey)
                } label: {
                    Image(systemName: copiedField == copyKey ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(copiedField == copyKey ? .green : .secondary)
                }
                .buttonStyle(.plain)
                .help(copiedField == copyKey ? L("已复制") : L("复制%@", title))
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
