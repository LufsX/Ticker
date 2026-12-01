import SwiftUI

struct MetricsPanel: View {
    let snapshot: PanelSnapshot?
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
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }
        .frame(width: width)
        .frame(maxHeight: heightLimit)
        .font(.system(.callout))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 63), spacing: 6)], spacing: 5) {
                                ForEach(coreIDs, id: \.self) { core in
                                    if let value = snapshot?.values["cpu.core.\(core)"] {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack {
                                                Text("C\(core)").foregroundStyle(.secondary)
                                                Spacer(minLength: 1)
                                                Text(Self.percent(value))
                                            }
                                            ProgressView(value: min(max(value, 0), 100), total: 100)
                                        }
                                        .font(.caption2.monospacedDigit())
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel("Core \(core), \(Self.percent(value))")
                                    }
                                }
                            }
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
                            metric("net.down", label: "Download", rate: true)
                            metric("net.up", label: "Upload", rate: true)
                        }
                    default: EmptyView()
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func metric(_ key: String, label: String, percent: Bool = false, rate: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(label)
            Spacer(minLength: 2)
            if let snapshot, let points = snapshot.recent[key] {
                Sparkline(points: points, end: snapshot.timestamp, percentage: percent)
                    .frame(width: 55, height: 16).accessibilityHidden(true)
            }
            if let value = snapshot?.values[key] {
                Text(percent ? Self.percent(value) : Self.bytes(value) + (rate ? "/s" : ""))
                    .monospacedDigit()
            } else { Text("—").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func detail(_ key: String, label: String) -> some View {
        if let value = snapshot?.values[key] {
            LabeledContent(label, value: Self.bytes(value)).monospacedDigit()
        }
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + "%"
    }

    private static func bytes(_ value: Double) -> String {
        let bytes = value >= Double(Int64.max) ? Int64.max : Int64(max(0, value))
        return bytes.formatted(.byteCount(style: .decimal, spellsOutZero: false))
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
