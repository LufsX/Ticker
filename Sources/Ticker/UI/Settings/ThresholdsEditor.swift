import AppKit
import SwiftUI

// MARK: - Rich Thresholds Editor

struct ThresholdsEditor: View {
    @Binding var value: Any
    @ViewState private var newMetric = "temp.cpu"
    @ViewState private var expandedMetric: String?
    @ViewState private var hoveredMetric: String?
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
    private func setStopColor(_ color: String?, metric: String, index: Int) {
        editRule(metric) { rule in
            guard rule.stops.indices.contains(index) else { return }
            rule.stops[index].color = color
        }
    }

    @inline(never)
    var body: AnyView {
        let current = rules
        let sortedKeys = current.keys.sorted()

        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            if sortedKeys.isEmpty {
                uiCaption(L("暂无阈值规则"))
            } else {
                ForEach(sortedKeys, id: \.self) { metric in
                    if let rule = current[metric] {
                        thresholdCard(metric: metric, rule: rule)
                            .erasedTransition(.card, reduced: reduced)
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
            ActionButton(title: L("添加规则"), icon: "plus.circle.fill", prominent: true) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    let added = newMetric
                    var edited = current
                    edited[added] = ThresholdUnit.defaultRule(for: added)
                    write(edited)
                    expandedMetric = added
                    newMetric = nextMetric(in: edited)
                }
            }
            .erasedDisabled(current[newMetric] != nil)
        }
    }

    private static func sortStops(_ stops: inout [Config.Menu.Threshold.Stop], above: Bool) {
        tickerInsertionSort(&stops) { above ? $0.value < $1.value : $0.value > $1.value }
    }

    @inline(never)
    private func thresholdCard(metric: String, rule: Entry) -> AnyView {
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

            EditorIconButton(systemName: "trash", help: L("删除规则"), destructive: true) {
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
        erasedPlainButton {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedMetric = expanded ? nil : metric
            }
        } label: {
            erasedHStack(spacing: 6) {
                uiDot(TickerMeta.metricColor(for: metric).opacity(parsed.enabled ? 1 : 0.4), size: 7)
                erasedVStack(alignment: .leading, spacing: 1.5) {
                    erasedHStack(spacing: 5) {
                        uiText(MetricFormat.label(metric).name, size: 12, weight: .semibold, color: parsed.enabled ? .primary : .secondary, lineLimit: 1)
                        if parsed.mode == .smooth {
                            StatusPill(text: L("渐变"), color: .accentColor)
                        }
                    }
                    uiText(summary, size: 10, design: .monospaced, style: .secondary, lineLimit: 1)
                }
                Spacer(minLength: 4)
                ThresholdRampBar(baseHex: parsed.baseColor, stopColors: orderedStops.map(\.color), smooth: parsed.mode == .smooth, height: 6)
                    .equatable()
                    .erasedFrame(width: 54)
                    .erasedOpacity(parsed.enabled ? 1 : 0.4)
                SettingsChevron(
                    expanded: expanded,
                    size: 9.5,
                    color: expanded ? Color.accentColor : (isHovered ? Color.secondary : Color(nsColor: .tertiaryLabelColor))
                )
            }
            .erasedContentRect()
        }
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
                        ("above", L("高于 (≥)")),
                        ("below", L("低于 (≤)")),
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
                .erasedPadding(.top, 3)
            FlowChipRow(spacing: 4) {
                ForEach(ThresholdScheme.allCases) { scheme in
                    ActionButton(title: scheme.title, mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            updateRule(metric) { scheme.apply(to: &$0, metric: metric) }
                        }
                    }
                }
            }
            .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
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
                .erasedFlexFrame(maxWidth: 145)
            } else {
                uiText(L("跟随系统"), size: 11, style: .tertiary)
                    .padding(horizontal: 8, vertical: 3.5)
                    .erasedRoundedFill(primaryInk(0.04), radius: 5)
            }

            Spacer(minLength: 4)

            erasedPlainButton {
                editRule(metric) { $0.baseColor = $0.baseColor == nil ? "#34C759" : nil }
            } label: {
                uiText(baseColor == nil ? L("自定义颜色") : L("恢复默认"), size: 10.5, color: .accentColor)
            }
        }
    }

    @inline(never)
    private func appendStop(for metric: String, unit: ThresholdUnit) {
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            editRule(metric) { rule in
                let nextStops = rule.stops
                guard nextStops.count < 8 else { return }
                let allowsNegative = ThresholdUnit.allowsNegative(metric)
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
            erasedHStack {
                uiText(L("色阶 (%d/8)", parsed.stops.count), size: 11, weight: .medium, style: .secondary)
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
                ActionButton(title: L("添加色阶"), icon: "plus", mini: true) {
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
            uiText(opSymbol, size: 11.5, weight: .semibold, design: .monospaced, style: .secondary)
                .erasedFrame(width: 12)

            DoubleTextField(
                placeholder: "60",
                value: Binding(
                    get: { (stop.value / unit.scale * 100).rounded() / 100 },
                    set: { displayVal in
                        editRule(metric) { rule in
                            guard rule.stops.indices.contains(index) else { return }
                            rule.stops[index].value = displayVal * unit.scale
                        }
                    }
                ),
                width: 60
            )

            if !unit.label.isEmpty {
                uiText(unit.label, size: 10, design: .monospaced, style: .tertiary)
                    .erasedFlexFrame(minWidth: 24, alignment: .leading)
            }

            if let hex = stop.color {
                ThresholdColorField(hex: hex, fallbackHex: fallbackHex) { next in
                    setStopColor(next.isEmpty ? nil : next, metric: metric, index: index)
                }
                .erasedFlexFrame(maxWidth: 132)
            } else {
                erasedPlainButton {
                    setStopColor(fallbackHex, metric: metric, index: index)
                } label: {
                    uiText(L("自定义颜色"), size: 10.5, color: .accentColor)
                }
            }

            Spacer(minLength: 2)

            if stop.color != nil {
                erasedPlainButton {
                    setStopColor(nil, metric: metric, index: index)
                } label: {
                    uiIcon("arrow.uturn.backward", size: 9.5, style: .secondary)
                }
                .erasedHelp(L("恢复跟随系统"))
            }

            EditorIconButton(
                systemName: "minus.circle",
                help: L("移除色阶"),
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
