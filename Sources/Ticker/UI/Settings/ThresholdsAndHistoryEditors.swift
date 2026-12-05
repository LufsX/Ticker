import AppKit
import SwiftUI

// MARK: - Thresholds & Visual Color Picker Editor

struct ThresholdsEditor: View {
    @Binding var value: Any
    @State private var newMetric = "temp.cpu"
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private var rules: [String: Entry] { value as? [String: Entry] ?? [:] }

    private func write(_ next: [String: Entry]) { value = next }

    private func updateRule(_ metric: String, _ body: (inout Entry) -> Void) {
        var copy = rules
        guard var rule = copy[metric] else { return }
        body(&rule)
        copy[metric] = rule
        write(copy)
    }

    var body: some View {
        let current = rules
        let sortedKeys = current.keys.sorted()

        VStack(alignment: .leading, spacing: 8) {
            if sortedKeys.isEmpty {
                Text(L("暂无阈值规则"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedKeys, id: \.self) { metric in
                    if let rule = current[metric] {
                        thresholdCard(metric: metric, rule: rule)
                    }
                }
            }

            HStack(spacing: 8) {
                CategorizedMetricPicker(label: L("指标"), selection: $newMetric, includeCores: false)
                    .labelsHidden()
                    .frame(maxWidth: 190)
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        var edited = current
                        let defaults: (Double, Double) = newMetric.hasPrefix("temp.") ? (70, 85) : (60, 85)
                        edited[newMetric] = [
                            "warn": defaults.0,
                            "crit": defaults.1,
                            "colors": [NSNull(), "#FF9F0A", "#FF453A"] as [Any]
                        ]
                        write(edited)
                    }
                } label: {
                    Label(L("添加阈值规则"), systemImage: "plus.circle.fill")
                }
                .buttonStyle(TickerButtonStyle(prominent: true))
                .disabled(current[newMetric] != nil)
            }
        }
    }

    @inline(never)
    private func thresholdCard(metric: String, rule: Entry) -> some View {
        let warn = rule["warn"] as? Double ?? 0
        let crit = rule["crit"] as? Double ?? 0
        let invalidOrder = warn > crit
        let unit = MetricFormat.parts(metric, 0).1

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(TickerMeta.metricColor(for: metric)).frame(width: 7, height: 7)
                Text(MetricFormat.label(metric).name)
                    .font(.system(size: 12, weight: .semibold))
                if !unit.isEmpty {
                    Text(L("原始单位：%@", unit))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(role: .destructive) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        var edited = rules
                        edited.removeValue(forKey: metric)
                        write(edited)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(L("移除此阈值规则"))
            }

            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Text(L("警告 ≥")).font(.system(size: 11.5)).foregroundStyle(.orange)
                    DoubleTextField(placeholder: "60", value: Binding(
                        get: { warn },
                        set: { v in updateRule(metric) { $0["warn"] = v } }
                    ), width: 72)
                }
                HStack(spacing: 5) {
                    Text(L("严重 ≥")).font(.system(size: 11.5)).foregroundStyle(.red)
                    DoubleTextField(placeholder: "85", value: Binding(
                        get: { crit },
                        set: { v in updateRule(metric) { $0["crit"] = v } }
                    ), width: 72)
                }
                Spacer()
            }

            if invalidOrder {
                Label(L("警告阈值须小于或等于严重阈值"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 6) {
                colorSlot(metric: metric, rule: rule, index: 0, title: L("正常"), defaultHex: "#34C759")
                colorSlot(metric: metric, rule: rule, index: 1, title: L("警告"), defaultHex: "#FF9F0A")
                colorSlot(metric: metric, rule: rule, index: 2, title: L("严重"), defaultHex: "#FF453A")
            }
        }
        .padding(9)
        .cardSurface(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: invalidOrder ? Color.red.opacity(0.45) : Color.primary.opacity(0.08)
        )
    }

    @inline(never)
    private func colorSlot(metric: String, rule: Entry, index: Int, title: String, defaultHex: String) -> some View {
        let colors = rule["colors"] as? [Any] ?? []
        let hex = colors.indices.contains(index) ? colors[index] as? String : nil

        func setHex(_ next: String?) {
            updateRule(metric) { entry in
                var list = entry["colors"] as? [Any] ?? []
                while list.count < 3 { list.append(NSNull()) }
                list[index] = next.map { $0 as Any } ?? NSNull()
                entry["colors"] = list
            }
        }

        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: L10n.resolved == .en ? 46 : 30, alignment: .leading)

            if let hex {
                ThresholdColorField(
                    hex: hex,
                    fallbackHex: defaultHex,
                    onChange: { setHex($0.isEmpty ? nil : $0) }
                )
                .frame(maxWidth: 145)
            } else {
                Text(L("跟随系统"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            }

            Spacer(minLength: 4)

            Button(hex == nil ? L("自定义颜色") : L("恢复默认")) {
                setHex(hex == nil ? defaultHex : nil)
            }
            .font(.system(size: 10.5))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
    }
}


