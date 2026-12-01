import AppKit
import SwiftUI

@MainActor
private final class PortsModel: ObservableObject {
    @Published var query = "" { didSet { filter() } }
    @Published var listening = true { didSet { filter() } }
    @Published var established = true { didSet { filter() } }
    @Published var selection: PortRow.ID?
    @Published var waitingFor: PortRow?
    @Published private(set) var visibleRows: [PortRow] = []
    @Published private(set) var emptyMessage = "正在扫描端口…"
    private var snapshot: [PortRow]?
    private var excluded = Set<Int>()
    private(set) var defaults = Config.Ports()
    private let username = NSUserName().lowercased()
    private let uid = getuid()
    private let icons = NSCache<NSString, NSImage>()

    init() { icons.countLimit = 128 }
    func releaseIcons() { icons.removeAllObjects() }

    func icon(_ path: String) -> NSImage {
        let key = path as NSString
        if let image = icons.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(image, forKey: key)
        return image
    }

    func update(_ rows: [PortRow]?) {
        guard rows != snapshot else { return }
        snapshot = rows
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
                return row.name.localizedCaseInsensitiveContains(String(term)) || String(row.pid) == term
            }
        }
        if let selection, !matches.contains(where: { $0.id == selection }) { self.selection = nil }
        if visibleRows != matches { visibleRows = matches }
        if matches.isEmpty {
            emptyMessage = snapshot == nil ? "正在扫描端口…" :
                (snapshot?.isEmpty == true ? "当前用户没有可见端口" : "没有符合筛选条件的端口")
        }
    }
}

@MainActor
final class PortsWindow: NSObject, NSWindowDelegate {
    var onVisibility: ((Bool) -> Void)?
    var onRescan: (() -> Void)?
    private let model = PortsModel()
    private var window: NSWindow?
    private var visible = false
    private var deadline: TimeInterval = 0

    func show() {
        if window == nil {
            let view = PortsView(model: model) { [weak self] row in self?.terminate(row) }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 450),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "端口占用"
            window.contentView = NSHostingView(rootView: view)
            window.contentMinSize = NSSize(width: 680, height: 240)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        setVisible(true)
    }

    func configure(_ ports: Config.Ports) { model.configure(ports) }
    func update(_ rows: [PortRow]) { if visible { model.update(rows) } }

    func windowWillClose(_ notification: Notification) {
        setVisible(false)
        window?.contentView = nil
        window = nil
        model.releaseIcons()
    }
    func windowDidMiniaturize(_ notification: Notification) { setVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { setVisible(true) }

    private func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        if !value {
            model.waitingFor = nil
            model.update(nil)
            if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .cancel) }
        }
        onVisibility?(value)
    }

    func tick() {
        guard visible, let row = model.waitingFor else { return }
        guard Killer.isAlive(pid: row.pid, start: row.start) else {
            model.waitingFor = nil
            onRescan?()
            return
        }
        guard ProcessInfo.processInfo.systemUptime >= deadline else { return }
        model.waitingFor = nil
        confirm(row, force: true)
    }

    private func terminate(_ row: PortRow) {
        guard visible, let window, window.attachedSheet == nil, model.waitingFor == nil else { return }
        if !model.defaults.gracefulFirst {
            confirm(row, force: true)
        } else if model.defaults.confirmBeforeKill {
            confirm(row, force: false)
        } else {
            sendSignal(row, force: false, window: window)
        }
    }

    private func confirm(_ row: PortRow, force: Bool) {
        guard visible, let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(force ? "强制结束" : "结束") \(row.name)（PID \(row.pid)）？"
        alert.informativeText = force ? "发送 SIGKILL 会立即结束进程，未保存的更改可能丢失。" : "发送 SIGTERM 将请求进程退出，并关闭该进程的所有连接。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: force ? "强制结束" : "结束进程").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.visible, response == .alertSecondButtonReturn else { return }
            self.sendSignal(row, force: force, window: window)
        }
    }

    private func sendSignal(_ row: PortRow, force: Bool, window: NSWindow) {
        do {
            try Killer.signal(pid: row.pid, start: row.start, force: force)
            if !force {
                deadline = ProcessInfo.processInfo.systemUptime + 3
                model.waitingFor = row
            }
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = "无法结束 \(row.name)（PID \(row.pid)）"
            failure.informativeText = error.localizedDescription
            failure.beginSheetModal(for: window)
        }
        onRescan?()
    }
}

private struct PortsView: View {
    @ObservedObject var model: PortsModel
    let terminate: (PortRow) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索进程、port:3000 或 user:名称", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                Toggle("监听", isOn: $model.listening)
                Toggle("已建立", isOn: $model.established)
            }
            .padding(12)
            Table(model.visibleRows, selection: $model.selection) {
                TableColumn("进程") { row in
                    HStack {
                        if !row.path.isEmpty {
                            Image(nsImage: model.icon(row.path)).resizable().frame(width: 16, height: 16)
                        }
                        Text(row.name).lineLimit(1)
                    }.help(row.path)
                }
                TableColumn("PID") { Text(String($0.pid)).monospacedDigit() }.width(55)
                TableColumn("协议", value: \.transport).width(40)
                TableColumn("本地端点", value: \.localEndpoint)
                TableColumn("远程端点", value: \.remoteEndpoint)
                TableColumn("状态", value: \.state).width(100)
            }
            .overlay { if model.visibleRows.isEmpty { Text(model.emptyMessage).foregroundStyle(.secondary) } }
            HStack {
                Text("仅显示当前用户 \(NSUserName()) 的端口").foregroundStyle(.secondary)
                Spacer()
                if let pending = model.waitingFor { Text("等待 \(pending.name) 退出…") }
                let selected = model.visibleRows.first { $0.id == model.selection }
                Button("结束进程…") { if let selected { terminate(selected) } }
                    .disabled(model.waitingFor != nil || selected.map { Killer.isProtected(pid: $0.pid, start: $0.start) } != false)
            }
            .font(.callout)
            .padding(12)
        }
    }
}
