import AppKit
import SwiftUI

enum ProcessIcon {
    case image(NSImage)
    case symbol(String, Color)
    case badge(String, Color, Bool) // text, tint, hexagon
}

@MainActor
final class ProcessIconCache {
    private var cache: [String: ProcessIcon] = [:]

    func clear() { cache.removeAll() }

    static func enclosingAppPath(for path: String) -> String? {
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

    func icon(name: String, path: String) -> ProcessIcon {
        let lowerName = name.lowercased()
        let appBundle = Self.enclosingAppPath(for: path)
        let cacheKey = appBundle ?? "cli:\(lowerName)"
        if let cached = cache[cacheKey] { return cached }
        if cache.count >= 80 { cache.removeAll(keepingCapacity: true) }

        let resolved: ProcessIcon
        if let appBundle = appBundle ?? Self.companionAppPath(for: lowerName) {
            resolved = .image(Self.rasterize(NSWorkspace.shared.icon(forFile: appBundle)))
        } else {
            resolved = Self.cliBadge(for: lowerName)
        }
        cache[cacheKey] = resolved
        return resolved
    }
}

struct ProcessIconView: View {
    let icon: ProcessIcon

    var body: some View {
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
    }
}

struct ProcessDetailLine: View {
    let title: String
    let value: String
    let copyKey: String?
    let copiedField: String?
    let onCopy: (String, String) -> Void

