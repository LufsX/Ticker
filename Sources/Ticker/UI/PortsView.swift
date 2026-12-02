import AppKit
import SwiftUI

@MainActor
final class PortsModel: ObservableObject {
    @Published var query = "" { didSet { filterRevision &+= 1; filter() } }
    @Published var listening = true { didSet { filterRevision &+= 1; filter() } }
    @Published var established = false { didSet { filterRevision &+= 1; filter() } }
    @Published private(set) var filterRevision = 0
    @Published var selection: PortRow.ID?
    @Published var waitingFor: PortRow?
    @Published private(set) var visibleRows: [PortRow] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var emptyMessage = "正在扫描端口…"
    @Published var confirmation: PortRow?
    @Published var force = false
    @Published var error: String?
    @Published var directory = ""
    @Published var copiedField: String?

    private var snapshot: [PortRow]?
    private var excluded = Set<Int>()
    private(set) var defaults = Config.Ports()
    private let username = NSUserName().lowercased()
    private let uid = getuid()
    private var deadline: TimeInterval = 0
    private var iconCache: [String: NSImage] = [:]
    var onRescan: (() -> Void)?

    func icon(for path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let cached = iconCache[path] { return cached }
        if iconCache.count >= 64 { iconCache.removeAll(keepingCapacity: true) }
        let thumb = autoreleasepool { () -> NSImage in
            let source = NSWorkspace.shared.icon(forFile: path)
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
        iconCache[path] = thumb
        return thumb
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
        totalCount = rows?.count ?? 0
        filter()
    }

    func configure(_ config: Config.Ports) {
        excluded = Set(config.excludePorts)
        if defaults.showListening != config.showListening { listening = config.showListening }
        if defaults.showEstablished != config.showEstablished { established = config.showEstablished }
        defaults = config
        filter()
    }

    private func filter() {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let matches = (snapshot ?? []).filter { row in
            let isListener = row.state == "LISTEN" || row.state == "BOUND"
            let isConnected = row.state == "ESTABLISHED" || row.state == "CONNECTED"
            guard (listening && isListener) || (established && isConnected),
                  !excluded.contains(row.localPort) else { return false }
            return terms.allSatisfy { term in
                if term.hasPrefix("port:") {
                    guard let port = Int(term.dropFirst(5)), port > 0 else { return false }
                    return port == row.localPort || port == row.remotePort
                }
                if term.hasPrefix("user:") {
                    let user = term.dropFirst(5)
                    return UInt32(user) == row.uid || (row.uid == uid && user == username)
                }
                return row.name.localizedCaseInsensitiveContains(String(term)) || String(row.pid) == term || String(row.localPort) == term
            }
        }
        if let selection, !matches.contains(where: { $0.id == selection }) { self.selection = nil }
        if visibleRows != matches { visibleRows = matches }
        if matches.isEmpty {
            emptyMessage = snapshot == nil ? "正在扫描端口…" :
                (snapshot?.isEmpty == true ? "当前用户没有可见端口" : "没有符合筛选条件的端口")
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
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("搜索进程、PID 或 port:3000", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !model.query.isEmpty {
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        model.query = ""
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空搜索")
                .transition(.opacity.combined(with: reduced ? .identity : .scale(scale: 0.85)))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: model.query.isEmpty)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
    }

    private var filterToolbar: some View {
        HStack(spacing: 6) {
            FilterChipButton(title: "监听 / 绑定", icon: "antenna.radiowaves.left.and.right", active: model.listening) {
                model.listening.toggle()
            }
            FilterChipButton(title: "已建立连接", icon: "link", active: model.established) {
                model.established.toggle()
            }
            Spacer()
            StatusPill(text: "\(model.visibleRows.count) 项", color: .secondary)
            Button {
                withAnimation(PanelMotion.smooth(reduced: reduced)) { refreshSpin += 360 }
                model.onRescan?()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(reduced ? 0 : refreshSpin))
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.05), in: Circle())
            }
            .buttonStyle(.plain)
            .help("立即刷新端口列表")
        }
    }

    private var portList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                if model.visibleRows.isEmpty {
                    EmptyStateView(
                        icon: model.query.isEmpty ? "network.slash" : "magnifyingglass",
                        title: model.emptyMessage,
                        detail: model.query.isEmpty ? "尝试勾选「已建立连接」或检查端口排除设置" : "支持按进程名、PID、端口号或 port:3000 筛选",
                        actionTitle: model.query.isEmpty ? nil : "清空筛选",
                        action: model.query.isEmpty ? nil : { model.query = "" }
                    )
                } else {
                    ForEach(model.visibleRows) { row in
                        PortRowCard(
                            row: row,
                            icon: model.icon(for: row.path),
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
            .animation(PanelMotion.reorder(reduced: reduced), value: model.filterRevision)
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
                    Text("\(model.force ? "强制结束 (SIGKILL)" : "请求退出 (SIGTERM)") \(row.name)")
                        .font(.system(size: 12, weight: .semibold))
                }
                Text("PID \(row.pid) · 该进程的全部网络连接将被关闭。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { model.confirmation = nil }
                    }
                    .controlSize(.small)
                    Button(model.force ? "强制结束" : "确认结束", role: .destructive) {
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
                Text("正在等待 \(row.name)（PID \(row.pid)）退出…")
                    .font(.caption)
                Spacer()
                Button("立即强制") { model.requestEnd(row, force: true) }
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
        HStack {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text("仅显示当前用户 \(NSUserName()) 的端口")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}

private struct PortRowCard: View {
    let row: PortRow
    let icon: NSImage?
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
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "terminal.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Text("PID \(row.pid) · \(row.state)")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    StatusPill(text: row.transport, color: transportColor)
                    Text(":\(row.localPort)")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .frame(minWidth: 46, alignment: .trailing)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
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
                        detailLine("本地端点", value: row.localEndpoint, copyKey: "local")
                        if row.remotePort != 0 {
                            detailLine("远程端点", value: row.remoteEndpoint, copyKey: "remote")
                        }
                        detailLine("工作目录", value: directory.isEmpty ? "无法读取" : directory, copyKey: directory.isEmpty ? nil : "cwd")
                        detailLine("可执行文件", value: row.path.isEmpty ? "无法读取" : row.path, copyKey: row.path.isEmpty ? nil : "path")

                        HStack(spacing: 6) {
                            if !row.path.isEmpty {
                                Button {
                                    onReveal()
                                } label: {
                                    Label("在访达中显示", systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Spacer()
                            if isProtected {
                                Label("系统保护进程", systemImage: "lock.shield")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.05), in: Capsule())
                            } else {
                                Button(role: .destructive, action: onEnd) {
                                    Label("结束进程…", systemImage: "xmark.circle")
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
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.85) : (hovered ? Color.primary.opacity(0.05) : Color(nsColor: .controlBackgroundColor).opacity(0.45)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(expanded ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 0.75)
        )
        .onHover { hovered = $0 }
    }

    private func detailLine(_ title: String, value: String, copyKey: String?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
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
                .help(copiedField == copyKey ? "已复制" : "复制\(title)")
            }
        }
    }
}
