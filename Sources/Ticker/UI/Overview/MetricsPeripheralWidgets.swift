import AppKit
import Combine
import SwiftUI

@inline(never)
func mountedVolumesStrip(volumes: [MountedVolumeInfo]) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 0) {
        StagedDisclosure(isExpanded: !volumes.isEmpty) {
            erasedVStack(alignment: .leading, spacing: 4) {
                overviewDivider()
                    .erasedPadding(.top, 2)
                uiText(L("外接卷"), size: 10, weight: .medium, style: .tertiary)
                    .padding(horizontal: 6, top: 2)
                ForEach(volumes) { vol in
                    MountedVolumeRow(volume: vol)
                        .erasedPadding(.horizontal, 6)
                }
            }
        }
    }
}

struct MountedVolumeRow: View {
    let volume: MountedVolumeInfo
    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let tint = TickerMeta.diskUsageColor(fraction: volume.usedFraction)
        return erasedPlainButton {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: volume.path)
        } label: {
            CardBox(
                radius: 7,
                fill: hovered ? primaryInk(0.06) : primaryInk(0.03),
                stroke: primaryInk(hovered ? 0.11 : 0.06),
                lineWidth: 0.5,
                hPad: 7,
                vPad: 5
            ) {
                erasedVStack(alignment: .leading, spacing: 3) {
                    erasedHStack(spacing: 5) {
                        uiIcon(volume.isInternal ? "internaldrive" : "externaldrive", size: 10, style: .secondary)
                        uiText(volume.name, size: 11, weight: .medium, style: .primary, lineLimit: 1)
                        Spacer(minLength: 4)
                        uiText(
                            "\(L("可用 %@", MetricFormat.display("disk.free", volume.available))) / \(MetricFormat.display("disk.total", volume.total))",
                            size: 10.5,
                            style: .secondary,
                            monospacedDigit: true,
                            lineLimit: 1
                        )
                    }
                    MiniProgressBar(fraction: volume.usedFraction, tint: tint, height: 3)
                }
            }
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
        .erasedHelp(L("在访达中显示"))
    }
}

struct AllSensorsDisclosure: View {
    let tick: Int
    let pageVisible: CurrentValueSubject<Bool, Never>
    @ViewState private var expanded = false
    @ViewState private var sensors: [ThermalSensorReading] = []
    @ViewState private var loaded = false
    @ViewState private var scanner: OverviewThermalScanner?
    @ViewState private var pendingScan: DispatchWorkItem?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            ScrollHoverRowButton(hoverID: "thermal:sensors", vPad: 4) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    expanded.toggle()
                }
            } label: { hovered in
                erasedHStack(spacing: 5) {
                    uiIcon("chevron.right", size: 8.5, weight: .semibold, style: .tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    uiText(L("全部传感器"), size: 11, weight: .medium, style: hovered ? .primary : .secondary)
                    if loaded && !sensors.isEmpty {
                        uiText("\(sensors.count)", size: 9.5, weight: .medium, style: .tertiary, monospacedDigit: true)
                            .padding(horizontal: 4.5, vertical: 1)
                            .erasedCapsuleSurface(fill: primaryInk(0.06))
                            .erasedTransition(.badge, reduced: reduced)
                    }
                    Spacer(minLength: 4)
                }
                .erasedMotion(.micro, reduced: reduced, value: sensors.count)
            }

            StagedDisclosure(isExpanded: expanded) {
                sensorsDrawerCard
                    .padding(horizontal: 6, top: 4)
            }
        }
        .onAppear { if expanded && pageVisible.value { startReading() } }
        .onDisappear { stopReading() }
        .onReceive(pageVisible.dropFirst().removeDuplicates()) { visible in
            if visible && expanded { startReading() } else if !visible { stopReading() }
        }
        .onChange(of: expanded) { _, isNowOpen in
            if isNowOpen && pageVisible.value { startReading() } else { stopReading() }
        }
        .onChange(of: tick) { _, _ in reload() })
    }

    @inline(never)
    private var sensorsDrawerCard: AnyView {
        CardBox(radius: 7, fill: primaryInk(0.03), stroke: primaryInk(0.06), lineWidth: 0.5, hPad: 7, vPad: 7, expandWidth: true) {
            erasedVStack(alignment: .leading, spacing: 4) {
                if !loaded || sensors.isEmpty {
                    uiText(loaded ? L("暂无额外传感器") : L("正在读取传感器…"), size: 10.5, style: .tertiary)
                        .erasedPadding(.vertical, 4)
                } else {
                    let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                        ForEach(sensors) { reading in
                            erasedHStack(spacing: 4) {
                                uiText(reading.name, size: 10, style: .secondary, lineLimit: 1, truncation: .middle)
                                Spacer(minLength: 2)
                                uiText(String(format: "%.0f°", reading.celsius), size: 10, weight: .medium, color: TickerMeta.temperatureColor(reading.celsius), monospacedDigit: true)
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
    erasedHStack(spacing: 6) {
        uiIcon(device.icon, size: 11, weight: .medium, style: .secondary)
            .erasedFrame(width: 15)
        uiText(device.name, size: 11.5, style: .primary, lineLimit: 1)
        Spacer(minLength: 4)
        erasedHStack(spacing: 4) {
            ForEach(Array(device.parts.enumerated()), id: \.offset) { _, part in
                let color = TickerMeta.batteryColor(percent: Double(part.percent))
                let text = part.label.map { "\($0) \(part.percent)%" } ?? "\(part.percent)%"
                StatusPill(text: text, color: color)
            }
        }
    }
    .erasedPadding(.vertical, 2)
}

struct ActiveNetworkRow: View {
    let info: ActiveNetworkInfo?
    let tick: Int
    @ViewState private var copied = false
    @ViewState private var ipHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            StagedDisclosure(isExpanded: info != nil) {
                if let info {
                    erasedVStack(alignment: .leading, spacing: 0) {
                        overviewDivider()
                            .erasedPadding(.top, 2)
                        erasedHStack(spacing: 6) {
                            uiText(info.interface, size: 10, weight: .semibold, design: .monospaced, style: .secondary)
                                .padding(horizontal: 5, vertical: 1.5)
                                .erasedRoundedFill(primaryInk(0.055), radius: 4)
                            if info.vpnActive {
                                StatusPill(text: "VPN", color: .indigo)
                                    .erasedTransition(.badge, reduced: reduced)
                            }
                            Spacer(minLength: 4)
                            erasedPlainButton {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(info.ip, forType: .string)
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    copied = true
                                }
                            } label: {
                                erasedHStack(spacing: 4) {
                                    uiText(info.ip, size: 11, design: .monospaced, style: ipHovered ? .primary : .secondary)
                                    uiIcon(copied ? "checkmark" : "doc.on.doc", size: 9.5, color: copied ? .green : (ipHovered ? .primary : .secondary))
                                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                                }
                                .padding(horizontal: 5, vertical: 2)
                                .erasedRoundedFill(ipHovered ? primaryInk(0.06) : Color.clear, radius: 5)
                            }
                            .erasedPadding(.trailing, -5)
                            .erasedOnHover { hovering in
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    ipHovered = hovering
                                }
                            }
                            .erasedHelp(copied ? L("已复制") : L("复制本机 IP"))
                        }
                        .padding(horizontal: 6, top: 4)
                        .erasedMotion(.snappy, reduced: reduced, value: info.vpnActive)
                    }
                }
            }
        }
        .onChange(of: tick) { _, _ in
            if copied {
                withAnimation(PanelMotion.quick(reduced: reduced)) { copied = false }
            }
        })
    }
}