    var body: some View {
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

struct SearchFieldBar: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !text.isEmpty {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) { text = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("清空搜索"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .cardSurface(radius: 8.5, fill: Color(nsColor: .textBackgroundColor).opacity(0.85), stroke: Color.primary.opacity(0.11))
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

    var body: some View {
        HStack(spacing: 6) {
            if let countText {
                Text(countText)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            HStack(spacing: 0) {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) { isPaused.toggle() }
                } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isPaused ? Color.orange : (pauseHovered ? .primary : .secondary))
                        .frame(width: 24, height: 22)
                        .background(
                            isPaused
                                ? Color.orange.opacity(pauseHovered ? 0.22 : 0.14)
                                : (pauseHovered ? Color.primary.opacity(0.06) : Color.clear),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { pauseHovered = $0 }
                .help(isPaused ? L("恢复自动刷新") : L("暂停自动刷新"))

                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 0.75, height: 11)

                Button {
                    if !reduced {
                        withAnimation(.easeInOut(duration: 0.45)) { spin += 360 }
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
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { refreshHovered = $0 }
                .help(L("刷新"))
            }
            .padding(1.5)
            .background(SegmentSurface(radius: 7.5))
        }
    }
}

struct UserScopeFooter: View {
    let text: String
    var paused: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            Divider().opacity(0.45)
            HStack(spacing: 5) {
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
                }
            }
        }
    }
}

struct ProcessActionBanners: View {
    @Binding var state: ProcessActionState
    let detail: String
    let onRescan: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if state.isBusy || state.error != nil {
            banners
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var banners: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let row = state.confirmation {
                let color: Color = state.force ? .red : .orange
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: state.force ? "bolt.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(color)
                        Text("\(state.force ? L("强制结束 (SIGKILL)") : L("请求退出 (SIGTERM)")) \(row.name)")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text("PID \(row.pid) · " + detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Spacer()
                        Button(L("取消")) { state.confirmation = nil }
                            .buttonStyle(TickerButtonStyle())
                        Button(state.force ? L("强制结束") : L("确认结束"), role: .destructive) {
                            if state.confirm() { onRescan?() }
                        }
                        .buttonStyle(TickerButtonStyle(prominent: true, tint: color))
                    }
                }
                .padding(10)
                .cardSurface(radius: 9, fill: color.opacity(0.10), stroke: color.opacity(0.32))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let row = state.waitingFor {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在等待 %@（PID %d）退出…", row.name, Int(row.pid)))
                        .font(.caption)
                    Spacer()
                    Button(L("立即强制")) { state.requestForce() }
                        .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .transition(.opacity)
            }

            if let error = state.error {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(error).font(.caption).foregroundStyle(.red)
                    Spacer()
                    Button(action: { state.error = nil }) {
                        Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: state)
    }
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
    @Published private(set) var visibleRows: [PortRow] = []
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
    @Published private(set) var emptyKind: EmptyStateKind = .scanning
    var emptyMessage: String { emptyKind.message }
    @Published var directory = ""
    @Published var commandLine = ""
    @Published var processRSS: UInt64 = 0
    @Published var copiedField: String?
    @Published var processAction = ProcessActionState()
    @Published var isPaused = false { didSet { if isPaused != oldValue { onPausedChange?(isPaused) } } }

    private var snapshot: [PortRow]?
    private var excluded = Set<Int>()
    private var configured = false
    private(set) var defaults = Config.Ports()
    private let username = NSUserName().lowercased()
    private let uid = getuid()
    private let iconCache = ProcessIconCache()
    var onRescan: (() -> Void)?
    var onPausedChange: ((Bool) -> Void)?

    private static let systemPathPrefixes = [
        "/System/", "/usr/libexec/", "/Library/Apple/", "/sbin/", "/usr/sbin/"
    ]

    private static let devAppNames: Set<String> = [
        "docker", "orbstack", "postgres", "ollama", "mamp", "herd", "local", "devkinsta", "lm studio"
    ]

    private static let devProcessNames: Set<String> = [
        "node", "bun", "deno", "npm", "pnpm", "yarn", "vite", "next", "nuxt", "astro", "svelte",
        "esbuild", "webpack", "rspack", "rsbuild", "turbopack", "parcel", "tsx", "ts-node", "storybook",
        "python", "python3", "uvicorn", "gunicorn", "flask", "django", "fastapi", "streamlit", "gradio", "jupyter",
        "ruby", "rails", "puma", "sidekiq", "php", "php-fpm", "java", "gradle", "mvn",
        "go", "air", "cargo", "rustc", "dotnet", "beam.smp", "elixir", "mix",
        "swift", "hugo", "zola", "jekyll", "mkdocs",
        "caddy", "nginx", "traefik", "haproxy", "envoy", "mitmproxy", "mitmweb", "whistle",
        "postgres", "postmaster", "mysqld", "mariadbd", "redis-server", "valkey-server", "mongod",
        "memcached", "minio", "nats-server", "clickhouse", "etcd", "consul", "vault",
        "qdrant", "meilisearch", "milvus", "surreal", "pocketbase", "ollama", "llama-server", "vllm",
        "docker", "com.docker.backend", "orbstack", "colima", "limactl", "kubectl", "k3s", "kind",
        "cloudflared", "ngrok", "frpc", "frps", "vite-node", "wrangler", "workerd"
    ]

    private static let devPathHints = [
        "/nvm/", "/.nvm/", "/fnm/", "/.fnm/", "/volta/", "/.volta/", "/.bun/", "/.deno/",
        "/pyenv/", "/.pyenv/", "/.venv/", "/venv/", "/node_modules/", "/pnpm/",
        "/.cargo/", "/go/bin/", "/target/debug/", "/target/release/", "/.build/", "/var/folders/"
    ]

    private static let ephemeralPortStart = 49152

    /// Match dev services by process identity, dev-infrastructure app bundle, or standalone CLI listener.
    /// Excludes macOS ephemeral loopback RPC ports (49152..65535) for generic CLI/helper processes so
    /// internal IPC sockets do not spam the list while keeping all custom 1..49151 ports, wildcard (*)
    /// servers, gRPC 50051, and known dev runtimes on any port.
    private static func matchesDevService(_ row: PortRow, isListener: Bool) -> Bool {
        if systemPathPrefixes.contains(where: row.path.hasPrefix) {
            return false
        }
        let lowerName = row.name.lowercased()
        let scope = bindScope(for: row.localAddress)
        let isIntentionalPort = row.localPort > 0
            && (row.localPort < ephemeralPortStart || scope == "*" || row.localPort == 50051)
        if devProcessNames.contains(lowerName)
            || lowerName.hasPrefix("python3.")
            || lowerName.hasPrefix("node-")
            || (lowerName.hasPrefix("php") && lowerName.count <= 6)
            || lowerName.contains("next-server") {
            return row.localPort > 0
        }
        if let appPath = ProcessIconCache.enclosingAppPath(for: row.path) {
            let appStem = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent.lowercased()
            return devAppNames.contains(appStem) && isIntentionalPort
        }
        let lowerPath = row.path.lowercased()
        if devPathHints.contains(where: { lowerPath.contains($0) }) {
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
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        directory = ticker_process_cwd(row.pid, row.start, &buffer, buffer.count) == 0 && buffer[0] != 0
            ? String(cString: buffer) : ""
        var cmdBuf = [CChar](repeating: 0, count: 2048)
        var rss: UInt64 = 0
        if ticker_process_details(row.pid, row.start, &cmdBuf, cmdBuf.count, &rss) == 0 {
            commandLine = cmdBuf[0] != 0 ? String(cString: cmdBuf) : ""
            processRSS = rss
        } else {
            commandLine = ""
            processRSS = 0
        }
    }

    func openInBrowser(_ port: Int) {
        guard port > 0 else { return }
        let scheme = (port == 443 || port == 8443) ? "https" : "http"
        if let url = URL(string: "\(scheme)://localhost:\(port)") {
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
        case port(ClosedRange<Int>?), user(UInt32?, currentUser: Bool), text(String)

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
            } else { self = .text(String(term)) }
        }

        func matches(_ row: PortRow, uid: UInt32) -> Bool {
            switch self {
            case .port(let range):
                guard let range else { return false }
                return range.contains(row.localPort) || (row.remotePort > 0 && range.contains(row.remotePort))
            case .user(let id, let currentUser):
                return row.uid == id || (currentUser && row.uid == uid)
            case .text(let text):
                return row.name == text || row.name.localizedCaseInsensitiveContains(text)
                    || row.path.localizedCaseInsensitiveContains(text)
                    || String(row.pid) == text || String(row.localPort) == text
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
        let terms = filters.query.lowercased().split(whereSeparator: \.isWhitespace).map { SearchTerm($0, username: username) }
        var protection: [Int32: (start: UInt64, isProtected: Bool)] = [:]
        var matches = (snapshot ?? []).filter { row in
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
        // Collapse duplicate dual-stack IPv4+IPv6 listener rows (e.g. 127.0.0.1 + ::1 or 0.0.0.0 + ::),
        // keeping the IPv4 entry for cleaner scanning.
        var deduped: [PortRow] = []
        deduped.reserveCapacity(matches.count)
        var listenerIndex: [DualStackKey: Int] = [:]
        for row in matches {
            let isListener = row.state == "LISTEN" || row.state == "BOUND"
            guard isListener && row.localPort > 0 else {
                deduped.append(row)
                continue
            }
            let scope = Self.bindScope(for: row.localAddress)
            guard scope == "localhost" || scope == "*" else {
                deduped.append(row)
                continue
            }
            let key = DualStackKey(pid: row.pid, start: row.start, localPort: row.localPort,
                                   transport: row.transport, state: row.state, scope: scope)
            if let existingIdx = listenerIndex[key] {
                // Prefer IPv4 over IPv6 when collapsing identical dual-stack listeners.
                if deduped[existingIdx].localAddress.contains(":") && !row.localAddress.contains(":") {
                    deduped[existingIdx] = row
                }
            } else {
                listenerIndex[key] = deduped.count
                deduped.append(row)
            }
        }
        matches = deduped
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
        isPaused = false
        processAction = ProcessActionState()
        selection = nil
        copiedField = nil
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

    func requestEnd(_ row: PortRow) {
        if processAction.request(.init(pid: row.pid, start: row.start, name: row.name), config: defaults) { onRescan?() }
    }

}

struct PortsView: View {
    let model: PortsModel
    let processes: ProcessesModel
    let subPage: ActivitySubPage
    let onSelectSubPage: (ActivitySubPage) -> Void
    @Namespace private var subPageNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            subPageSwitcher
                .padding(.horizontal, 10)
            if subPage == .processes {
                ProcessesSubView(model: processes)
            } else {
                PortSubView(model: model)
            }
        }
        .padding(.vertical, 10)
    }

    private var subPageSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(ActivitySubPage.allCases) { item in
                let active = subPage == item
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        onSelectSubPage(item)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item == .ports ? "network" : "cpu")
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background {
                        if active {
                            SegmentSurface(radius: 6.5, selected: true)
                                .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                .matchedGeometryEffect(id: "activity-subpage-pill", in: subPageNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(SegmentSurface(radius: 8.5))
    }

}

private struct PortSubView: View {
    @ObservedObject var model: PortsModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SearchFieldBar(placeholder: L("搜索进程、PID 或 port:3000"), text: $model.filters.query)
                filterToolbar
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            portList
            ProcessActionBanners(state: $model.processAction, detail: L("该进程的全部网络连接将被关闭。"), onRescan: model.onRescan)
            UserScopeFooter(text: L("仅显示当前用户 %@ 的端口", NSUserName()), paused: model.isPaused)
                .padding(.horizontal, 10)
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: model.processAction)
    }

    private var filterToolbar: some View {
        HStack(spacing: 3) {
            FilterChipButton(title: L("监听"), icon: "antenna.radiowaves.left.and.right", active: model.filters.listening, compact: true) {
                model.filters.listening.toggle()
            }
            FilterChipButton(title: L("连接"), icon: "link", active: model.filters.established, compact: true) {
                model.filters.established.toggle()
            }
            FilterChipButton(title: L("开发"), icon: "hammer", active: model.filters.devOnly, compact: true) {
                model.filters.devOnly.toggle()
            }
            Capsule()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 12)
                .padding(.horizontal, 1)
            FilterChipButton(title: "TCP", active: model.filters.transport == .tcp, compact: true) {
                model.filters.transport = model.filters.transport == .tcp ? .all : .tcp
            }
            FilterChipButton(title: "UDP", active: model.filters.transport == .udp, compact: true) {
                model.filters.transport = model.filters.transport == .udp ? .all : .udp
            }
            Spacer(minLength: 2)
            ActivityToolbarTrailing(countText: "\(model.visibleRows.count)", isPaused: $model.isPaused) {
                model.onRescan?()
            }
        }
    }

    private var portList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                portListBody
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
            .animation(PanelMotion.reorder(reduced: reduced), value: model.filters)
        }
    }

