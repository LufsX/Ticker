import AppKit
import SwiftUI

let overviewExtrasQueue = DispatchQueue(label: "com.ticker.overview-extras", qos: .utility)

struct CoreGridCanvas: View, Equatable {
    let percents: [Int]

    private var rowCount: Int { (percents.count + 3) / 4 }
    private var canvasHeight: CGFloat { CGFloat(rowCount) * 20 + CGFloat(max(0, rowCount - 1)) * 6 }

    var body: some View {
        Canvas { context, size in
            let cols = 4
            let colGap: CGFloat = 8
            let rowGap: CGFloat = 6
            let cellW = (size.width - colGap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH: CGFloat = 20
            let barH: CGFloat = 3.5

            for (idx, pct) in percents.enumerated() {
                let row = idx / cols
                let col = idx % cols
                let x = CGFloat(col) * (cellW + colGap)
                let y = CGFloat(row) * (cellH + rowGap)
                let clamped = min(max(pct, 0), 100)
                let tint = TickerMeta.loadColor(percent: Double(clamped), base: .blue)

                let labelText = Text("C\(idx)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                context.draw(labelText, at: CGPoint(x: x, y: y + 6), anchor: .leading)

                let valText = Text("\(clamped)%")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                context.draw(valText, at: CGPoint(x: x + cellW, y: y + 6), anchor: .trailing)

                let barY = y + cellH - barH
                let track = Path(roundedRect: CGRect(x: x, y: barY, width: cellW, height: barH), cornerRadius: barH / 2)
                context.fill(track, with: .color(Color.primary.opacity(0.08)))
                let fillW = max(clamped > 0 ? 2 : 0, cellW * CGFloat(clamped) / 100)
                if fillW > 0 {
                    let fill = Path(roundedRect: CGRect(x: x, y: barY, width: fillW, height: barH), cornerRadius: barH / 2)
                    context.fill(fill, with: .color(tint))
                }
            }
        }
        .frame(height: canvasHeight)
        .padding(7)
        .cardSurface(radius: 7, fill: Color.primary.opacity(0.03), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(percents.enumerated().map { L("核心 %d %d%%", $0.offset, $0.element) }.joined(separator: ", "))
    }
}

struct BatteryStatusStrip: View {
    let state: Int
    let minutes: Double?
    var adapterWatts: Double? = nil

    var body: some View {
        let info: (text: String, color: Color) = {
            switch state {
            case 1: return (L("充电中"), .green)
            case 2: return (L("电源供电"), .blue)
            default: return (L("使用电池"), .orange)
            }
        }()
        HStack(spacing: 6) {
            StatusPill(text: info.text, color: info.color)
            if let minutes, minutes > 0 {
                let dur = L10n.duration(Int(minutes.rounded()) * 60)
                Text(state == 1 ? L("预计 %@ 后充满", dur) : L("预计可用 %@", dur))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
            if let w = adapterWatts, w > 0 {
                StatusPill(text: "\(Int(w.rounded()))W", color: .blue)
            }
        }
        .padding(.vertical, 1)
    }
}

struct LegendDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

struct CPUSummaryStrip: View {
    let system: Double
    let user: Double
    let uptimeSeconds: Int

    var body: some View {
        HStack(spacing: 8) {
            LegendDot(color: .red, text: "\(L("系统")) \(Int(system.rounded()))%")
            LegendDot(color: .blue, text: "\(L("用户")) \(Int(user.rounded()))%")
            Spacer(minLength: 4)
            Text(L("运行 %@", L10n.duration(uptimeSeconds)))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.top, 1.5)
    }
}

struct MemoryLegendStrip: View {
    var body: some View {
        HStack(spacing: 8) {
            LegendDot(color: .teal, text: L("应用"))
            LegendDot(color: .orange, text: L("固定"))
            LegendDot(color: .purple, text: L("压缩"))
            Spacer(minLength: 0)
        }
        .padding(.top, 1.5)
    }
}

struct LoadAverageRow: View {
    let l1: Double
    let l5: Double
    let l15: Double
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(L("平均负载"))
                    .foregroundStyle(.secondary)
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                Text(String(format: "%.2f · %.2f · %.2f", l1, l5, l15))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("点击查看「%@」历史曲线", L("1 分钟负载")))
    }
}

struct MountedVolumesStrip: View {
    let tick: Int
    @State private var volumes: [MountedVolumeInfo] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StagedDisclosure(isExpanded: !volumes.isEmpty) {
                VStack(alignment: .leading, spacing: 4) {
                    OverviewDivider()
                        .padding(.top, 2)
                    Text(L("外接卷"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.top, 2)
                    ForEach(volumes) { vol in
                        MountedVolumeRow(volume: vol)
                            .padding(.horizontal, 6)
                    }
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: tick) { _, _ in reload() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in reload() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in reload() }
    }

    private func reload() {
        overviewExtrasQueue.async {
            let list = OverviewExtras.mountedSecondaryVolumes()
            DispatchQueue.main.async {
                guard volumes != list else { return }
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    volumes = list
                }
            }
        }
    }
}

struct MountedVolumeRow: View {
    let volume: MountedVolumeInfo
    @State private var hovered = false

    var body: some View {
        let tint: Color = volume.usedFraction >= 0.90 ? .red : (volume.usedFraction >= 0.80 ? .orange : .secondary)
        Button {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: volume.path)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: volume.isInternal ? "internaldrive" : "externaldrive")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(volume.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(L("可用 %@", MetricFormat.display("disk.free", volume.available))) / \(MetricFormat.display("disk.total", volume.total))")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                MiniProgressBar(fraction: volume.usedFraction, tint: tint, height: 3)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .cardSurface(
                radius: 7,
                fill: hovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03),
                stroke: Color.primary.opacity(hovered ? 0.11 : 0.06),
                lineWidth: 0.5
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("在访达中显示"))
    }
}

