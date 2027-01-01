import SwiftUI

// MARK: - Excluded Ports Chip Editor

struct ExcludedPortsEditor: View {
    @Binding var value: Any
    @ViewState private var input = ""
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
        erasedVStack(alignment: .leading, spacing: 8) {
            if ports.isEmpty {
                uiCaption(L("暂无排除端口"))
            } else {
                FlowChipRow {
                    ForEach(ports, id: \.self) { port in
                        RemovableChipPill(title: ":\(port)") { removePort(port) }
                    }
                }
            }

            addPortBar
        }
    }

    @inline(never)
    private var addPortBar: AnyView {
        erasedHStack(spacing: 6) {
            TextField(L("端口号 (0–65535)"), text: $input)
                .tickerTextField()
                .frame(width: 165)
                .onSubmit(addPort)
            ActionButton(title: L("添加"), action: addPort)
                .erasedDisabled(Int(input.trimmingCharacters(in: .whitespaces)).map { !(0...65535).contains($0) } ?? true)
        }
    }
}

// MARK: - Alerts Rule Cards Editor

struct AlertsEditor: View {
    @Binding var value: Any
    var savedPresetNames: [String] = []
    private let commandAuth = AlertCommandAuthorization.shared
    @ViewState private var rowIDs: [UUID] = []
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
        var ids = rowIDs
        guard StableRowList.remove(&copy, ids: &ids, at: i) != nil else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            value = copy
        }
    }

    @inline(never)
    private func summary(for row: Entry) -> String {
        let metric = row.string("metric") ?? "cpu.usage"
        let op = row.string("op") ?? ">"
        let valStr = DiscreteMetricSpec.formatValue(metric: metric, rawValue: row["value"], longLabels: true)
        let duration = Int((row["for"] as? Double ?? 0).rounded())
        return L10n.alertSummary(metricName: MetricFormat.label(metric).name, op: op, value: valStr, durationSeconds: duration)
    }

    @inline(never)
    private func addRule(to list: [Entry]) {
        var copy = list
        var ids = rowIDs
        let entry: Entry = ["metric": "cpu.usage", "op": ">", "value": 90.0, "for": 30.0, "action": "notify"]
        StableRowList.append(&copy, ids: &ids, item: entry)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            value = copy
        }
    }

    @inline(never)
    private func setAlertMetric(at i: Int, from metric: String, to next: String) {
        mutate(at: i) { entry in
            entry["metric"] = next
            if DiscreteMetricSpec.spec(for: next) != nil || metric != next {
                let cond = DiscreteMetricSpec.defaultCondition(for: next, forRunner: false)
                entry["op"] = cond.op
                entry["value"] = cond.value
            }
        }
    }

    @inline(never)
    var body: AnyView {
        let list = rules
        let ids = resolvedIDs(for: list.count)
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            AlertMuteControlBar()

            if list.isEmpty {
                EmptyStateView(
                    icon: "bell.slash",
                    title: L("暂无告警规则"),
                    detail: L("指标超出设定值时发送通知或触发联动动作")
                )
            } else {
                ForEach(list.indices, id: \.self) { i in
                    alertRuleCard(i, row: list[i])
                        .id(ids[i])
                }
            }

            ActionButton(title: L("添加规则"), icon: "plus.circle.fill", prominent: true) {
                addRule(to: list)
            }

            SettingsDivider()

            SwitchRow(
                title: L("允许本机执行告警命令"),
                detail: L("以当前用户身份经 zsh 执行（仅保存于本机，不随配置导出或导入）"),
                isOn: Binding(
                    get: { commandAuth.isEnabled },
                    set: { enabled in
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            commandAuth.setEnabled(enabled)
                        }
                    }
                )
            )

            SettingsDivider()

            AlertHistorySection()
        }
        .onAppear { if rowIDs.count != list.count { rowIDs = resolvedIDs(for: list.count) } }
        .onChange(of: list.count) { _, newCount in if rowIDs.count != newCount { rowIDs = resolvedIDs(for: newCount) } })
    }

    @inline(never)
    private func discreteValuePicker(at i: Int, metric: String, current: String?) -> AnyView? {
        guard let spec = DiscreteMetricSpec.spec(for: metric) else { return nil }
        let picker = Picker(spec.pickerLabel, selection: Binding(
            get: { current?.lowercased() ?? spec.alertDefault },
            set: { next in mutate(at: i) { $0["value"] = next } }
        )) {
            ForEach(spec.shortChoices, id: \.0) { tag, title in Text(title).tag(tag) }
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
    private func alertRuleCard(_ i: Int, row: Entry) -> AnyView {
        let metric = row.string("metric") ?? "cpu.usage"
        let unit = ThresholdUnit.forMetric(metric)

        return CardBox(
            erasedRadius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: primaryInk(0.08),
            hPad: 9,
            vPad: 9,
            content: erasedVStack(alignment: .leading, spacing: 8) {
                alertCardHeader(i, row: row)
                alertConditionRow(i, metric: metric, unit: unit, row: row)
                alertActionRow(i, row: row)
                alertDurationRow(i, row: row)
                alertOptionsRow(i, row: row)
            }
        )
    }

    @inline(never)
    private func alertCardHeader(_ i: Int, row: Entry) -> AnyView {
        let action = row.string("action") ?? "notify"
        let (icon, tint): (String, Color) = switch action {
        case "preset": ("menubar.rectangle", .accentColor)
        case "awake": ("cup.and.saucer.fill", .orange)
        case "command": ("terminal.fill", .teal)
        default: ("bell.badge.fill", .orange)
        }
        return erasedHStack(spacing: 6) {
            uiIcon(icon, size: 11, color: tint)
                .contentTransition(reduced ? .identity : .symbolEffect(.replace))
            uiText(summary(for: row), size: 11.5, weight: .medium, lineLimit: 2)
            Spacer()
            EditorIconButton(systemName: "trash", help: L("删除规则"), destructive: true) { remove(at: i) }
        }
        .erasedMotion(.quick, reduced: reduced, value: action)
    }

    private static var awakeChoices: [(id: String, title: String)] {
        [
            ("on", L("开启保持唤醒")),
            ("display", L("开启（含亮屏）")),
            ("15m", L("开启 15 分钟")),
            ("30m", L("开启 30 分钟")),
            ("60m", L("开启 1 小时")),
            ("2h", L("开启 2 小时")),
            ("off", L("关闭保持唤醒"))
        ]
    }

    @inline(never)
    private func setAlertAction(at i: Int, to next: String) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            mutate(at: i) { entry in
                let previous = entry.string("action") ?? "notify"
                entry["action"] = next
                guard previous != next else { return }
                switch next {
                case "notify":
                    entry.removeValue(forKey: "target")
                case "preset":
                    entry["target"] = savedPresetNames.first ?? MenuBarPreset.allCases.first?.rawValue ?? "compact"
                case "awake":
                    entry["target"] = "on"
                case "command":
                    entry["target"] = ""
                default:
                    break
                }
            }
        }
    }

    @inline(never)
    private func alertActionRow(_ i: Int, row: Entry) -> AnyView {
        let action = row.string("action") ?? "notify"
        let target = row.string("target") ?? ""
        let actionChoices: [(String, String)] = [
            ("notify", L("发送通知")),
            ("preset", L("切换预设")),
            ("awake", L("保持唤醒")),
            ("command", L("执行命令"))
        ]
        return erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 6) {
                uiText(L("触发动作"), size: 11, style: .secondary)
                Picker(L("触发动作"), selection: Binding(
                    get: { action },
                    set: { setAlertAction(at: i, to: $0) }
                )) {
                    ForEach(actionChoices, id: \.0) { id, label in
                        Text(label).tag(id)
                    }
                }
                .labelsHidden()
                .frame(width: 112)

                if action == "preset" {
                    let validSaved = savedPresetNames
                    let validBuiltins = MenuBarPreset.allCases
                    let presetKnown = validSaved.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame })
                        || validBuiltins.contains(where: { $0.rawValue.caseInsensitiveCompare(target) == .orderedSame || $0.title == target })
                    let presetChoices: [(String, String)] = {
                        var list: [(String, String)] = validSaved.map { ($0, $0) }
                        for builtin in validBuiltins {
                            list.append((builtin.rawValue, builtin.title))
                        }
                        if !target.isEmpty && !presetKnown {
                            list.insert((target, L("%@（不存在）", target)), at: 0)
                        }
                        return list
                    }()
                    Picker(L("目标预设"), selection: Binding(
                        get: { target.isEmpty ? (presetChoices.first?.0 ?? "") : target },
                        set: { next in mutate(at: i) { $0["target"] = next } }
                    )) {
                        ForEach(presetChoices, id: \.0) { id, label in
                            Text(label).tag(id)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 110, maxWidth: 170)
                    .erasedTransition(.badge, reduced: reduced)
                    if !target.isEmpty && !presetKnown {
                        uiIcon("exclamationmark.triangle.fill", size: 11, color: .orange)
                            .erasedTransition(.badge, reduced: reduced)
                            .erasedHelp(L("未找到对应预设，触发时将被跳过"))
                    }
                } else if action == "awake" {
                    let choices = Self.awakeChoices
                    let normalized = target.lowercased() == "1h" ? "60m" : target.lowercased()
                    Picker(L("唤醒模式"), selection: Binding(
                        get: { choices.contains(where: { $0.id == normalized }) ? normalized : "on" },
                        set: { next in mutate(at: i) { $0["target"] = next } }
                    )) {
                        ForEach(choices, id: \.id) { choice in
                            Text(choice.title).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .frame(minWidth: 120, maxWidth: 170)
                    .erasedTransition(.badge, reduced: reduced)
                }
                Spacer(minLength: 0)
            }

            if action == "command" {
                let trimmedCmd = target.trimmingCharacters(in: .whitespacesAndNewlines)
                let approved = trimmedCmd.isEmpty || commandAuth.isCommandApproved(trimmedCmd)
                erasedVStack(alignment: .leading, spacing: 6) {
                    TextField(L("例如：shortcuts run \"降温模式\""), text: Binding(
                        get: { target },
                        set: { next in mutate(at: i) { $0["target"] = next } }
                    ))
                    .font(.system(size: 11, design: .monospaced))
                    .tickerTextField()
                    .erasedHelp(L("以当前用户身份经 zsh 执行，自动传入 TICKER_ALERT_METRIC / VALUE / OP / THRESHOLD（超时 15 秒终止命令进程组）"))

                    if !commandAuth.isEnabled {
                        erasedHStack(spacing: 6) {
                            uiIcon("exclamationmark.shield.fill", size: 10.5, color: .orange)
                            uiText(L("需先开启下方「允许本机执行告警命令」才会生效"), size: 10.5, color: .orange)
                            Spacer(minLength: 4)
                            ActionButton(title: L("立即开启"), mini: true) {
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    commandAuth.setEnabled(true, approving: trimmedCmd.isEmpty ? [] : [trimmedCmd])
                                }
                            }
                        }
                        .erasedTransition(.badge, reduced: reduced)
                    } else if !approved {
                        erasedHStack(spacing: 6) {
                            uiIcon("lock.shield", size: 10.5, color: .orange)
                            uiText(L("该命令尚未经本机确认授权（点击信任后生效）"), size: 10.5, color: .orange)
                            Spacer(minLength: 4)
                            ActionButton(title: L("信任此命令"), mini: true) {
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    commandAuth.approve(commands: [trimmedCmd])
                                }
                            }
                        }
                        .erasedTransition(.badge, reduced: reduced)
                    }
                }
                .erasedTransition(.badge, reduced: reduced)
                .erasedMotion(.quick, reduced: reduced, value: (commandAuth.isEnabled ? 2 : 0) | (approved ? 1 : 0))
            }
        }
        .erasedMotion(.snappy, reduced: reduced, value: action)
    }

    @inline(never)
    private func alertConditionRow(_ i: Int, metric: String, unit: ThresholdUnit, row: Entry) -> AnyView {
        erasedHStack(spacing: 6) {
            CategorizedMetricPicker(label: L("指标"), selection: Binding(
                get: { metric },
                set: { setAlertMetric(at: i, from: metric, to: $0) }
            ))
            .frame(maxWidth: 165)

            MetricOperatorPicker(selection: Binding(
                get: { row.string("op") ?? ">" },
                set: { op in mutate(at: i) { $0["op"] = op } }
            ))

            if let picker = discreteValuePicker(at: i, metric: metric, current: row.string("value")) {
                picker
            } else {
                DoubleTextField(
                    placeholder: L("触发值"),
                    value: Binding(
                        get: { (row.draftNumber("value") ?? 85) / unit.scale },
                        set: { next in mutate(at: i) { $0["value"] = next * unit.scale } }
                    ),
                    width: 72
                )
                if !unit.label.isEmpty {
                    uiCaption(unit.label)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @inline(never)
    private func alertDurationRow(_ i: Int, row: Entry) -> AnyView {
        erasedHStack(spacing: 6) {
            uiText(L("持续时间"), size: 11, style: .secondary)
            SettingsDurationControls(
                value: Binding(
                    get: { row["for"] as? Double ?? 0 },
                    set: { next in mutate(at: i) { $0["for"] = max(0, next) } }
                ),
                fieldWidth: 58,
                hint: L("秒（0 = 立即）"),
                smallHint: false,
                spacing: 6
            )
        }
    }

    @inline(never)
    private func alertOptionsRow(_ i: Int, row: Entry) -> AnyView {
        erasedHStack(spacing: 10) {
            erasedHStack(spacing: 4) {
                uiText(L("冷却"), size: 11, style: .secondary)
                DoubleTextField(placeholder: "0", value: Binding(
                    get: { row["cooldown"] as? Double ?? 0 },
                    set: { next in
                        mutate(at: i) { entry in
                            let v = min(86400, max(0, next))
                            if v > 0 { entry["cooldown"] = v } else { entry.removeValue(forKey: "cooldown") }
                        }
                    }
                ), width: 50)
                uiCaption(L("秒"), style: .tertiary)
            }
            .erasedHelp(L("重复提醒间隔秒数（0 = 仅提醒一次）"))

            boolToggle(L("恢复通知"), key: "notifyRecovery", at: i, row: row)
            if (row.string("action") ?? "notify") == "notify" {
                boolToggle(L("提示音"), key: "sound", at: i, row: row)
            }
            Spacer(minLength: 0)
        }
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
            fill: muted ? Color.orange.opacity(0.09) : primaryInk(0.035),
            stroke: muted ? Color.orange.opacity(0.32) : primaryInk(0.08),
            hPad: 9,
            vPad: 7,
            content: erasedHStack(spacing: 6) {
                uiIcon(muted ? "bell.slash.fill" : "bell.fill", size: 11, weight: .semibold, color: muted ? .orange : .secondary)

                uiText(muted ? L("通知已静音 · 剩余 %@", L10n.duration(remaining)) : L("静音通知"), size: 11, weight: .medium, color: muted ? .primary : .secondary, monospacedDigit: true, lineLimit: 1)
                    .erasedHelp(L("仅静音系统通知弹窗，不影响预设/唤醒/命令联动动作"))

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
                    .erasedTransition(.badge, reduced: reduced)
                }
            }
            .erasedMotion(.quick, reduced: reduced, value: muted)
        )
        .onAppear { center.setMuteControlVisible(true) }
        .onDisappear { center.setMuteControlVisible(false) })
    }
}

