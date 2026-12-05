import AppKit
import SwiftUI

struct PortSubView: View {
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

struct HexagonShape: Shape {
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