    private var portListBody: AnyView {
        if model.visibleRows.isEmpty {
            let hasFilter = model.filters != .all
            return AnyView(EmptyStateView(
                icon: model.filters.devOnly ? "hammer" : (model.filters.query.isEmpty ? "network.slash" : "magnifyingglass"),
                title: model.emptyMessage,
                detail: model.filters.devOnly ? L("自动识别开发服务与自定义监听，过滤系统及临时回环端口") : (model.filters.query.isEmpty ? L("可切换筛选或检查排除端口") : L("支持进程名、路径、PID 或 port:3000 / port:10000-20000")),
                actionTitle: hasFilter ? L("显示全部") : nil,
                action: hasFilter ? { model.filters = .all } : nil
            ))
        }
        return AnyView(ForEach(model.visibleRows) { row in
            PortRowCard(
                row: row,
                icon: model.icon(for: row),
                expanded: model.selection == row.id,
                directory: model.directory,
                commandLine: model.commandLine,
                processRSS: model.processRSS,
                copiedField: model.copiedField,
                busy: model.processAction.isBusy,
                onToggle: {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        model.select(row)
                    }
                },
                onCopy: { text, field in model.copy(text, field: field) },
                onOpenBrowser: { model.openInBrowser(row.localPort) },
                onReveal: { model.revealInFinder(row.path) },
                onEnd: {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { model.requestEnd(row) }
                }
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
        })
    }
}

private struct PortRowCard: View {
    let row: PortRow
    let icon: ProcessIcon
    let expanded: Bool
    let directory: String
    let commandLine: String
    let processRSS: UInt64
    let copiedField: String?
    let busy: Bool
    let onToggle: () -> Void
    let onCopy: (String, String) -> Void
    let onOpenBrowser: () -> Void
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
                    ProcessIconView(icon: icon)

