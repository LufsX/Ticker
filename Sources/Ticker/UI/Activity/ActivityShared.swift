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
    static let loaderQueue = DispatchQueue(label: "com.ticker.icon-loader", qos: .userInitiated)
    private static let maxAppIcons = 96
    private nonisolated static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Incremented in coalesced batches when async app icons finish decoding off-main-thread.
    private(set) var revision = 0

    @ObservationIgnored private var appIcons: [String: NSImage] = [:]
    @ObservationIgnored private var appIconOrder: [String] = []
    @ObservationIgnored private var companionCache: [String: String] = [:]
    @ObservationIgnored private var cliCache: [String: ProcessIcon] = [:]
    @ObservationIgnored private var symbolImages: [String: NSImage] = [:]
    @ObservationIgnored private var inFlightAppPaths = Set<String>()
    @ObservationIgnored private var inFlightCompanions = Set<String>()
    @ObservationIgnored private var pendingBundleQueue: [String] = []
    @ObservationIgnored private var batchScheduled = false

    func clear() {
        appIcons.removeAll()
        appIconOrder.removeAll()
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
    nonisolated static func loadRasterizedAppIconCG(_ appBundle: String) -> CGImage? {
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

    func storeRasterizedAppIcon(_ cgImage: CGImage, for appBundle: String) {
        if appIcons[appBundle] != nil { return }
        if appIcons.count >= Self.maxAppIcons {
            let dropCount = max(1, appIconOrder.count / 4)
            for key in appIconOrder.prefix(dropCount) { appIcons.removeValue(forKey: key) }
            appIconOrder.removeFirst(min(dropCount, appIconOrder.count))
        }
        appIcons[appBundle] = NSImage(cgImage: cgImage, size: NSSize(width: 18, height: 18))
        appIconOrder.append(appBundle)
    }

    func hasAppIcon(for appBundle: String) -> Bool {
        appIcons[appBundle] != nil
    }

    /// Non-blocking icon lookup for scroll rows. Never performs disk I/O or IconServices XPC on the main thread;
    /// cache misses return an instant lightweight fallback and decode the real app icon in a coalesced background batch.
    func icon(name: String, path: String) -> ProcessIcon {
        if let appBundle = Self.enclosingAppPath(for: path) {
            if let cached = appIcons[appBundle] { return .image(cached) }
            enqueueAppIcon(appBundle)
            return .symbol("app.fill", .secondary)
        }
        let lowerName = name.lowercased()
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
            Self.loaderQueue.async {
                let found = candidates.first { FileManager.default.fileExists(atPath: $0) }
                let cg = found.flatMap(Self.loadRasterizedAppIconCG)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let cache = ProcessIconCache.shared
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

    func prefetchAppIcons(for paths: [String]) {
        for path in paths {
            if let appBundle = Self.enclosingAppPath(for: path), appIcons[appBundle] == nil {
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
                    RoundedCardSurface(radius: 4.5, fill: tint.opacity(0.16), stroke: tint.opacity(0.45), lineWidth: 0.75)
                }
                Text(label)
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
            .frame(width: 18, height: 18)
        }
    }
}

@inline(__always)
func processIconView(_ icon: ProcessIcon) -> ProcessIconView {
    ProcessIconView(icon: icon)
}

@inline(never)
func processDetailLine(title: String, value: String, copyKey: String?, copiedField: String?,
                       reduced: Bool, onCopy: @escaping (String, String) -> Void) -> AnyView {
    let copied = copyKey != nil && copiedField == copyKey
    return AnyView(HStack(alignment: .top, spacing: 6) {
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
    })
}

@inline(never)
func searchFieldBar(placeholder: String, text: Binding<String>, reduced: Bool) -> CardBox {
    CardBox(
        radius: 8.5,
        fill: Color(nsColor: .textBackgroundColor).opacity(0.85),
        stroke: Color.primary.opacity(0.11),
        hPad: 9,
        vPad: 6.5
    ) {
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
                .help(L("刷新"))
            }
            .padding(1.5)
            .background(SegmentSurface(radius: 7.5))
        }
    }
}

@inline(never)
func userScopeFooter(text: String, paused: Bool = false, reduced: Bool, horizontalPadding: CGFloat = 10) -> AnyView {
    AnyView(VStack(spacing: 6) {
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
                    .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: paused)
    }
    .padding(.horizontal, horizontalPadding))
}

// MARK: - Window-Mode Inspector Helpers

struct WindowRowBackground: View {
    let selected: Bool
    let hovered: Bool

    var body: some View {
        if selected {
            RoundedCardSurface(radius: 7.5, fill: Color.accentColor.opacity(0.13), stroke: Color.accentColor.opacity(0.35), lineWidth: 0.75)
        } else if hovered {
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        }
    }
}