struct AllSensorsDisclosure: View {
    let tick: Int
    @State private var expanded = false
    @State private var sensors: [ThermalSensorReading] = []
    @State private var loaded = false
    @State private var hovered = false
    @State private var scanner: OverviewThermalScanner?
    @State private var pendingScan: DispatchWorkItem?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(L("全部传感器"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hovered ? .primary : .secondary)
                    if loaded && !sensors.isEmpty {
                        Text("\(sensors.count)")
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .transition(reduced ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }
                    Spacer(minLength: 4)
                }
                .animation(PanelMotion.quick(reduced: reduced), value: sensors.count)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
                )
                .animation(.easeOut(duration: 0.12), value: hovered)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }

            StagedDisclosure(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 4) {
                    if !loaded {
                        Text(L("正在读取传感器…"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 4)
                    } else if sensors.isEmpty {
                        Text(L("暂无额外传感器"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 4)
                    } else {
                        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                            ForEach(sensors) { reading in
                                HStack(spacing: 4) {
                                    Text(reading.name)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 2)
                                    Text(String(format: "%.0f°", reading.celsius))
                                        .font(.system(size: 10, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(TickerMeta.temperatureColor(reading.celsius))
                                }
                            }
                        }
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(radius: 7, fill: Color.primary.opacity(0.03), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
        }
        .onAppear { if expanded { startReading() } }
        .onDisappear { stopReading() }
        .onChange(of: expanded) { _, isNowOpen in
            if isNowOpen { startReading() } else { stopReading() }
        }
        .onChange(of: tick) { _, _ in reload() }
    }

    private func startReading() {
        if scanner == nil { scanner = OverviewThermalScanner() }
        reload()
    }

    private func stopReading() {
        pendingScan?.cancel()
        pendingScan = nil
        scanner = nil
    }

    private func reload() {
        guard let scanner, pendingScan == nil else { return }
        let work = DispatchWorkItem {
            let list = scanner.scan()
            DispatchQueue.main.async {
                guard self.scanner === scanner else { return }
                pendingScan = nil
                if sensors != list { sensors = list }
                if !loaded { loaded = true }
            }
        }
        pendingScan = work
        overviewExtrasQueue.async(execute: work)
    }
}

struct BluetoothDeviceRow: View {
    let device: BluetoothDeviceBattery

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: device.icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 15)
            Text(device.name)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                ForEach(Array(device.parts.enumerated()), id: \.offset) { _, part in
                    let color: Color = part.percent <= 20 ? .red : (part.percent <= 40 ? .orange : .green)
                    let text = part.label.map { "\($0) \(part.percent)%" } ?? "\(part.percent)%"
                    StatusPill(text: text, color: color)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct ActiveNetworkRow: View {
    let tick: Int
    @State private var info: ActiveNetworkInfo?
    @State private var copied = false
    @State private var ipHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StagedDisclosure(isExpanded: info != nil) {
                if let info {
                    VStack(alignment: .leading, spacing: 0) {
                        OverviewDivider()
                            .padding(.top, 2)
                        HStack(spacing: 6) {
                            Text(info.interface)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            if info.vpnActive {
                                StatusPill(text: "VPN", color: .indigo)
                                    .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                            }
                            Spacer(minLength: 4)
                            Button {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(info.ip, forType: .string)
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    copied = true
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(info.ip)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(ipHovered ? .primary : .secondary)
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(copied ? Color.green : (ipHovered ? Color.primary : Color.secondary))
                                        .contentTransition(.symbolEffect(.replace))
                                }
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(ipHovered ? Color.primary.opacity(0.06) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, -5)
                            .onHover { hovering in
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    ipHovered = hovering
                                }
                            }
                            .help(copied ? L("已复制") : L("复制本机 IP"))
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 4)
                        .animation(PanelMotion.snappy(reduced: reduced), value: info.vpnActive)
                    }
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: tick) { _, _ in
            if copied {
                withAnimation(PanelMotion.quick(reduced: reduced)) { copied = false }
            }
            reload()
        }
    }

    private func reload() {
        overviewExtrasQueue.async {
            let next = NetworkProvider.activeInterfaceInfo()
            DispatchQueue.main.async {
                guard info != next else { return }
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    info = next
                }
            }
        }
    }
}

struct OverviewDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 0.5)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
    }
}

