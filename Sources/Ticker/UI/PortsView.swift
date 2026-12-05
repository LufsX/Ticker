import AppKit
import SwiftUI

enum ProcessIcon {
    case image(NSImage)
    case symbol(String, Color)
    case badge(String, Color, Bool) // text, tint, hexagon
}

@MainActor
final class ProcessIconCache {
    static let shared = ProcessIconCache()
    static let currentUserName = NSUserName()
    private static let maxAppIcons = 96
    private var appIcons: [String: NSImage] = [:]
    private var appIconOrder: [String] = []
    private var companionCache: [String: String] = [:]
    private var cliCache: [String: ProcessIcon] = [:]
    private var symbolImages: [String: NSImage] = [:]

    func clear() {
        appIcons.removeAll()
        appIconOrder.removeAll()
        companionCache.removeAll()
        cliCache.removeAll()
        symbolImages.removeAll()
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

    static func enclosingAppPath(for path: String) -> String? {
        if let range = path.range(of: ".app/") { return String(path[..<range.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    private func companionAppPath(for lowerName: String) -> String? {
        if let cached = companionCache[lowerName] { return cached.isEmpty ? nil : cached }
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
        let found = candidates.first { FileManager.default.fileExists(atPath: $0) }
        companionCache[lowerName] = found ?? ""
        return found
    }

    private static func badge(_ tag: String, _ rgb: UInt32, _ hex: Bool = false) -> ProcessIcon {
        .badge(tag, Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, opacity: 1), hex)
    }

    private static func cliBadge(for lowerName: String) -> ProcessIcon {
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
        if let appBundle = Self.enclosingAppPath(for: path) {
            return .image(cachedAppIcon(for: appBundle))
        }
        let lowerName = name.lowercased()
        if let cached = cliCache[lowerName] { return cached }
        if let companion = companionAppPath(for: lowerName) {
            let resolved = ProcessIcon.image(cachedAppIcon(for: companion))
            if cliCache.count >= 512 { cliCache.removeAll(keepingCapacity: true) }
            cliCache[lowerName] = resolved
            return resolved
        }
        let badge = Self.cliBadge(for: lowerName)
        if cliCache.count >= 512 { cliCache.removeAll(keepingCapacity: true) }
        cliCache[lowerName] = badge
        return badge
    }

    private func cachedAppIcon(for appBundle: String) -> NSImage {
        if let cached = appIcons[appBundle] { return cached }
        if appIcons.count >= Self.maxAppIcons {
            let dropCount = max(1, appIconOrder.count / 4)
            for key in appIconOrder.prefix(dropCount) { appIcons.removeValue(forKey: key) }
            appIconOrder.removeFirst(min(dropCount, appIconOrder.count))
        }
        // Drain full-resolution IconServices representations immediately after downscaling to 36x36.
        let image: NSImage = autoreleasepool {
            Self.rasterize(NSWorkspace.shared.icon(forFile: appBundle))
        }
        appIcons[appBundle] = image
        appIconOrder.append(appBundle)
        return image
    }
}

@inline(never)
func processIconView(_ icon: ProcessIcon) -> AnyView {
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
        return AnyView(ZStack {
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
        .frame(width: 18, height: 18))
    }
}

@inline(never)
func processDetailLine(title: String, value: String, copyKey: String?, copiedField: String?,
                       reduced: Bool, onCopy: @escaping (String, String) -> Void) -> some View {
    let copied = copyKey != nil && copiedField == copyKey
    return HStack(alignment: .top, spacing: 6) {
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

@inline(never)
func searchFieldBar(placeholder: String, text: Binding<String>, reduced: Bool) -> some View {
    HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
        if !text.wrappedValue.isEmpty {
            Button {
                withAnimation(PanelMotion.quick(reduced: reduced)) { text.wrappedValue = "" }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .transition(reduced ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            .help(L("清空搜索"))
        }
    }
    .animation(PanelMotion.quick(reduced: reduced), value: text.wrappedValue.isEmpty)
    .padding(.horizontal, 9)
    .padding(.vertical, 6.5)
    .cardSurface(radius: 8.5, fill: Color(nsColor: .textBackgroundColor).opacity(0.85), stroke: Color.primary.opacity(0.11))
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
                        .animation(PanelMotion.quick(reduced: reduced), value: refreshHovered)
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

@inline(never)
func userScopeFooter(text: String, paused: Bool = false, reduced: Bool) -> some View {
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
                    .transition(reduced ? .opacity : .scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: paused)
    }
    .padding(.horizontal, 10)
}

@inline(never)
func processActionBanners(state: Binding<ProcessActionState>, detail: String,
                          reduced: Bool, onRescan: (() -> Void)?) -> AnyView {
    let cur = state.wrappedValue
    guard cur.isBusy || cur.error != nil else { return AnyView(EmptyView()) }
    return AnyView(
        VStack(alignment: .leading, spacing: 6) {
            if let row = cur.confirmation {
                let color: Color = cur.force ? .red : .orange
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: cur.force ? "bolt.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(color)
                        Text("\(cur.force ? L("强制结束 (SIGKILL)") : L("请求退出 (SIGTERM)")) \(row.name)")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text("PID \(row.pid) · " + detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Spacer()
                        Button(L("取消")) { state.wrappedValue.confirmation = nil }
                            .buttonStyle(TickerButtonStyle())
                        Button(cur.force ? L("强制结束") : L("确认结束"), role: .destructive) {
                            if state.wrappedValue.confirm() { onRescan?() }
                        }
                        .buttonStyle(TickerButtonStyle(prominent: true, tint: color))
                    }
                }
                .padding(10)
                .cardSurface(radius: 9, fill: color.opacity(0.10), stroke: color.opacity(0.32))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let row = cur.waitingFor {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在等待 %@（PID %d）退出…", row.name, Int(row.pid)))
                        .font(.caption)
                    Spacer()
                    Button(L("立即强制")) { state.wrappedValue.requestForce() }
                        .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .transition(.opacity)
            }

            if let error = cur.error {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(error).font(.caption).foregroundStyle(.red)
                    Spacer()
                    Button(action: { state.wrappedValue.error = nil }) {
                        Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: cur)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    )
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
    private let username = ProcessIconCache.currentUserName.lowercased()
    private let uid = getuid()
    private let iconCache = ProcessIconCache.shared
    var onRescan: (() -> Void)?
    var onPausedChange: ((Bool) -> Void)?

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
        let dir: CGFloat = subPage == .processes ? 1 : -1
        let slide: AnyTransition = reduced
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: dir * 14)),
                removal: .opacity.combined(with: .offset(x: -dir * 10))
            )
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
            .animation(PanelMotion.snappy(reduced: reduced), value: subPage)
        }
        .padding(.vertical, 10)
    }

    private var subPageSwitcher: some View {
        let items = ActivitySubPage.allCases
        let selectedIndex = items.firstIndex(of: subPage) ?? 0
        let spacing: CGFloat = 2
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                let slotWidth = max(1, (geo.size.width - spacing * CGFloat(items.count - 1)) / CGFloat(items.count))
                SegmentSurface(radius: 6.5, selected: true)
                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                    .frame(width: slotWidth, height: geo.size.height)
                    .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                    .animation(PanelMotion.snappy(reduced: reduced), value: selectedIndex)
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
        .background(SegmentSurface(radius: 8.5))
    }

}

private struct PortSubView: View {
    @ObservedObject var model: PortsModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                searchFieldBar(placeholder: L("搜索进程、PID 或 port:3000"), text: $model.filters.query, reduced: reduced)
                filterToolbar
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            portList
            processActionBanners(state: $model.processAction, detail: L("该进程的全部网络连接将被关闭。"), reduced: reduced, onRescan: model.onRescan)
            userScopeFooter(text: L("仅显示当前用户 %@ 的端口", ProcessIconCache.currentUserName), paused: model.isPaused, reduced: reduced)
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
            let expanded = model.selection == row.id
            PortRowCard(
                row: row,
                icon: model.icon(for: row),
                expanded: expanded,
                directory: expanded ? model.directory : "",
                commandLine: expanded ? model.commandLine : "",
                processRSS: expanded ? model.processRSS : 0,
                copiedField: expanded ? model.copiedField : nil,
                busy: expanded && model.processAction.isBusy,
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
            .equatable()
            .zIndex(expanded ? 2 : 0)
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

private struct PortRowCard: View, Equatable {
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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
            && lhs.expanded == rhs.expanded
            && (!lhs.expanded || (
                lhs.directory == rhs.directory
                && lhs.commandLine == rhs.commandLine
                && lhs.processRSS == rhs.processRSS
                && lhs.copiedField == rhs.copiedField
                && lhs.busy == rhs.busy
            ))
    }

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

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
                    processIconView(icon)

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
                        .animation(PanelMotion.snappy(reduced: reduced), value: expanded)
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
                    .background(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0, bottomLeadingRadius: 9,
                            bottomTrailingRadius: 9, topTrailingRadius: 0,
                            style: .continuous
                        )
                        .fill(Color.primary.opacity(0.025))
                    )
                }
            }
        }
        .cardSurface(
            radius: 9,
            fill: expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.88) : (hovered ? Color(nsColor: .controlBackgroundColor).opacity(0.75) : Color(nsColor: .controlBackgroundColor).opacity(0.58)),
            stroke: expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.13 : 0.08)
        )
        .animation(PanelMotion.quick(reduced: reduced), value: hovered)
        .animation(PanelMotion.snappy(reduced: reduced), value: expanded)
        .onHover { hovered = $0 }
    }

    private func detailLine(_ title: String, value: String, copyKey: String?) -> some View {
        processDetailLine(title: title, value: value, copyKey: copyKey, copiedField: copiedField, reduced: reduced, onCopy: onCopy)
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