private struct AlertHistorySection: View {
    private let center = AlertCenter.shared
    @ViewState private var expanded = false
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
        return erasedVStack(alignment: .leading, spacing: 0) {
            historyHeader(recordsCount: records.count)
            StagedDisclosure(isExpanded: expanded) {
                historyListView(records)
            }
        }
    }

    @inline(never)
    private func historyHeader(recordsCount: Int) -> AnyView {
        let isEmpty = recordsCount == 0
        return erasedHStack(spacing: 6) {
            erasedPlainButton(action: toggleExpanded) {
                erasedHStack(spacing: 5) {
                    uiIcon("clock.arrow.circlepath", size: 10.5, weight: .medium, style: .secondary)
                    uiText(L("最近记录"), size: 11.5, weight: .semibold)
                    StatusPill(text: "\(recordsCount)", color: isEmpty ? .secondary : .orange)
                    Spacer(minLength: 4)
                }
                .erasedContentRect()
            }

            if !isEmpty {
                ActionButton(title: L("清空"), icon: "trash", mini: true, destructive: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { center.clearHistory() }
                }
                .erasedTransition(.badge, reduced: reduced)
            }

            erasedPlainButton(action: toggleExpanded) {
                SettingsChevron(expanded: expanded, size: 9.5, width: 18, height: 18)
                    .erasedContentRect()
            }
        }
        .erasedMotion(.micro, reduced: reduced, value: isEmpty)
    }

    @inline(never)
    private func historyListView(_ records: [AlertHistoryEntry]) -> AnyView {
        guard !records.isEmpty else {
            return uiCaption(L("暂无告警记录"))
                .erasedPadding(.top, 6)
        }
        let rows = erasedVStack(alignment: .leading, spacing: 5) {
            ForEach(records) { historyRow($0) }
        }
        if records.count > 4 {
            return ScrollView { rows.erasedFlexFrame(maxWidth: .infinity, alignment: .leading) }
                .erasedFlexFrame(maxHeight: 200)
                .erasedPadding(.top, 7)
        }
        return rows.erasedPadding(.top, 7)
    }

    @inline(never)
    private func historyRow(_ entry: AlertHistoryEntry) -> AnyView {
        let ts = (Calendar.current.isDateInToday(entry.timestamp) ? Self.timeFormatter : Self.dateTimeFormatter).string(from: entry.timestamp)
        return CardBox(
            erasedRadius: 7,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.45),
            stroke: primaryInk(0.065),
            hPad: 8,
            vPad: 6,
            content: erasedHStack(alignment: .top, spacing: 7) {
                uiIcon(entry.isRecovery ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", size: 10.5, color: entry.isRecovery ? .green : .orange)
                    .erasedPadding(.top, 1.5)
                erasedVStack(alignment: .leading, spacing: 2) {
                    erasedHStack(spacing: 6) {
                        uiText(entry.title, size: 11, weight: .semibold, lineLimit: 1)
                        Spacer(minLength: 4)
                        uiText(ts, size: 10, design: .monospaced, style: .tertiary)
                    }
                    if !entry.body.isEmpty {
                        uiText(entry.body, size: 10.5, style: .secondary, lineLimit: 2)
                    }
                }
            }
        )
    }
}
