import SwiftUI

// MARK: - Excluded Ports Chip Editor

struct ExcludedPortsEditor: View {
    @Binding var value: Any
    @State private var input = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var ports: [Int] { value as? [Int] ?? [] }

    private func addPort() {
        guard let port = Int(input.trimmingCharacters(in: .whitespaces)), (0...65535).contains(port) else { return }
        if !ports.contains(port) {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                value = (ports + [port]).sorted()
            }
        }
        input = ""
    }

    private func removePort(_ port: Int) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = ports.filter { $0 != port }
        }
    }

    @inline(never)
    var body: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 8) {
            if ports.isEmpty {
                Text(L("暂无排除端口"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                FlowChipRow {
                    ForEach(ports, id: \.self) { port in
                        portChip(port)
                    }
                }
            }

            addPortBar
        })
    }

    @inline(never)
    private func portChip(_ port: Int) -> AnyView {
        AnyView(HStack(spacing: 4) {
            Text(":\(port)")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            Button { removePort(port) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(CapsuleSurface(fill: Color.primary.opacity(0.06), stroke: Color.primary.opacity(0.10))))
    }

    @inline(never)
    private var addPortBar: AnyView {
        AnyView(HStack(spacing: 6) {
            TextField(L("输入端口号 (0–65535)"), text: $input)
                .textFieldStyle(.roundedBorder)
                .frame(width: 165)
                .onSubmit(addPort)
            ActionButton(title: L("添加排除"), action: addPort)
                .disabled(Int(input.trimmingCharacters(in: .whitespaces)).map { !(0...65535).contains($0) } ?? true)
        })
    }
}

// MARK: - Alerts Rule Cards Editor

struct AlertsEditor: View {
    @Binding var value: Any
    @State private var rowIDs: [UUID] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private var rules: [Entry] { value as? [Entry] ?? [] }

    private func resolvedIDs(for count: Int) -> [UUID] {
        syncStableUUIDs(rowIDs, count: count)
    }

    private func mutate(at i: Int, _ body: (inout Entry) -> Void) {
        var copy = rules
        guard copy.indices.contains(i) else { return }
        body(&copy[i])
        value = copy
    }

    private func remove(at i: Int) {
        var copy = rules
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(i) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.remove(at: i)
            ids.remove(at: i)
            rowIDs = ids
            value = copy
        }
    }

    @inline(never)
    private func discreteValueLabel(metric: String, raw: String) -> String? {
        let key = raw.lowercased()
        switch metric {
        case "mem.pressure":
            switch key {
            case "normal": return L("正常")
            case "warning": return L("警告")
            case "critical": return L("严重")
            default: return raw
            }
        case "battery.state":
            switch key {
            case "battery": return L("使用电池")
            case "charging": return L("充电中")
            case "ac": return L("电源供电")
            default: return raw
            }
        case "thermal.state":
            switch key {
            case "nominal": return L("正常")
            case "fair": return L("轻度")
            case "serious": return L("严重")
            case "critical": return L("临界")
            default: return raw
            }
        default: return nil
        }
    }

    @inline(never)
    private func summary(for row: Entry) -> String {
        let metric = row["metric"] as? String ?? "cpu.usage"
        let op = row["op"] as? String ?? ">"
        let rawVal = row["value"]
        let valStr: String
        if let text = rawVal as? String, let mapped = discreteValueLabel(metric: metric, raw: text) {
            valStr = mapped
        } else if let num = (rawVal as? NSNumber)?.doubleValue {
            let unit = ThresholdUnit.forMetric(metric)
            let numText = cleanNumberString(num / unit.scale)
            valStr = unit.label.isEmpty ? numText : "\(numText) \(unit.label)"
        } else {
            let unit = ThresholdUnit.forMetric(metric)
            valStr = "\(rawVal ?? "")\(unit.label.isEmpty ? "" : " " + unit.label)"
        }
        let duration = Int((row["for"] as? Double ?? 0).rounded())
        return L10n.alertSummary(metricName: MetricFormat.label(metric).name, op: op, value: valStr, durationSeconds: duration)
    }

    @inline(never)
    private func addRule(to list: [Entry]) {
        var ids = resolvedIDs(for: list.count)
        ids.append(UUID())
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            let entry: Entry = ["metric": "cpu.usage", "op": ">", "value": 90.0, "for": 30.0, "action": "notify"]
            value = list + [entry]
        }
    }

    @inline(never)
    private func setAlertMetric(at i: Int, from metric: String, to next: String) {
        mutate(at: i) { entry in
            entry["metric"] = next
            if next == "mem.pressure" { entry["op"] = "=="; entry["value"] = "critical" }
            else if next == "battery.state" { entry["op"] = "=="; entry["value"] = "battery" }
            else if next == "thermal.state" { entry["op"] = ">="; entry["value"] = "serious" }
            else if metric != next {
                let spec = ThresholdUnit.defaultRange(for: next)
                entry["op"] = spec.direction == .below ? "<" : ">"
                entry["value"] = spec.high
            }
        }
    }

    @inline(never)
    var body: AnyView {
        let list = rules
        let ids = resolvedIDs(for: list.count)
        return AnyView(AnyView(VStack(alignment: .leading, spacing: 8) {
            AlertMuteControlBar()

            if list.isEmpty {
                EmptyStateView(
                    icon: "bell.slash",
                    title: L("尚未设置告警规则"),
                    detail: L("当 CPU、温度或内存压力超过阈值时自动发出系统通知")
                )
            } else {
                ForEach(list.indices, id: \.self) { i in
                    alertRuleCard(i, row: list[i])
                        .id(ids[i])
                }
            }

            ActionButton(title: L("添加告警规则"), icon: "plus.circle.fill", prominent: true) {
                addRule(to: list)
            }

            SettingsDivider()

            AlertHistorySection()
        })
        .onAppear { if rowIDs.count != list.count { rowIDs = resolvedIDs(for: list.count) } }
        .onChange(of: list.count) { _, newCount in if rowIDs.count != newCount { rowIDs = resolvedIDs(for: newCount) } })
    }

    @inline(never)
    private func discreteValuePicker(at i: Int, metric: String, current: String?) -> AnyView? {
        let spec: (label: String, fallback: String, segmented: Bool, options: [(String, String)])
        switch metric {
        case "mem.pressure":
            spec = (L("等级"), "critical", true, [("normal", L("正常")), ("warning", L("警告")), ("critical", L("严重"))])
        case "battery.state":
            spec = (L("状态"), "battery", true, [("battery", L("电池")), ("charging", L("充电")), ("ac", L("电源"))])
        case "thermal.state":
            spec = (L("温控"), "serious", false, [("nominal", L("正常")), ("fair", L("轻度")), ("serious", L("严重")), ("critical", L("临界"))])
        default:
            return nil
        }
        let picker = Picker(spec.label, selection: Binding(
            get: { current?.lowercased() ?? spec.fallback },
            set: { next in mutate(at: i) { $0["value"] = next } }
        )) {
            ForEach(spec.options, id: \.0) { tag, title in Text(title).tag(tag) }
        }
        .labelsHidden()
        return spec.segmented
            ? AnyView(picker.pickerStyle(.segmented))
            : AnyView(picker.frame(minWidth: 82, maxWidth: 120))
    }

    @inline(never)
    private func boolToggle(_ title: String, key: String, at i: Int, row: Entry) -> AnyView {
        AnyView(Toggle(title, isOn: Binding(
            get: { row[key] as? Bool ?? false },
            set: { on in mutate(at: i) { if on { $0[key] = true } else { $0.removeValue(forKey: key) } } }
        ))
        .toggleStyle(.checkbox)
        .controlSize(.small))
    }

    @inline(never)
    private func alertRuleCard(_ i: Int, row: Entry) -> CardBox {
        let metric = row["metric"] as? String ?? "cpu.usage"
        let unit = ThresholdUnit.forMetric(metric)

        return CardBox(
            erasedRadius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: Color.primary.opacity(0.08),
            hPad: 9,
            vPad: 9,
            content: AnyView(VStack(alignment: .leading, spacing: 8) {
                alertCardHeader(i, row: row)
                alertConditionRow(i, metric: metric, unit: unit, row: row)
                alertDurationRow(i, row: row)
                alertOptionsRow(i, row: row)
            })
        )
    }

    @inline(never)
    private func alertCardHeader(_ i: Int, row: Entry) -> AnyView {
        AnyView(HStack(spacing: 6) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(summary(for: row))
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(2)
            Spacer()
            Button(role: .destructive) { remove(at: i) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help(L("删除规则"))
        })
    }

    @inline(never)
    private func alertConditionRow(_ i: Int, metric: String, unit: ThresholdUnit, row: Entry) -> AnyView {
        AnyView(HStack(spacing: 6) {
            CategorizedMetricPicker(label: L("指标"), selection: Binding(
                get: { metric },
                set: { setAlertMetric(at: i, from: metric, to: $0) }
            ))
            .frame(maxWidth: 165)

            MetricOperatorPicker(selection: Binding(
                get: { row["op"] as? String ?? ">" },
                set: { op in mutate(at: i) { $0["op"] = op } }
            ))

            if let picker = discreteValuePicker(at: i, metric: metric, current: row["value"] as? String) {
                picker
            } else {
                DoubleTextField(
                    placeholder: L("触发值"),
                    value: Binding(
                        get: { ((row["value"] as? NSNumber)?.doubleValue ?? 85) / unit.scale },
                        set: { next in mutate(at: i) { $0["value"] = next * unit.scale } }
                    ),
                    width: 72
                )
                if !unit.label.isEmpty {
                    Text(unit.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        })
    }

    @inline(never)
    private func alertDurationRow(_ i: Int, row: Entry) -> AnyView {
        AnyView(HStack(spacing: 6) {
            Text(L("持续时间"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            SettingsDurationControls(
                value: Binding(
                    get: { row["for"] as? Double ?? 0 },
                    set: { next in mutate(at: i) { $0["for"] = max(0, next) } }
                ),
                fieldWidth: 58,
                hint: L("秒（0 表示立即触发）"),
                hintFont: .caption,
                spacing: 6
            )
        })
    }

    @inline(never)
    private func alertOptionsRow(_ i: Int, row: Entry) -> AnyView {
        AnyView(HStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(L("冷却"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                DoubleTextField(placeholder: "0", value: Binding(
                    get: { row["cooldown"] as? Double ?? 0 },
                    set: { next in
                        mutate(at: i) { entry in
                            let v = min(86400, max(0, next))
                            if v > 0 { entry["cooldown"] = v } else { entry.removeValue(forKey: "cooldown") }
                        }
                    }
                ), width: 50)
                Text(L("秒"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .help(L("持续满足条件时重复提醒的冷却秒数（0 表示仅提醒一次）"))

            boolToggle(L("恢复通知"), key: "notifyRecovery", at: i, row: row)
            boolToggle(L("提示音"), key: "sound", at: i, row: row)
            Spacer(minLength: 0)
        })
    }
}

private struct AlertMuteControlBar: View {
    private let center = AlertCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let remaining = center.displayedMuteSeconds
        let muted = remaining > 0
        return AnyView(CardBox(
            erasedRadius: 8,
            fill: muted ? Color.orange.opacity(0.09) : Color.primary.opacity(0.035),
            stroke: muted ? Color.orange.opacity(0.32) : Color.primary.opacity(0.08),
            hPad: 9,
            vPad: 7,
            content: AnyView(HStack(spacing: 6) {
                Image(systemName: muted ? "bell.slash.fill" : "bell.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(muted ? Color.orange : Color.secondary)

                Text(muted ? L("临时静音中 · 剩余 %@", L10n.duration(remaining)) : L("临时静音"))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(muted ? Color.primary : Color.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                ForEach([1800, 3600], id: \.self) { secs in
                    ActionButton(title: L10n.duration(secs), mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { center.mute(for: Double(secs)) }
                    }
                }
                if muted {
                    ActionButton(title: L("取消静音"), mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { center.unmute() }
                    }
                    .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .animation(PanelMotion.quick(reduced: reduced), value: muted))
        )
        .onAppear { center.setMuteControlVisible(true) }
        .onDisappear { center.setMuteControlVisible(false) })
    }
}

private struct AlertHistorySection: View {
    private let center = AlertCenter.shared
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .medium
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private func toggleExpanded() {
        withAnimation(PanelMotion.snappy(reduced: reduced)) { expanded.toggle() }
    }

    @inline(never)
    var body: AnyView {
        let records = center.records
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            historyHeader(recordsCount: records.count)
            StagedDisclosure(isExpanded: expanded) {
                historyListView(records)
            }
        })
    }

    @inline(never)
    private func historyHeader(recordsCount: Int) -> AnyView {
        let isEmpty = recordsCount == 0
        return AnyView(HStack(spacing: 6) {
            Button(action: toggleExpanded) {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("最近告警记录"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    StatusPill(text: "\(recordsCount)", color: isEmpty ? .secondary : .orange)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isEmpty {
                ActionButton(title: L("清空"), icon: "trash", mini: true, destructive: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { center.clearHistory() }
                }
                .transition(PanelMotion.badge(reduced: reduced))
            }

            Button(action: toggleExpanded) {
                SettingsChevron(expanded: expanded, size: 9.5, width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .animation(PanelMotion.micro(reduced: reduced), value: isEmpty))
    }

    @inline(never)
    private func historyListView(_ records: [AlertHistoryEntry]) -> AnyView {
        guard !records.isEmpty else {
            return AnyView(Text(L("暂无告警记录"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6))
        }
        let rows = VStack(alignment: .leading, spacing: 5) {
            ForEach(records) { historyRow($0) }
        }
        if records.count > 4 {
            return AnyView(ScrollView { rows.frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 200)
                .padding(.top, 7))
        }
        return AnyView(rows.padding(.top, 7))
    }

    @inline(never)
    private func historyRow(_ entry: AlertHistoryEntry) -> AnyView {
        let ts = (Calendar.current.isDateInToday(entry.timestamp) ? Self.timeFormatter : Self.dateTimeFormatter).string(from: entry.timestamp)
        return AnyView(CardBox(
            erasedRadius: 7,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.45),
            stroke: Color.primary.opacity(0.065),
            hPad: 8,
            vPad: 6,
            content: AnyView(HStack(alignment: .top, spacing: 7) {
                Image(systemName: entry.isRecovery ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(entry.isRecovery ? Color.green : Color.orange)
                    .padding(.top, 1.5)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(ts)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if !entry.body.isEmpty {
                        Text(entry.body)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            })
        ))
    }
}
