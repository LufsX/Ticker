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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if ports.isEmpty {
                Text(L("暂无排除端口"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                FlowChipRow {
                    ForEach(ports, id: \.self) { port in
                        HStack(spacing: 4) {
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
                        .background(CapsuleSurface(fill: Color.primary.opacity(0.06), stroke: Color.primary.opacity(0.10)))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(L("输入端口号 (0–65535)"), text: $input)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 165)
                    .onSubmit(addPort)
                Button(L("添加排除"), action: addPort)
                    .buttonStyle(TickerButtonStyle())
                    .disabled(Int(input.trimmingCharacters(in: .whitespaces)).map { !(0...65535).contains($0) } ?? true)
            }
        }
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

    private func summary(for row: Entry) -> String {
        let metric = row["metric"] as? String ?? "cpu.usage"
        let op = row["op"] as? String ?? ">"
        let rawVal = row["value"]
        let valStr: String
        if metric == "mem.pressure", let text = rawVal as? String {
            switch text.lowercased() {
            case "normal": valStr = L("正常")
            case "warning": valStr = L("警告")
            case "critical": valStr = L("严重")
            default: valStr = text
            }
        } else if metric == "battery.state", let text = rawVal as? String {
            switch text.lowercased() {
            case "battery": valStr = L("使用电池")
            case "charging": valStr = L("充电中")
            case "ac": valStr = L("电源供电")
            default: valStr = text
            }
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

    var body: some View {
        let list = rules
        let ids = resolvedIDs(for: list.count)
        VStack(alignment: .leading, spacing: 8) {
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

            Button {
                var ids = resolvedIDs(for: list.count)
                ids.append(UUID())
                withAnimation(PanelMotion.reorder(reduced: reduced)) {
                    rowIDs = ids
                    let entry: Entry = ["metric": "cpu.usage", "op": ">", "value": 90.0, "for": 30.0, "action": "notify"]
                    value = list + [entry]
                }
            } label: {
                Label(L("添加告警规则"), systemImage: "plus.circle.fill")
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
        }
        .onAppear { if rowIDs.count != list.count { rowIDs = resolvedIDs(for: list.count) } }
        .onChange(of: list.count) { _, newCount in if rowIDs.count != newCount { rowIDs = resolvedIDs(for: newCount) } }
    }

    @inline(never)
    private func alertRuleCard(_ i: Int, row: Entry) -> CardBox {
        let metric = row["metric"] as? String ?? "cpu.usage"
        let isPressure = metric == "mem.pressure"
        let isBatteryState = metric == "battery.state"
        let unit = ThresholdUnit.forMetric(metric)

        return CardBox(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: Color.primary.opacity(0.08),
            hPad: 9,
            vPad: 9
        ) {
            VStack(alignment: .leading, spacing: 8) {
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

            AnyView(HStack(spacing: 6) {
                CategorizedMetricPicker(label: L("指标"), selection: Binding(
                    get: { metric },
                    set: { next in
                        mutate(at: i) { entry in
                            entry["metric"] = next
                            if next == "mem.pressure" {
                                entry["op"] = "=="
                                entry["value"] = "critical"
                            } else if next == "battery.state" {
                                entry["op"] = "=="
                                entry["value"] = "battery"
                            } else if metric != next {
                                let spec = ThresholdUnit.defaultRange(for: next)
                                entry["op"] = spec.direction == .below ? "<" : ">"
                                entry["value"] = spec.high
                            }
                        }
                    }
                ))
                .frame(maxWidth: 165)

                Picker(L("条件"), selection: Binding(
                    get: { row["op"] as? String ?? ">" },
                    set: { op in mutate(at: i) { $0["op"] = op } }
                )) {
                    ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 62)

                if isPressure {
                    Picker(L("等级"), selection: Binding(
                        get: { (row["value"] as? String)?.lowercased() ?? "critical" },
                        set: { level in mutate(at: i) { $0["value"] = level } }
                    )) {
                        Text(L("正常")).tag("normal")
                        Text(L("警告")).tag("warning")
                        Text(L("严重")).tag("critical")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                } else if isBatteryState {
                    Picker(L("状态"), selection: Binding(
                        get: { (row["value"] as? String)?.lowercased() ?? "battery" },
                        set: { st in mutate(at: i) { $0["value"] = st } }
                    )) {
                        Text(L("电池")).tag("battery")
                        Text(L("充电")).tag("charging")
                        Text(L("电源")).tag("ac")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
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

            AnyView(HStack(spacing: 6) {
                Text(L("持续时间"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                let durBinding = Binding<Double>(
                    get: { row["for"] as? Double ?? 0 },
                    set: { next in mutate(at: i) { $0["for"] = max(0, next) } }
                )
                DoubleTextField(placeholder: "0", value: durBinding, width: 58)
                Stepper("", value: durBinding, in: 0...3600, step: 5)
                    .labelsHidden()
                Text(L("秒（0 表示立即触发）"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            })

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

                Toggle(L("恢复通知"), isOn: Binding(
                    get: { row["notifyRecovery"] as? Bool ?? false },
                    set: { on in mutate(at: i) { if on { $0["notifyRecovery"] = true } else { $0.removeValue(forKey: "notifyRecovery") } } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)

                Toggle(L("提示音"), isOn: Binding(
                    get: { row["sound"] as? Bool ?? false },
                    set: { on in mutate(at: i) { if on { $0["sound"] = true } else { $0.removeValue(forKey: "sound") } } }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Spacer(minLength: 0)
            })
        }
        }
    }
}