                    let isListener = row.state == "LISTEN" || row.state == "BOUND"
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(row.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isListener ? Color.green : Color.blue)
                                .frame(width: 5, height: 5)
                            let scopeSuffix = isListener ? " · " + PortsModel.bindScope(for: row.localAddress) : ""
                            Text("PID " + String(row.pid) + " · " + row.state + scopeSuffix)
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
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
                        if processRSS > 0 {
                            detailLine(L("内存占用"), value: MetricFormat.display("mem.used", Double(processRSS)), copyKey: nil)
                        }
                        if !commandLine.isEmpty {
                            detailLine(L("启动命令"), value: commandLine, copyKey: "cmd")
                        }
                        detailLine(L("工作目录"), value: directory.isEmpty ? L("无法读取") : directory, copyKey: directory.isEmpty ? nil : "cwd")
                        detailLine(L("可执行文件"), value: row.path.isEmpty ? L("无法读取") : row.path, copyKey: row.path.isEmpty ? nil : "path")

                        HStack(spacing: 6) {
                            if row.state == "LISTEN" && row.transport.hasPrefix("TCP") && row.localPort > 0 {
                                ActionButton(title: L("打开网页"), icon: "safari", action: onOpenBrowser)
                                    .help("http://localhost:\(row.localPort)")
                            }
                            if !row.path.isEmpty {
                                ActionButton(title: L("在访达中显示"), icon: "folder", action: onReveal)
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
                                ActionButton(title: L("结束进程…"), icon: "xmark.circle", destructive: true, action: onEnd)
                                    .tint(.red)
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
        .cardSurface(
            radius: 9,
            fill: expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.88) : (hovered ? Color(nsColor: .controlBackgroundColor).opacity(0.75) : Color(nsColor: .controlBackgroundColor).opacity(0.58)),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.13 : 0.08)
        )
        .onHover { hovered = $0 }
    }

    private func detailLine(_ title: String, value: String, copyKey: String?) -> some View {
        ProcessDetailLine(title: title, value: value, copyKey: copyKey, copiedField: copiedField, onCopy: onCopy)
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
