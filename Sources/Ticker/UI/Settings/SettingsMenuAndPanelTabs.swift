import AppKit
import SwiftUI

extension SettingsView {
    // MARK: Menu Bar Tab

    @inline(never)
    @ViewBuilder
    var menuSection: some View {
        let menuConfig = draft.previewMenuConfig()
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 64

        sectionCard(title: L("预设"), icon: "sparkles", subtitle: L("套用常用布局，或把当前菜单栏与动态图标存为预设")) {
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
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                            ForEach(MenuBarPreset.allCases) { preset in
                                PresetTileButton(title: preset.title, icon: preset.icon) {
                                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                        draft.applyMenuPreset(preset)
                                    }
                                }
                            }
                        }
                    }

                    Divider().opacity(0.45)

                    SavedMenuPresetsSection(draft: draft)
                }
            }

        sectionCard(title: L("动态图标"), icon: "figure.run", subtitle: L("按系统状态自动切换图标、动作与速度，支持 GIF 与动画宠物包")) {
            RunnerSettingsSection(draft: draft, labelWidth: labelWidth, previewSamples: previewSamples)
        }

            sectionCard(title: L("排版"), icon: "textformat.size") {
                VStack(alignment: .leading, spacing: 9) {
                    FormRow(L("排列方式"), width: labelWidth, primary: true) {
                        ChoiceChipStrip(
                            choices: [("stacked", L("双行标签")), ("single", L("单行紧凑"))],
                            selection: stringBinding("menubar.layout", default: "stacked")
                        )
                        Spacer()
                    }

                    FormRow(L("分隔符"), width: labelWidth, primary: true) {
                        let sep = stringBinding("menubar.separator", default: " | ")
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

                    FormRow(L("默认字体"), width: labelWidth, primary: true) {
                        FontFamilyPicker(selection: Binding(
                            get: {
                                let name = draft.values["menubar.font.name"] as? String ?? "System-Regular"
                                return name == "System-Bold" ? "System-Regular" : name
                            },
                            set: { draft.values["menubar.font.name"] = $0 }
                        ))
                        Spacer(minLength: 0)
                    }

                    FormRow(L("默认字重"), width: labelWidth, primary: true) {
                        FontWeightSelector(currentWeight: menuConfig.font.resolvedWeight) { weight in
                            var next = draft.values
                            next["menubar.font.weight"] = weight.rawValue
                            if next["menubar.font.name"] as? String == "System-Bold" {
                                next["menubar.font.name"] = "System-Regular"
                            }
                            draft.values = next
                        }
                    }

                    FormRow(L("默认字号"), width: labelWidth, primary: true) {
                        let sizeBinding = doubleBinding("menubar.font.size", default: 11)
                        SmoothSlider(value: sizeBinding, range: 6...16, step: 0.5)
                        Text("\(cleanNumberString(sizeBinding.wrappedValue)) pt")
                            .font(.system(size: 11.5).monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }

                    Divider().opacity(0.45)

                    HStack(spacing: 12) {
                        spacingSlider(L("左边距"), key: "menubar.leftPadding")
                        spacingSlider(L("右边距"), key: "menubar.rightPadding")
                        spacingSlider(L("项间距"), key: "menubar.itemSpacing")
                    }

                    Divider().opacity(0.45)

                    SwitchRow(title: L("空闲时隐藏"), detail: L("60 秒无操作后收起为圆点"), isOn: boolBinding("menubar.hideWhenIdle"))
                }
            }

            sectionCard(title: L("显示项目"), icon: "list.bullet.rectangle", subtitle: L("拖拽排序，点右侧按钮自定义样式")) {
                MenuBarItemsEditor(
                    value: anyBinding("menubar.items", fallback: []),
                    isStacked: (draft.values["menubar.layout"] as? String ?? "stacked") == "stacked"
                )
            }

        sectionCard(title: L("阈值配色"), icon: "paintpalette", subtitle: L("支持多档色阶、分段切换与平滑渐变")) {
            ThresholdsEditor(value: anyBinding("menubar.thresholds", fallback: [:]))
        }
    }

    @inline(never)
    private func spacingSlider(_ title: String, key: String) -> some View {
        let val = intBinding(key, default: 1)
        return VStack(alignment: .leading, spacing: 3) {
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
        .frame(maxWidth: .infinity)
    }

    // MARK: Panel Tab

    @inline(never)
    @ViewBuilder
    var panelSection: some View {
        sectionCard(title: L("自动关闭"), icon: "macwindow.badge.plus") {
            let idleSec = doubleBinding("panel.autoCloseIdleSeconds", default: 60)
            let idleEnabled = idleSec.wrappedValue > 0
            VStack(alignment: .leading, spacing: 10) {
                toggleRow(L("点击外部关闭"), detail: L("关闭后弹窗不会因点击外部收起"), key: "panel.closeOnClickOutside")

                Divider().opacity(0.45)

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
                        VStack(alignment: .leading, spacing: 8) {
                            ChoiceChipStrip(
                                choices: [15, 30, 60, 180, 300].map { (String($0), L10n.duration($0)) },
                                selection: Binding(
                                    get: { String(Int(idleSec.wrappedValue.rounded())) },
                                    set: { if let v = Double($0) { idleSec.wrappedValue = v } }
                                )
                            )
                            HStack(spacing: 6) {
                                Text(L("自定义")).font(.caption).foregroundStyle(.secondary)
                                TextField("60", text: stringBinding("panel.autoCloseIdleSeconds", default: "60"))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 62)
                                    .monospacedDigit()
                                Stepper("", value: idleSec, in: 5...3600, step: 15)
                                    .labelsHidden()
                                Text(L("秒")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 10)
                    }
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: idleEnabled)
        }

        sectionCard(title: L("面板尺寸"), icon: "arrow.up.left.and.arrow.down.right") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    let widthVal = doubleBinding("panel.width", default: 420)
                    HStack(spacing: 8) {
                        Text(L("宽度"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)
                        SmoothSlider(value: Binding(
                            get: { min(560, max(420, widthVal.wrappedValue)) },
                            set: { widthVal.wrappedValue = $0 }
                        ), range: 420...560, step: 10)
                        Text("\(Int(max(420, widthVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    ChoiceChipStrip(
                        choices: [("420", L("标准 420")), ("480", L("舒适 480")), ("540", L("宽屏 540"))],
                        selection: Binding(
                            get: { String(Int(max(420, widthVal.wrappedValue).rounded())) },
                            set: { if let v = Double($0) { widthVal.wrappedValue = v } }
                        ),
                        compact: true
                    )
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 6) {
                    let heightVal = doubleBinding("panel.height", default: 540)
                    HStack(spacing: 8) {
                        Text(L("高度"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)
                        SmoothSlider(value: Binding(
                            get: { min(800, max(380, heightVal.wrappedValue)) },
                            set: { heightVal.wrappedValue = $0 }
                        ), range: 380...800, step: 20)
                        Text("\(Int(max(360, heightVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    ChoiceChipStrip(
                        choices: [("440", L("紧凑 440")), ("540", L("标准 540")), ("660", L("加高 660")), ("760", L("超高 760"))],
                        selection: Binding(
                            get: { String(Int(max(360, heightVal.wrappedValue).rounded())) },
                            set: { if let v = Double($0) { heightVal.wrappedValue = v } }
                        ),
                        compact: true
                    )
                }
            }
        }

        sectionCard(title: L("概览卡片"), icon: "rectangle.grid.1x2", subtitle: L("拖拽排序，点击卡片可展开单独控制每个参数显隐")) {
            PanelCardsEditor(
                cardsValue: anyBinding("panel.cards", fallback: Config.Panel().cards),
                hiddenValue: anyBinding("panel.hiddenCards", fallback: [String]()),
                hiddenMetricsValue: anyBinding("panel.hiddenMetrics", fallback: [String]())
            )
        }

        sectionCard(title: L("历史记录"), icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 10) {
                CurveWindowsEditor(value: anyBinding("panel.curveWindow", fallback: [60, 300, 3600]))
                Divider().opacity(0.45)
                switchRow(L("重启后保留历史"), detail: L("本地定期缓存，最长 %d 天", HistoryWindows.maximum / 86400), isOn: boolBinding("panel.persistHistory"))
                HistoryCacheRow(clear: onClearHistoryCache)
            }
        }
    }

}
