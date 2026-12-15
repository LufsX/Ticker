import AppKit
import SwiftUI

// MARK: - Rich Thresholds Editor

struct ThresholdsEditor: View {
    @Binding var value: Any
    @State private var newMetric = "temp.cpu"
    @State private var expandedMetric: String?
    @State private var hoveredMetric: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private static let stopPalette = ["#34C759", "#FFD60A", "#FF9F0A", "#FF453A", "#BF5AF2", "#0A84FF", "#5AC8FA", "#FFFFFF"]
    private static let preferredMetrics: [String] = [
        "temp.cpu", "cpu.usage", "mem.pct", "gpu.usage", "temp.gpu",
        "power.total", "battery.pct", "net.down", "net.up", "disk.free",
        "fan.rpm", "swap.used", "gpu.mem.inUse", "battery.temp", "disk.io",
    ]

    private var rules: [String: Entry] { value as? [String: Entry] ?? [:] }
    private func write(_ next: [String: Entry]) { value = next }

    private func nextMetric(in existing: [String: Entry], prefer current: String? = nil) -> String {
        nextAvailableMetric(preferred: Self.preferredMetrics, excluding: Set(existing.keys), prefer: current, fallback: "temp.cpu")
    }

    private func syncNewMetric(with existing: [String: Entry]) {
        let next = nextMetric(in: existing, prefer: newMetric)
        if next != newMetric { newMetric = next }
    }

    private func updateRule(_ metric: String, _ body: (inout Entry) -> Void) {
        var copy = rules
        guard var rule = copy[metric] else { return }
        body(&rule)
        copy[metric] = rule
        write(copy)
    }

    @inline(never)
    private func editRule(_ metric: String, _ edit: (inout ThresholdDraftRule) -> Void) {
        updateRule(metric) { entry in
            var rule = ThresholdDraftRule.parse(entry)
            edit(&rule)
            rule.write(into: &entry)
        }
    }

    @inline(never)
    private func editStop(_ metric: String, at index: Int, _ edit: (inout Config.Menu.Threshold.Stop) -> Void) {
        editRule(metric) { rule in
            if rule.stops.indices.contains(index) { edit(&rule.stops[index]) }
        }
    }