struct CardFooterActionRow: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : .secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hovered ? Color.accentColor.opacity(0.9) : Color.secondary.opacity(0.55))
                    .offset(x: hovered ? 1.5 : 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.accentColor.opacity(0.09) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct PressureMetricRow: View {
    let label: String
    let color: Color
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(L("内存压力"))
                    .foregroundStyle(.secondary)
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                StatusPill(text: label, color: color)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("点击查看「内存压力」历史曲线"))
    }
}

struct MetricCardHeader: View {
    let meta: CardMeta
    let hero: String?
    let heroColor: Color
    let collapsed: Bool
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                SectionIconBadge(icon: meta.icon, tint: meta.tint)
                Text(meta.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let hero {
                    Text(hero)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(heroColor)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovered ? .secondary : .tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct InteractiveMetricRow: View, Equatable {
    let metricKey: String
    let label: String
    let value: String?
    let points: [MetricPoint]?
    var overlayPoints: [MetricPoint]? = nil
    var overlayTint: Color = .red
    let end: Double
    let percent: Bool
    let tint: Color
    let isMatched: Bool
    let metricNamespace: Namespace.ID
    var subtle: Bool = false
    let onTap: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.metricKey == rhs.metricKey,
              lhs.label == rhs.label,
              lhs.value == rhs.value,
              lhs.percent == rhs.percent,
              lhs.tint == rhs.tint,
              lhs.overlayTint == rhs.overlayTint,
              lhs.isMatched == rhs.isMatched,
              lhs.subtle == rhs.subtle else { return false }
        let lhsHasPoints = !(lhs.points?.isEmpty ?? true)
        let rhsHasPoints = !(rhs.points?.isEmpty ?? true)
        guard lhsHasPoints == rhsHasPoints else { return false }
        guard lhsHasPoints else { return true }
        return lhs.end == rhs.end
            && lhs.points?.count == rhs.points?.count
            && lhs.points?.last?.timestamp == rhs.points?.last?.timestamp
            && lhs.points?.last?.value == rhs.points?.last?.value
            && lhs.overlayPoints?.count == rhs.overlayPoints?.count
            && lhs.overlayPoints?.last?.timestamp == rhs.overlayPoints?.last?.timestamp
            && lhs.overlayPoints?.last?.value == rhs.overlayPoints?.last?.value
    }

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if isMatched && !reduced {
                    Text(label)
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                        .matchedGeometryEffect(id: "metric-label-\(metricKey)", in: metricNamespace)
                } else {
                    Text(label)
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                }
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                if let points, !points.isEmpty {
                    let banded = metricKey.hasPrefix("temp.") || metricKey == "mem.used" || metricKey == "disk.free"
                    if isMatched && !reduced {
                        AreaSparkline(points: points, overlayPoints: overlayPoints, overlayTint: overlayTint,
                                      end: end, percentage: percent, banded: banded, tint: tint)
                            .equatable()
                            .frame(width: 60, height: 17)
                            .matchedGeometryEffect(id: "metric-plot-\(metricKey)", in: metricNamespace)
                            .accessibilityHidden(true)
                    } else {
                        AreaSparkline(points: points, overlayPoints: overlayPoints, overlayTint: overlayTint,
                                      end: end, percentage: percent, banded: banded, tint: tint)
                            .equatable()
                            .frame(width: 60, height: 17)
                            .accessibilityHidden(true)
                    }
                }
                if let value {
                    Text(value)
                        .font(.system(size: subtle ? 11.5 : 12, weight: subtle ? .regular : .medium))
                        .monospacedDigit()
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                        .frame(width: 78, alignment: .trailing)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(L("点击查看「%@」历史曲线", label))
    }
}

struct AreaSparkline: View, Equatable {
    let points: [MetricPoint]
    var overlayPoints: [MetricPoint]? = nil
    var overlayTint: Color = .red
    let end: Double
    let percentage: Bool
    let banded: Bool
    let tint: Color

    static func == (lhs: AreaSparkline, rhs: AreaSparkline) -> Bool {
        lhs.end == rhs.end
            && lhs.percentage == rhs.percentage
            && lhs.banded == rhs.banded
            && lhs.tint == rhs.tint
            && lhs.overlayTint == rhs.overlayTint
            && lhs.points.count == rhs.points.count
            && lhs.points.last?.timestamp == rhs.points.last?.timestamp
            && lhs.points.last?.value == rhs.points.last?.value
            && lhs.overlayPoints?.count == rhs.overlayPoints?.count
            && lhs.overlayPoints?.last?.timestamp == rhs.overlayPoints?.last?.timestamp
            && lhs.overlayPoints?.last?.value == rhs.overlayPoints?.last?.value
    }

    var body: some View {
        Canvas { context, size in
            let loBound: Double
            let hiBound: Double
            if percentage {
                loBound = 0
                hiBound = 100
            } else if banded, let first = points.first {
                var lo = first.value
                var hi = first.value
                for p in points {
                    if p.value < lo { lo = p.value }
                    if p.value > hi { hi = p.value }
                }
                let ref = max(abs(lo), abs(hi))
                let minSpan = ref >= 1e6 ? max(50e6, ref * 0.015) : 3.0
                let span = hi - lo
                if span < minSpan {
                    let mid = (lo + hi) * 0.5
                    loBound = max(0, mid - minSpan * 0.5)
                    hiBound = loBound + minSpan
                } else {
                    loBound = max(0, lo - span * 0.15)
                    hiBound = hi + span * 0.15
                }
            } else {
                loBound = 0
                hiBound = max(1, points.lazy.map(\.value).max() ?? 0)
            }
            let span = max(1e-9, hiBound - loBound)
            let pad: CGFloat = 1.5
            let usableH = max(1, size.height - pad * 2)
            let usableW = max(1, size.width - pad * 2)

            func drawSeries(_ series: [MetricPoint], color: Color, lineWidth: CGFloat, fillAlpha: Double, showHalo: Bool) {
                var strokePath = Path()
                var area = Path()
                var run: [CGPoint] = []
                run.reserveCapacity(series.count)
                var previousSegment: Int?
                var latestPoint: CGPoint?

                func flushRun() {
                    ChartCurve.append(run, baseline: size.height, stroke: &strokePath, area: &area)
                    run.removeAll(keepingCapacity: true)
                }

                for sample in series {
                    let xFrac = min(max(1 - (end - sample.timestamp) / 60, 0), 1)
                    let yFrac = min(max((sample.value - loBound) / span, 0), 1)
                    let point = CGPoint(x: xFrac * usableW + pad, y: pad + (1 - yFrac) * usableH)
                    if previousSegment != nil && previousSegment != sample.segment {
                        flushRun()
                    }
                    run.append(point)
                    previousSegment = sample.segment
                    latestPoint = point
                }
                flushRun()

                let gradient = Gradient(colors: [color.opacity(fillAlpha), color.opacity(0.01)])
                context.fill(area, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(strokePath, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                if let last = latestPoint {
                    if showHalo {
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(color.opacity(0.22)))
                    }
                    let r: CGFloat = showHalo ? 1.75 : 1.35
                    context.fill(Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r, width: r * 2, height: r * 2)), with: .color(color))
                }
            }

            drawSeries(points, color: tint, lineWidth: 1.4, fillAlpha: 0.24, showHalo: true)
            if let overlayPoints, !overlayPoints.isEmpty {
                drawSeries(overlayPoints, color: overlayTint, lineWidth: 1.15, fillAlpha: 0.26, showHalo: false)
            }
        }
    }
}
