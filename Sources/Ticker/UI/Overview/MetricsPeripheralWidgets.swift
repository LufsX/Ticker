import AppKit
import SwiftUI

struct MountedVolumesStrip: View {
    let tick: Int
    @State private var volumes: [MountedVolumeInfo] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StagedDisclosure(isExpanded: !volumes.isEmpty) {
                VStack(alignment: .leading, spacing: 4) {
                    overviewDivider()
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
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        let tint: Color = volume.usedFraction >= 0.90 ? .red : (volume.usedFraction >= 0.80 ? .orange : .secondary)
        Button {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: volume.path)
        } label: {
            CardBox(
                radius: 7,
                fill: hovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03),
                stroke: Color.primary.opacity(hovered ? 0.11 : 0.06),
                lineWidth: 0.5,
                hPad: 7,
                vPad: 5
            ) {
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
            }
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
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
                            .transition(PanelMotion.badge(reduced: reduced))
                    }
                    Spacer(minLength: 4)
                }
                .animation(PanelMotion.micro(reduced: reduced), value: sensors.count)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
                )
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }

            StagedDisclosure(isExpanded: expanded) {
                sensorsDrawerCard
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

    @inline(never)
    private var sensorsDrawerCard: CardBox {
        CardBox(radius: 7, fill: Color.primary.opacity(0.03), stroke: Color.primary.opacity(0.06), lineWidth: 0.5, hPad: 7, vPad: 7, expandWidth: true) {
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
        }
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

@inline(never)
func bluetoothDeviceRow(_ device: BluetoothDeviceBattery) -> AnyView {
    AnyView(HStack(spacing: 6) {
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
    .padding(.vertical, 2))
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
                        overviewDivider()
                            .padding(.top, 2)
                        AnyView(HStack(spacing: 6) {
                            Text(info.interface)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            if info.vpnActive {
                                StatusPill(text: "VPN", color: .indigo)
                                    .transition(PanelMotion.badge(reduced: reduced))
                            }
                            Spacer(minLength: 4)
                            AnyView(Button {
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
                            })
                            .buttonStyle(.plain)
                            .padding(.trailing, -5)
                            .onHover { hovering in
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    ipHovered = hovering
                                }
                            }
                            .help(copied ? L("已复制") : L("复制本机 IP"))
                        })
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