@inline(__always)
func windowRowBackground(selected: Bool, hovered: Bool) -> WindowRowBackground {
    WindowRowBackground(selected: selected, hovered: hovered)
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
    var body: some View {
        let titleColor: Color = active ? .primary : (hovered ? .secondary : .secondary.opacity(0.68))
        let chevron = Image(systemName: "chevron.up")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .rotationEffect(.degrees(ascending ? 0 : 180))
            .animation(PanelMotion.tactile(reduced: reduced), value: ascending)

        Button(action: action) {
            HStack(spacing: 3) {
                if alignment == .trailing && active {
                    chevron
                }
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if alignment != .trailing && active {
                    chevron
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(active ? L("点击切换正序或逆序") : L("按%@排序", title))
    }
}

@inline(never)
func activityInspectorClearSelection(reduced: Bool, action: @escaping () -> Void) -> some View {
    Button {
        withAnimation(PanelMotion.snappy(reduced: reduced), action)
    } label: {
        Image(systemName: "xmark")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(Color.primary.opacity(0.05), in: Circle())
    }
    .buttonStyle(.plain)
    .help(L("取消选择"))
}

@ViewBuilder
@inline(never)
func activityInspectorEndAction(isProtected: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
    if isProtected {
        Label(L("系统保护进程"), systemImage: "lock.shield")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: Capsule())
    } else {
        ActionButton(title: L("结束进程…"), icon: "xmark.circle", destructive: true, action: action)
            .tint(.red)
            .disabled(busy)
    }
}

@ViewBuilder
@inline(never)
func activityInspectorProcessDetails(
    commandLine: String,
    directory: String,
    path: String,
    copiedField: String?,
    reduced: Bool,
    onCopy: @escaping (String, String) -> Void
) -> some View {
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

@inline(never)
func activityInspectorDetailBlock(
    title: String,
    value: String,
    copyKey: String?,
    copiedField: String?,
    reduced: Bool,
    onCopy: @escaping (String, String) -> Void
) -> AnyView {
    let copied = copyKey != nil && copiedField == copyKey
    return AnyView(VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let copyKey {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        onCopy(value, copyKey)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(copied ? L("已复制") : L("复制"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(copied ? .green : .secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(copied ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .animation(PanelMotion.quick(reduced: reduced), value: copied)
                .help(copied ? L("已复制") : L("复制%@", title))
            }
        }
        Text(value)
            .font(.system(size: 11).monospaced())
            .foregroundStyle(copyKey == nil && value == L("无法读取") ? .tertiary : .primary)
            .textSelection(.enabled)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(Color.primary.opacity(0.038))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    )
            )
    })
}

@inline(never)
func activityInspectorMetricTile(title: String, value: String, valueColor: Color = .primary) -> AnyView {
    AnyView(VStack(alignment: .leading, spacing: 2) {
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
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(RoundedCardSurface(radius: 7.5, fill: Color.primary.opacity(0.04), stroke: Color.primary.opacity(0.07), lineWidth: 0.5)))
}

@inline(never)
func activityInspectorEmptyView(
    icon: String,
    title: String,
    detail: String,
    stats: [(title: String, value: String)]
) -> AnyView {
    AnyView(VStack(alignment: .leading, spacing: 14) {
        if !stats.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(stats.indices, id: \.self) { i in
                    activityInspectorMetricTile(title: stats[i].title, value: stats[i].value)
                }
            }
        }
        Spacer(minLength: 12)
        VStack(spacing: 8) {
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

struct ProcessActionBannersView: View {
    @Binding var state: ProcessActionState
    let detail: String
    let reduced: Bool
    let onRescan: (() -> Void)?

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
    var body: some View {
        let cur = state
        VStack(alignment: .leading, spacing: 6) {
            if let row = cur.confirmation {
                let color: Color = cur.force ? .red : .orange
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: cur.force ? "bolt.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(color)
                        Text("\(cur.force ? L("强制结束 (SIGKILL)") : L("请求退出 (SIGTERM)")) \(row.name)")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text("PID \(row.pid) · " + detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Spacer()
                        Button(L("取消")) { state.confirmation = nil }
                            .buttonStyle(TickerButtonStyle())
                        Button(cur.force ? L("强制结束") : L("确认结束"), role: .destructive) {
                            if state.confirm() { onRescan?() }
                        }
                        .buttonStyle(TickerButtonStyle(prominent: true, tint: color))
                    }
                }
                .padding(10)
                .background(bannerCardBackground(tint: color, strokeAlpha: 0.36))
                .id("confirm-\(row.pid)-\(cur.force)")
                .transition(bannerTransition)
            }

            if let row = cur.waitingFor {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在等待 %@（PID %d）退出…", row.name, Int(row.pid)))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    Button(L("立即强制")) { state.requestForce() }
                        .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(bannerCardBackground(tint: .accentColor, strokeAlpha: 0.30))
                .id("wait-\(row.pid)")
                .transition(bannerTransition)
            }

            if let error = cur.error {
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
                .padding(.vertical, 8)
                .background(bannerCardBackground(tint: .red, strokeAlpha: 0.34))
                .id("err-\(error)")
                .transition(bannerTransition)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .animation(PanelMotion.tactile(reduced: reduced), value: cur)
    }
}