// MARK: - Curve Windows Chip Editor

struct HistoryCacheRow: View {
    let clear: () async throws -> Void
    @State private var sizeBytes: Int64?
    @State private var clearing = false
    @State private var failure: String?

    private var formattedSize: String? {
        guard let bytes = sizeBytes, bytes > 0 else { return nil }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let formattedSize {
                HStack(spacing: 8) {
                    Text(L("本地缓存 %@", formattedSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button(L("清除缓存")) {
                        guard !clearing else { return }
                        clearing = true
                        failure = nil
                        Task { @MainActor in
                            defer { clearing = false }
                            do {
                                try await clear()
                                sizeBytes = nil
                            } catch {
                                failure = L("清除缓存失败：%@", error.localizedDescription)
                            }
                        }
                    }
                    .disabled(clearing)
                    .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            let bytes = await Task.detached(priority: .utility) { MetricsStore.diskHistorySizeBytes() }.value
            if !Task.isCancelled { sizeBytes = bytes }
        }
    }
}

struct CurveWindowsEditor: View {
    @Binding var value: Any
    @State private var customInput = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private static let presetSeconds: [Int] = [
        30, 60, 300, 900, 3600, 21600, 86400, 604800, 1209600, 2592000,
    ]

    private var windows: [Int] { value as? [Int] ?? [60, 300, 3600] }

    private func label(for sec: Int) -> String {
        L10n.duration(sec)
    }

    private func parseSeconds(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let multiplier: Int
        let numberPart: Substring
        if trimmed.hasSuffix("d") { multiplier = 86400; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("h") { multiplier = 3600; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("m") { multiplier = 60; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("s") { multiplier = 1; numberPart = trimmed.dropLast() }
        else { multiplier = 1; numberPart = trimmed[...] }
        guard let count = Int(numberPart), count > 0 else { return nil }
        let (total, overflow) = count.multipliedReportingOverflow(by: multiplier)
        guard !overflow, (1...HistoryWindows.maximum).contains(total) else { return nil }
        return total
    }

    private func add(_ sec: Int) {
        guard (1...HistoryWindows.maximum).contains(sec), !windows.contains(sec) else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = (windows + [sec]).sorted()
        }
    }

    private func remove(_ sec: Int) {
        guard windows.count > 1 else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = windows.filter { $0 != sec }
        }
    }

    var body: some View {
        let remainingPresets = Self.presetSeconds.filter { !windows.contains($0) }
        let parsedCustom = parseSeconds(customInput)
        VStack(alignment: .leading, spacing: 8) {
            FlowChipRow {
                ForEach(windows, id: \.self) { sec in
                    HStack(spacing: 4) {
                        Text(label(for: sec))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        if windows.count > 1 {
                            Button { remove(sec) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(CapsuleSurface(fill: Color.accentColor.opacity(0.13), stroke: Color.accentColor.opacity(0.32)))
                }
            }

            if !remainingPresets.isEmpty {
                FlowChipRow(spacing: 5) {
                    Text(L("快速添加")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
                    ForEach(remainingPresets, id: \.self) { sec in
                        Button("+ \(label(for: sec))") { add(sec) }
                            .buttonStyle(TickerButtonStyle(mini: true))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(L("自定义（如 12h、14d、30d）"), text: $customInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 195)
                    .onSubmit(commitCustom)
                Button(L("添加"), action: commitCustom)
                    .buttonStyle(TickerButtonStyle())
                    .disabled(parsedCustom.map { windows.contains($0) } ?? true)
            }
        }
    }

    private func commitCustom() {
        guard let sec = parseSeconds(customInput), !windows.contains(sec) else { return }
        add(sec)
        customInput = ""
    }
}
