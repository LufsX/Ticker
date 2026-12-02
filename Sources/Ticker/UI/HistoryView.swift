import SwiftUI

final class HistoryModel: ObservableObject {
    var onSelection: ((String) -> Void)?
    @Published var metric = "cpu.usage" { didSet { if metric != oldValue { onSelection?(metric) } } }
    @Published var window = 60
    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published var snapshot: PanelSnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    func update(_ history: HistorySnapshot) {
        guard metric == history.requested else { return }
        if keys != history.keys { keys = history.keys }
        snapshot = history.frame
        if metric != history.metric { metric = history.metric }
    }
}

private func duration(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
}

struct HistoryView: View {
    @ObservedObject var model: HistoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !model.keys.isEmpty {
                    Picker("Metric", selection: $model.metric) {
                        ForEach(model.keys, id: \.self) { Text($0) }
                    }
                }
                Spacer()
                Picker("Window", selection: $model.window) {
                    ForEach(model.windows, id: \.self) { Text(duration($0)) }
                }.fixedSize()
            }
            if let snapshot = model.snapshot {
                HistoryPlot(snapshot: snapshot, key: model.metric, seconds: model.window)
            } else {
                Text("Waiting for samples…").foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct HistoryPlot: View {
    let snapshot: PanelSnapshot
    let key: String
    let seconds: Int

    var points: [MetricPoint] {
        let start = snapshot.timestamp - Double(seconds)
        let recent = snapshot.recent[key] ?? []
        let boundary = recent.first?.timestamp ?? .infinity
        let older = (snapshot.history[key] ?? []).filter { $0.timestamp >= start && $0.timestamp < boundary }
        return older + recent.filter { $0.timestamp >= start }
    }

    var body: some View {
        let samples = points
        if let first = samples.first, let last = samples.last {
            let low = samples.lazy.map(\.value).min() ?? first.value
            let high = samples.lazy.map(\.value).max() ?? last.value
            VStack(alignment: .leading, spacing: 5) {
                Text("Retained span · " + duration(Int(last.timestamp - first.timestamp)))
                Text(MetricFormat.display(key, high)).font(.caption)
                Canvas { context, size in
                    var path = Path()
                    var segment: Int?
                    for point in samples {
                        let x = 2 + (1 - (snapshot.timestamp - point.timestamp) / Double(seconds)) * (size.width - 4)
                        let fraction = high > low ? (high - point.value) / (high - low) : 0.5
                        let y = 2 + fraction * (size.height - 4)
                        let position = CGPoint(x: x, y: y)
                        if segment == point.segment { path.addLine(to: position) }
                        else {
                            path.move(to: position)
                            context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(.accentColor))
                        }
                        segment = point.segment
                    }
                    context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
                }
                .background(.quaternary.opacity(0.5))
                Text(MetricFormat.display(key, low)).font(.caption)
                HStack {
                    Text("−" + duration(seconds))
                    Spacer()
                    Text("Latest sample")
                }.font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit()
        } else {
            Text("No samples in this window").foregroundStyle(.secondary)
        }
    }
}
