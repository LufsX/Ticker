import AppKit
import SwiftUI

extension SettingsView {
    // MARK: Menu Bar Tab

    @inline(never)
    func menuCard(at index: Int) -> SurfaceCard {
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 64
        switch index {
        case 0:
            return sectionCard(title: L("预设"), icon: "sparkles", subtitle: L("套用常用布局，或把当前菜单栏与动态图标存为预设")) {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(L("内置布局"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(L("仅调整排版与指标"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        BuiltinMenuPresetsGrid(draft: draft)
                    }

                    SettingsDivider()

                    SavedMenuPresetsSection(draft: draft)
                }
            }
        case 1:
            return sectionCard(title: L("动态图标"), icon: "figure.run", subtitle: L("按系统状态自动切换图标、动作与速度，支持 GIF 与动画宠物包")) {
                RunnerSettingsSection(draft: draft, labelWidth: labelWidth, previewSamples: previewSamples)
            }
        case 2:
            return sectionCard(title: L("排版"), icon: "textformat.size") {
                MenuTypographySection(draft: draft, labelWidth: labelWidth)
            }
        case 3:
            return sectionCard(title: L("显示项目"), icon: "list.bullet.rectangle", subtitle: L("拖拽排序，点右侧按钮自定义样式")) {
                MenuBarItemsHost(draft: draft)
            }
        default:
            return sectionCard(title: L("阈值配色"), icon: "paintpalette", subtitle: L("支持多档色阶、分段切换与平滑渐变")) {
                ThresholdsEditor(value: draft.anyBinding("menubar.thresholds", fallback: [:]))
            }
        }
    }

    // MARK: Panel Tab

    @inline(never)
    func panelCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("自动关闭"), icon: "macwindow.badge.plus") {
                panelAutoCloseContent
            }
        case 1:
            return sectionCard(title: L("面板尺寸"), icon: "arrow.up.left.and.arrow.down.right") {
                VStack(alignment: .leading, spacing: 10) {
                    panelDimensionSlider(
                        title: L("宽度"),
                        key: "panel.width",
                        defaultValue: 420,
                        sliderRange: 420...560,
                        step: 10,
                        minDisplay: 420,
                        choices: [("420", L("标准 420")), ("480", L("舒适 480")), ("540", L("宽屏 540"))]
                    )
                    SettingsDivider()
                    panelDimensionSlider(
                        title: L("高度"),
                        key: "panel.height",
                        defaultValue: 540,
                        sliderRange: 380...800,
                        step: 20,
                        minDisplay: 360,
                        choices: [("440", L("紧凑 440")), ("540", L("标准 540")), ("660", L("加高 660")), ("760", L("超高 760"))]
                    )
                }
            }
        case 2:
            return sectionCard(title: L("概览卡片"), icon: "rectangle.grid.1x2", subtitle: L("拖拽排序，点击卡片可展开单独控制每个参数显隐")) {
                PanelCardsEditor(
                    cardsValue: anyBinding("panel.cards", fallback: Config.Panel().cards),
                    hiddenValue: anyBinding("panel.hiddenCards", fallback: [String]()),
                    hiddenMetricsValue: anyBinding("panel.hiddenMetrics", fallback: [String]())
                )
            }
        default:
            return sectionCard(title: L("历史记录"), icon: "clock.arrow.circlepath") {
                VStack(alignment: .leading, spacing: 10) {
                    CurveWindowsEditor(value: anyBinding("panel.curveWindow", fallback: [60, 300, 3600]))
                    SettingsDivider()
                    switchRow(L("重启后保留历史"), detail: L("本地定期缓存，最长 %d 天", HistoryWindows.maximum / 86400), isOn: boolBinding("panel.persistHistory"))
                    HistoryCacheRow(clear: onClearHistoryCache)
                }
            }
        }
    }

    @inline(never)
    private var panelAutoCloseContent: AnyView {
        let idleSec = doubleBinding("panel.autoCloseIdleSeconds", default: 60)
        let idleEnabled = idleSec.wrappedValue > 0
        return AnyView(VStack(alignment: .leading, spacing: 10) {
            toggleRow(L("点击外部关闭"), detail: L("关闭后弹窗不会因点击外部收起"), key: "panel.closeOnClickOutside")
            SettingsDivider()
            VStack(alignment: .leading, spacing: 0) {
                switchRow(L("闲置自动关闭"), detail: L("无操作超时自动收起"), isOn: Binding(
                    get: { idleEnabled },
                    set: { enabled in
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            idleSec.wrappedValue = enabled ? (idleSec.wrappedValue > 0 ? idleSec.wrappedValue : 60) : 0
                        }
                    }
                ))
                StagedDisclosure(isExpanded: idleEnabled) {
                    panelIdleDisclosure(idleSec: idleSec)
                }
            }
        })
    }

    @inline(never)
    private func panelIdleDisclosure(idleSec: Binding<Double>) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 8) {
            ChoiceChipStrip(
                choices: [15, 30, 60, 180, 300].map { (String($0), L10n.duration($0)) },
                selection: Binding(
                    get: { String(Int(idleSec.wrappedValue.rounded())) },
                    set: { if let v = Double($0) { idleSec.wrappedValue = v } }
                )
            )
            HStack(spacing: 6) {
                Text(L("自定义")).font(.caption).foregroundStyle(.secondary)
                SettingsNumberField(placeholder: "60", text: stringBinding("panel.autoCloseIdleSeconds", default: "60"), width: 62)
                Stepper("", value: idleSec, in: 5...3600, step: 15)
                    .labelsHidden()
                Text(L("秒")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 10))
    }

    @inline(never)
    private func panelDimensionSlider(
        title: String,
        key: String,
        defaultValue: Double,
        sliderRange: ClosedRange<Double>,
        step: Double,
        minDisplay: Double,
        choices: [(String, String)]
    ) -> AnyView {
        let binding = doubleBinding(key, default: defaultValue)
        let displayed = Int(max(minDisplay, binding.wrappedValue).rounded())
        return AnyView(VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SettingsFieldLabel(title: title, width: 34, size: 11.5, weight: .medium)
                SmoothSlider(value: Binding(
                    get: { min(sliderRange.upperBound, max(sliderRange.lowerBound, binding.wrappedValue)) },
                    set: { binding.wrappedValue = $0 }
                ), range: sliderRange, step: step)
                Text("\(displayed) pt")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 48, alignment: .trailing)
            }
            ChoiceChipStrip(
                choices: choices,
                selection: Binding(
                    get: { String(displayed) },
                    set: { if let v = Double($0) { binding.wrappedValue = v } }
                ),
                compact: true
            )
        })
    }

}

