import AppKit
import SwiftUI
import TickerHardware

@MainActor
final class PortsModel: ObservableObject {
    @Published var query = "" { didSet { filter() } }
    @Published var listening = true { didSet { filter() } }
    @Published var established = false { didSet { filter() } }
    @Published var selection: PortRow.ID?
    @Published var waitingFor: PortRow?
    @Published private(set) var visibleRows: [PortRow] = []
    @Published private(set) var emptyMessage = "正在扫描端口…"
    private var snapshot: [PortRow]?
    private var excluded = Set<Int>()
    private(set) var defaults = Config.Ports()
    private let username = NSUserName().lowercased()
    private let uid = getuid()
    @Published var confirmation: PortRow?
    @Published var force = false
    @Published var error: String?
    @Published var directory = ""
    private var deadline: TimeInterval = 0
    var onRescan: (() -> Void)?

    func select(_ row: PortRow) {
        if selection == row.id { selection = nil; return }
        selection = row.id
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        directory = ticker_process_cwd(row.pid, row.start, &buffer, buffer.count) == 0 && buffer[0] != 0
            ? String(cString: buffer) : "无法读取"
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

    func requestEnd(_ row: PortRow) {
        force = !defaults.gracefulFirst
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
            }
        } catch { self.error = error.localizedDescription }
        onRescan?()
    }
}

struct PortsView: View {
    @ObservedObject var model: PortsModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("搜索进程或端口号", text: $model.query).textFieldStyle(.roundedBorder)
            HStack {
                Toggle("监听 / 绑定", isOn: $model.listening)
                Toggle("已建立连接", isOn: $model.established)
            }.toggleStyle(.checkbox)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.visibleRows.isEmpty { Text(model.emptyMessage).foregroundStyle(.secondary).padding(.vertical) }
                    ForEach(model.visibleRows) { row in
                        Button { withAnimation(PanelMotion.transition(reduced: reduced)) { model.select(row) } } label: {
                            HStack {
                                Image(systemName: "chevron.right").rotationEffect(.degrees(model.selection == row.id ? 90 : 0)).frame(width: 12)
                                Text(row.name).fontWeight(.medium).lineLimit(1)
                                Spacer()
                                Text(row.transport + "  " + String(row.localPort)).monospacedDigit()
                            }.padding(.vertical, 7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if model.selection == row.id {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("PID \(row.pid)  ·  \(row.state)")
                                Text("本地端点  " + row.localEndpoint)
                                if row.remotePort != 0 { Text("远程端点  " + row.remoteEndpoint) }
                                Text("工作目录  " + model.directory)
                                Text("可执行文件  " + (row.path.isEmpty ? "无法读取" : row.path))
                                Button("结束进程…") { model.requestEnd(row) }
                                    .disabled(model.waitingFor != nil || model.confirmation != nil || Killer.isProtected(pid: row.pid, start: row.start))
                            }.font(.callout).textSelection(.enabled).padding(.bottom, 8).transition(.opacity)
                        }
                        Divider()
                    }
                }
            }
            if let row = model.confirmation {
                Text("\(model.force ? "强制结束" : "请求退出") \(row.name)（PID \(row.pid)）？其所有连接都会关闭。")
                HStack { Button("取消") { model.confirmation = nil }; Button("确认结束", role: .destructive) { model.send(row) } }
            }
            if let row = model.waitingFor { Text("等待 \(row.name) 退出…") }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            Text("仅显示当前用户 \(NSUserName()) 的端口").font(.caption).foregroundStyle(.secondary)
        }.padding(12)
    }
}