    @inline(never)
    var body: AnyView {
        let current = rules
        let sortedKeys = current.keys.sorted()

        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            if sortedKeys.isEmpty {
                settingsText(L("暂无阈值规则"), font: .caption, style: .secondary)
            } else {
                ForEach(sortedKeys, id: \.self) { metric in
                    if let rule = current[metric] {
                        thresholdCard(metric: metric, rule: rule)
                            .transition(PanelMotion.card(reduced: reduced))
                    }
                }
            }

            addRuleBar(current: current)
        }
        .onAppear { syncNewMetric(with: current) }
        .onChange(of: sortedKeys) { _, _ in syncNewMetric(with: rules) })
    }

    @inline(never)
    private func addRuleBar(current: [String: Entry]) -> AnyView {
        erasedHStack(spacing: 8) {
            CategorizedMetricPicker(label: L("指标"), selection: $newMetric, includeCores: false)
                .labelsHidden()
                .frame(maxWidth: 190)
            ActionButton(title: L("添加阈值规则"), icon: "plus.circle.fill", prominent: true) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    let added = newMetric
                    var edited = current
                    edited[added] = ThresholdUnit.defaultRule(for: added)
                    write(edited)
                    expandedMetric = added
                    newMetric = nextMetric(in: edited)
                }
            }
            .disabled(current[newMetric] != nil)
        }
    }

    @inline(never)
    private static func sortStops(_ stops: inout [Config.Menu.Threshold.Stop], above: Bool) {
        guard stops.count > 1 else { return }
        for i in 1..<stops.count {
            let key = stops[i]
            var j = i - 1
            while j >= 0 && (above ? stops[j].value > key.value : stops[j].value < key.value) {
                stops[j + 1] = stops[j]
                j -= 1
            }
            stops[j + 1] = key
        }
    }

    @inline(never)
    private func thresholdCard(metric: String, rule: Entry) -> CardBox {
        let parsed = ThresholdDraftRule.parse(rule)
        let unit = ThresholdUnit.forMetric(metric)
        let expanded = expandedMetric == metric
        let isHovered = hoveredMetric == metric && !expanded
        let opSymbol = parsed.direction == .above ? "≥" : "≤"
        let displayStops = parsed.stops.map { cleanNumberString($0.value / unit.scale) }.joined(separator: " · ")
        let summary = unit.label.isEmpty ? "\(opSymbol) \(displayStops)" : "\(opSymbol) \(displayStops) \(unit.label)"
        var orderedStops = parsed.stops
        Self.sortStops(&orderedStops, above: parsed.direction == .above)
        let outOfOrder = parsed.stops.indices.contains { parsed.stops[$0].value != orderedStops[$0].value }

        return makeExpandableSettingsCard(
            expanded: expanded,
            hovered: isHovered,
            reduced: reduced,
            header: thresholdCardHeader(
                metric: metric, parsed: parsed, summary: summary,
                orderedStops: orderedStops, expanded: expanded, isHovered: isHovered
            ),
            drawer: {
                thresholdDrawer(
                    metric: metric, parsed: parsed, orderedStops: orderedStops,
                    outOfOrder: outOfOrder, unit: unit
                )
            }
        )
    }

    @inline(never)
    private func thresholdCardHeader(
        metric: String,
        parsed: ThresholdDraftRule,
        summary: String,
        orderedStops: [Config.Menu.Threshold.Stop],
        expanded: Bool,
        isHovered: Bool
    ) -> AnyView {
        AnyView(erasedHStack(spacing: 7) {
            SettingsSwitch(isOn: Binding(
                get: { parsed.enabled },
                set: { on in editRule(metric) { $0.enabled = on } }
            ))

            thresholdHeaderButton(
                metric: metric,
                parsed: parsed,
                summary: summary,
                orderedStops: orderedStops,
                expanded: expanded,
                isHovered: isHovered
            )

            EditorIconButton(systemName: "trash", help: L("移除此阈值规则"), destructive: true) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    var edited = rules
                    edited.removeValue(forKey: metric)
                    write(edited)
                    if expandedMetric == metric { expandedMetric = nil }
                    syncNewMetric(with: edited)
                }
            }
        }
        .padding(horizontal: 9, vertical: 8)
        .settingsScrollHover(metric, hovered: $hoveredMetric))
    }

    @inline(never)
    private func thresholdHeaderButton(
        metric: String,
        parsed: ThresholdDraftRule,
        summary: String,
        orderedStops: [Config.Menu.Threshold.Stop],
        expanded: Bool,
        isHovered: Bool
    ) -> AnyView {
        AnyView(Button {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedMetric = expanded ? nil : metric
            }
        } label: {
            erasedHStack(spacing: 6) {
                Circle()
                    .fill(TickerMeta.metricColor(for: metric).opacity(parsed.enabled ? 1 : 0.4))
                    .frame(width: 7, height: 7)
                erasedVStack(alignment: .leading, spacing: 1.5) {
                    erasedHStack(spacing: 5) {
                        Text(MetricFormat.label(metric).name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(parsed.enabled ? .primary : .secondary)
                            .lineLimit(1)
                        if parsed.mode == .smooth {
                            StatusPill(text: L("渐变"), color: .accentColor)
                        }
                    }
                    settingsText(summary, font: .system(size: 10, design: .monospaced), style: .secondary, lineLimit: 1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                ThresholdRampBar(baseHex: parsed.baseColor, stopColors: orderedStops.map(\.color), smooth: parsed.mode == .smooth, height: 6)
                    .equatable()
                    .frame(width: 54)
                    .opacity(parsed.enabled ? 1 : 0.4)
                SettingsChevron(
                    expanded: expanded,
                    size: 9.5,
                    color: expanded ? Color.accentColor : (isHovered ? Color.secondary : Color(nsColor: .tertiaryLabelColor))
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain))
    }

    @inline(never)
    private func thresholdDrawer(
        metric: String,
        parsed: ThresholdDraftRule,
        orderedStops: [Config.Menu.Threshold.Stop],
        outOfOrder: Bool,
        unit: ThresholdUnit
    ) -> AnyView {
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 56
        let opSymbol = parsed.direction == .above ? "≥" : "≤"

        return erasedVStack(alignment: .leading, spacing: 9) {
            ThresholdRampBar(baseHex: parsed.baseColor, stopColors: orderedStops.map(\.color), smooth: parsed.mode == .smooth, height: 8)
                .equatable()

            FormRow(L("变色条件"), width: labelWidth) {
                ChoiceChipStrip(
                    choices: [
                        ("above", L("超过阈值 (≥)")),
                        ("below", L("低于阈值 (≤)")),
                    ],
                    selection: Binding(
                        get: { parsed.direction.rawValue },
                        set: { next in
                            let dir = Config.Menu.Threshold.Direction(rawValue: next) ?? .above
                            editRule(metric) { rule in
                                rule.direction = dir
                                Self.sortStops(&rule.stops, above: dir == .above)
                            }
                        }
                    ),
                    compact: true,
                    animate: true
                )
            }

            FormRow(L("过渡效果"), width: labelWidth) {
                ChoiceChipStrip(
                    choices: [
                        ("step", L("分段切换")),
                        ("smooth", L("平滑渐变")),
                    ],
                    selection: Binding(
                        get: { parsed.mode.rawValue },
                        set: { next in
                            let mode = Config.Menu.Threshold.BlendMode(rawValue: next) ?? .step
                            editRule(metric) { $0.mode = mode }
                        }
                    ),
                    compact: true,
                    animate: true
                )
            }

            quickSchemesRow(metric: metric, labelWidth: labelWidth)
            SettingsDivider()
            baseColorRow(metric: metric, baseColor: parsed.baseColor, labelWidth: labelWidth)
            stopsSection(metric: metric, parsed: parsed, opSymbol: opSymbol, unit: unit, outOfOrder: outOfOrder)
        }
    }

    @inline(never)
    private func quickSchemesRow(metric: String, labelWidth: CGFloat) -> AnyView {
        erasedHStack(alignment: .top, spacing: 8) {
            SettingsFieldLabel(title: L("快捷配色"), width: labelWidth)
                .padding(.top, 3)
            FlowChipRow(spacing: 4) {
                ForEach(ThresholdScheme.allCases) { scheme in
                    ActionButton(title: scheme.title, mini: true) {
                        updateRule(metric) { scheme.apply(to: &$0, metric: metric) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @inline(never)
    private func baseColorRow(metric: String, baseColor: String?, labelWidth: CGFloat) -> AnyView {
        erasedHStack(spacing: 8) {
            SettingsFieldLabel(title: L("默认底色"), width: labelWidth, weight: .medium)

            if let hex = baseColor {
                ThresholdColorField(hex: hex, fallbackHex: "#34C759") { next in
                    editRule(metric) { $0.baseColor = next }
                }
                .frame(maxWidth: 145)
            } else {
                settingsText(L("跟随系统"), font: .system(size: 11), style: .tertiary)
                    .padding(horizontal: 8, vertical: 3.5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            }

            Spacer(minLength: 4)

            Button(baseColor == nil ? L("自定义颜色") : L("恢复默认")) {
                editRule(metric) { $0.baseColor = $0.baseColor == nil ? "#34C759" : nil }
            }
            .font(.system(size: 10.5))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
    }

    @inline(never)
    private func appendStop(for metric: String, unit: ThresholdUnit) {
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            editRule(metric) { rule in
                let nextStops = rule.stops
                guard nextStops.count < 8 else { return }
                let allowsNegative = metric == "battery.watt"
                let lastVal = nextStops.last?.value ?? ThresholdUnit.defaultRange(for: metric).low
                let prevVal = nextStops.count >= 2 ? nextStops[nextStops.count - 2].value : nil
                let delta: Double
                if let prevVal, abs(lastVal - prevVal) > 1e-6 {
                    delta = lastVal - prevVal
                } else {
                    let step = max(unit.scale, abs(lastVal) * 0.2)
                    delta = rule.direction == .above ? step : -step
                }
                var rawNext = lastVal + delta
                if !allowsNegative && rawNext <= 0 {
                    rawNext = lastVal > 0 ? lastVal * 0.5 : 0
                }
                let rounded = ((rawNext / unit.scale * 10).rounded() / 10) * unit.scale
                let suggested = allowsNegative ? rounded : max(0, rounded)
                let color = Self.stopPalette[nextStops.count % Self.stopPalette.count]
                rule.stops.append(.init(value: suggested, color: color))
            }
        }
    }

    @inline(never)
    private func stopsSection(
        metric: String,
        parsed: ThresholdDraftRule,
        opSymbol: String,
        unit: ThresholdUnit,
        outOfOrder: Bool
    ) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 6) {
            HStack {
                settingsText(L("阈值色档 (%d/8)", parsed.stops.count), font: .system(size: 11, weight: .medium), style: .secondary)
                Spacer()
                if outOfOrder {
                    ActionButton(title: L("按数值排序"), icon: "arrow.up.arrow.down", mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            editRule(metric) { rule in
                                Self.sortStops(&rule.stops, above: rule.direction == .above)
                            }
                        }
                    }
                }
            }

            ForEach(parsed.stops.indices, id: \.self) { idx in
                stopRow(
                    metric: metric,
                    index: idx,
                    stop: parsed.stops[idx],
                    opSymbol: opSymbol,
                    unit: unit,
                    canRemove: parsed.stops.count > 1
                )
            }

            if parsed.stops.count < 8 {
                ActionButton(title: L("添加色档"), icon: "plus", mini: true) {
                    appendStop(for: metric, unit: unit)
                }
            }
        }
    }

    @inline(never)
    private func stopRow(
        metric: String,
        index: Int,
        stop: Config.Menu.Threshold.Stop,
        opSymbol: String,
        unit: ThresholdUnit,
        canRemove: Bool
    ) -> AnyView {
        let fallbackHex = Self.stopPalette[index % Self.stopPalette.count]
        return erasedHStack(spacing: 6) {
            settingsText(opSymbol, font: .system(size: 11.5, weight: .semibold, design: .monospaced), style: .secondary)
                .frame(width: 12)

            DoubleTextField(
                placeholder: "60",
                value: Binding(
                    get: { (stop.value / unit.scale * 100).rounded() / 100 },
                    set: { displayVal in
                        editStop(metric, at: index) { $0.value = displayVal * unit.scale }
                    }
                ),
                width: 60
            )

            if !unit.label.isEmpty {
                settingsText(unit.label, font: .system(size: 10, design: .monospaced), style: .tertiary)
                    .frame(minWidth: 24, alignment: .leading)
            }

            if let hex = stop.color {
                ThresholdColorField(hex: hex, fallbackHex: fallbackHex) { next in
                    editStop(metric, at: index) { $0.color = next.isEmpty ? nil : next }
                }
                .frame(maxWidth: 132)
            } else {
                Button(L("自定义颜色")) {
                    editStop(metric, at: index) { $0.color = fallbackHex }
                }
                .font(.system(size: 10.5))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            Spacer(minLength: 2)

            if stop.color != nil {
                Button {
                    editStop(metric, at: index) { $0.color = nil }
                } label: {
                    settingsSymbol("arrow.uturn.backward", font: .system(size: 9.5), style: .secondary)
                }
                .buttonStyle(.plain)
                .help(L("恢复跟随系统"))
            }

            EditorIconButton(
                systemName: "minus.circle",
                help: L("移除此色档"),
                disabled: !canRemove,
                destructive: true
            ) {
                withAnimation(PanelMotion.quick(reduced: reduced)) {
                    editRule(metric) { rule in
                        if rule.stops.count > 1, rule.stops.indices.contains(index) {
                            rule.stops.remove(at: index)
                        }
                    }
                }
            }
        }
    }
}