private struct BuiltinMenuPresetsGrid: View {
    let draft: SettingsDraft
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let current = draft.previewMenuConfig()
        return AnyView(LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(MenuBarPreset.allCases) { preset in
                presetTile(preset, isActive: preset.matches(current))
            }
        })
    }

    @inline(never)
    private func presetTile(_ preset: MenuBarPreset, isActive: Bool) -> AnyView {
        AnyView(PresetTileButton(title: preset.title, icon: preset.icon, active: isActive) {
            withAnimation(PanelMotion.standard(reduced: reduced)) {
                draft.applyMenuPreset(preset)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(4)
                    .allowsHitTesting(false)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: isActive))
    }
}

private struct MenuTypographySection: View {
    let draft: SettingsDraft
    let labelWidth: CGFloat

    private var resolvedFontWeight: MenuBarFontWeight {
        if let raw = (draft.value(forKey: "menubar.font.weight") as? String)?.lowercased(),
           let parsed = MenuBarFontWeight(rawValue: raw) {
            return parsed
        }
        return (draft.value(forKey: "menubar.font.name") as? String) == "System-Bold" ? .bold : .regular
    }

    @inline(never)
    var body: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 9) {
            layoutAndSeparatorRows
            fontRows
            SettingsDivider()
            HStack(spacing: 12) {
                spacingSlider(L("左边距"), key: "menubar.leftPadding")
                spacingSlider(L("右边距"), key: "menubar.rightPadding")
                spacingSlider(L("项间距"), key: "menubar.itemSpacing")
            }
            SettingsDivider()
            SwitchRow(title: L("空闲时隐藏"), detail: L("60 秒无操作后收起为圆点"), isOn: draft.boolBinding("menubar.hideWhenIdle"))
        })
    }

    @inline(never)
    private var layoutAndSeparatorRows: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 9) {
            FormRow(L("排列方式"), width: labelWidth, primary: true) {
                ChoiceChipStrip(
                    choices: [("stacked", L("双行标签")), ("single", L("单行紧凑"))],
                    selection: draft.stringBinding("menubar.layout", default: "stacked")
                )
                Spacer()
            }

            FormRow(L("分隔符"), width: labelWidth, primary: true) {
                let sep = draft.stringBinding("menubar.separator", default: " | ")
                HStack(spacing: 5) {
                    ChoiceChipStrip(
                        choices: [(" | ", L("竖线 │")), (" · ", L("圆点 ·")), (" ", L("空格")), ("", L("无"))],
                        selection: sep
                    )
                    if ![" | ", " · ", " ", ""].contains(sep.wrappedValue) {
                        StatusPill(text: L("自定义「%@」", sep.wrappedValue), color: .accentColor)
                    }
                }
                Spacer()
            }
        })
    }

    @inline(never)
    private var fontRows: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 9) {
            FormRow(L("默认字体"), width: labelWidth, primary: true) {
                FontFamilyPicker(selection: Binding(
                    get: {
                        let name = draft.value(forKey: "menubar.font.name") as? String ?? "System-Regular"
                        return name == "System-Bold" ? "System-Regular" : name
                    },
                    set: { draft.setValue($0, forKey: "menubar.font.name") }
                ))
                Spacer(minLength: 0)
            }

            FormRow(L("默认字重"), width: labelWidth, primary: true) {
                FontWeightSelector(currentWeight: resolvedFontWeight) { weight in
                    var updates: [String: Any?] = ["menubar.font.weight": weight.rawValue]
                    if draft.rawValue(forKey: "menubar.font.name") as? String == "System-Bold" {
                        updates["menubar.font.name"] = "System-Regular"
                    }
                    draft.setValues(updates)
                }
            }

            FormRow(L("默认字号"), width: labelWidth, primary: true) {
                let sizeBinding = draft.doubleBinding("menubar.font.size", default: 11)
                SmoothSlider(value: sizeBinding, range: 6...16, step: 0.5)
                Text("\(cleanNumberString(sizeBinding.wrappedValue)) pt")
                    .font(.system(size: 11.5).monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }
        })
    }

    @inline(never)
    private func spacingSlider(_ title: String, key: String) -> AnyView {
        let val = draft.intBinding(key, default: 1)
        return AnyView(VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text("\(val.wrappedValue) pt").font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            SmoothSlider(value: Binding(
                get: { Double(val.wrappedValue) },
                set: { val.wrappedValue = Int($0.rounded()) }
            ), range: 0...24, step: 1)
        }
        .frame(maxWidth: .infinity))
    }
}

private struct MenuBarItemsHost: View {
    let draft: SettingsDraft

    @inline(never)
    var body: some View {
        MenuBarItemsEditor(
            value: draft.anyBinding("menubar.items", fallback: []),
            isStacked: (draft.value(forKey: "menubar.layout") as? String ?? "stacked") == "stacked"
        )
    }
}
