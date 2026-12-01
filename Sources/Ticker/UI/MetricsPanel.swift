import SwiftUI

final class PanelModel: ObservableObject {
    @Published var snapshot: PanelSnapshot?
}

struct MetricsPanel: View {
    let onHistory: () -> Void
    let onSettings: () -> Void
    let onPorts: () -> Void
    @ObservedObject var model: PanelModel
    private var snapshot: PanelSnapshot? { model.snapshot }
    let cards: [String]
    let width: CGFloat
    let heightLimit: CGFloat

    private var coreIDs: [Int] {
        guard let snapshot else { return [] }
        return snapshot.values.keys.compactMap { key in
            key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
        }.sorted()
    }

    var body: some View {
        Group {
            if cards.count >= 5 {
                ScrollView { content }.frame(height: min(600, heightLimit))
            } else {
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView { content }
                }
            }
        }
        .frame(width: width)
        .frame(maxHeight: heightLimit)
        .font(.system(.callout))
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button("History…", action: onHistory)
                Button("Ports…", action: onPorts)
                Button("Settings…", action: onSettings)
            }
            if cards.isEmpty {
                Text("No cards selected").foregroundStyle(.secondary)
            } else if snapshot?.values.isEmpty != false {
                Text("Waiting for samples…").foregroundStyle(.secondary)
            } else {
                ForEach(cards, id: \.self) { card in
                    switch card {
                    case "cpu":
                        cardView("CPU", icon: "cpu") {
                            metric("cpu.usage", label: "Utilization", percent: true)
                            detail("cpu.freq.e", label: "Efficiency cluster")
                            detail("cpu.freq.p", label: "Performance cluster")
                            detail("cpu.power", label: "CPU power")
                            coreChart
                        }
                    case "memory":
                        cardView("Memory", icon: "memorychip") {
                            metric("mem.used", label: "Used")
                            detail("mem.wired", label: "Wired")
                            detail("mem.compressed", label: "Compressed")
                            if let pressure = snapshot?.values["mem.pressure"] {
                                LabeledContent("Pressure", value: Self.pressure(pressure))
                            }
                            if !cards.contains("swap") { metric("swap.used", label: "Swap used") }
                        }
                    case "swap":
                        cardView("Swap", icon: "internaldrive") { metric("swap.used", label: "Used") }
                    case "network":
                        cardView("Network", icon: "network") {
                            metric("net.down", label: "Download")
                            metric("net.up", label: "Upload")
                        }
                    case "gpu":
                        cardView("GPU", icon: "cpu") {
                            metric("gpu.usage", label: "Utilization", percent: true)
                            metric("gpu.power", label: "GPU power")
                            detail("ane.power", label: "Neural Engine")
                        }
                    case "thermal":
                        cardView("Thermal", icon: "thermometer.medium") {
                            metric("temp.cpu", label: "CPU die")
                            metric("temp.gpu", label: "GPU")
                            detail("temp.soc", label: "SoC")
                            detail("temp.ane", label: "Neural Engine")
                            detail("power.total", label: "Compute power")
                        }
                    case "fan":
                        if snapshot?.values["fan.rpm"] != nil {
                            cardView("Fan", icon: "fan") {
                                metric("fan.rpm", label: "Speed")
                                detail("fan.target", label: "Target")
                                detail("fan.min", label: "Minimum")
                                detail("fan.max", label: "Maximum")
                            }
                        }
                    case "disk":
                        cardView("Disk", icon: "internaldrive") {
                            metric("disk.free", label: "Available")
                            detail("disk.read", label: "Read")
                            detail("disk.write", label: "Write")
                        }
                    case "battery":
                        if snapshot?.values["battery.pct"] != nil {
                            cardView("Battery", icon: "battery.75percent") {
                                metric("battery.pct", label: "Charge", percent: true)
                                detail("battery.watt", label: "Battery power")
                            }
                        }
                    default: EmptyView()
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var coreChart: some View {
        let ids = coreIDs
        return Canvas { context, size in
            let columns = 4, width = size.width / 4
            for (index, id) in ids.enumerated() {
                guard let usage = snapshot?.values["cpu.core." + String(id)] else { continue }
                let x = CGFloat(index % columns) * width, y = CGFloat(index / columns) * 23
                let label = Text("C" + String(id) + "  " + String(Int(usage.rounded())) + "%").font(.caption2.monospacedDigit())
                context.draw(label, at: CGPoint(x: x, y: y), anchor: .topLeading)
                let bar = CGRect(x: x, y: y + 15, width: width - 8, height: 2)
                context.fill(Path(bar), with: .color(.secondary.opacity(0.2)))
                context.fill(Path(CGRect(x: x, y: bar.minY, width: bar.width * usage / 100, height: 2)), with: .color(.accentColor))
            }
        }
        .frame(height: CGFloat((ids.count + 3) / 4) * 23)
        .accessibilityLabel(ids.compactMap { id in snapshot?.values["cpu.core." + String(id)].map { "Core " + String(id) + " " + Self.percent($0) } }.joined(separator: ", "))
    }

    private func cardView<Rows: View>(_ title: String, icon: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.headline)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ key: String, label: String, percent: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(label)
            Spacer(minLength: 2)
            if let snapshot, let points = snapshot.recent[key] {
                Sparkline(points: points, end: snapshot.timestamp, percentage: percent)
                    .frame(width: 55, height: 16).accessibilityHidden(true)
            }
            if let value = snapshot?.values[key] {
                Text(MetricFormat.display(key, value))
                    .monospacedDigit()
            } else { Text("—").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func detail(_ key: String, label: String) -> some View {
        if let value = snapshot?.values[key] {
            LabeledContent(label, value: MetricFormat.display(key, value)).monospacedDigit()
        }
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + "%"
    }

    private static func pressure(_ value: Double) -> String {
        switch value {
        case 1: return "Normal"
        case 2: return "Warning"
        case 4: return "Critical"
        default: return "Unknown"
        }
    }
}

private struct Sparkline: View {
    let points: [MetricPoint]
    let end: Double
    let percentage: Bool

    var body: some View {
        Canvas { context, size in
            let peak = percentage ? 100 : max(1, points.lazy.map(\.value).max() ?? 0)
            var path = Path()
            var previousSegment: Int?
            for sample in points {
                let x = (1 - (end - sample.timestamp) / 60) * (size.width - 2) + 1
                let y = 1 + (1 - min(max(sample.value / peak, 0), 1)) * (size.height - 2)
                let point = CGPoint(x: x, y: y)
                if previousSegment == sample.segment {
                    path.addLine(to: point)
                } else {
                    path.move(to: point)
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.accentColor))
                }
                previousSegment = sample.segment
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}
