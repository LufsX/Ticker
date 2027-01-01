import SwiftUI

extension SettingsView {
    // MARK: Sampling Tab

    @inline(never)
    func samplingCard(at index: Int, reduced: Bool = false) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("采样预设"), icon: "leaf") {
                erasedHStack(spacing: 6) {
                    ForEach(SamplingPreset.allCases) { preset in
                        PresetTileButton(
                            title: preset.title,
                            subtitle: preset.summary,
                            icon: preset.icon,
                            active: draft.matchesSamplingPreset(preset)
                        ) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                draft.applySamplingPreset(preset)
                            }
                        }
                    }
                }
            }
        case 1:
            return sectionCard(title: L("硬件与菜单栏"), icon: "timer", subtitle: L("0.25–60 秒，间隔越长越省电")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    samplingRow(L("接通电源时"), key: "sampling.active", fallback: 1)
                    SettingsDivider()
                    samplingRow(L("使用电池时"), key: "sampling.onBattery", fallback: 2)
                    SettingsDivider()
                    samplingRow(L("打开面板时"), key: "sampling.panelOpen", fallback: 1)
                    SettingsDivider()
                    samplingRow(L("空闲时"), detail: L("60 秒无操作后"), key: "sampling.idle", fallback: 5)
                    SettingsDivider()
                    toggleRow(
                        L("后台指标降频"),
                        detail: L("面板收起时降低未显示指标采样频率以省电"),
                        key: "sampling.throttleBackgroundMetrics"
                    )
                }
            }
        case 2:
            return sectionCard(title: L("锁屏与息屏记录"), icon: "lock.shield", subtitle: L("锁屏或息屏时按空闲频率继续记录（休眠时始终暂停）")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(
                        L("接通电源时"),
                        detail: L("适合长时间后台任务"),
                        key: "sampling.recordWhileLockedOnAC"
                    )
                    SettingsDivider()
                    toggleRow(
                        L("使用电池时"),
                        detail: L("可能略微增加待机耗电"),
                        key: "sampling.recordWhileLockedOnBattery"
                    )
                }
            }
        default:
            return sectionCard(title: L("活动页刷新"), icon: "waveform.path.ecg", subtitle: L("仅打开时扫描，收起即停")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    samplingRow(
                        L("进程列表"),
                        detail: L("频繁刷新更耗 CPU"),
                        key: "sampling.processes",
                        fallback: Config.Sampling.defaultProcessInterval
                    )
                    SettingsDivider()
                    samplingRow(
                        L("端口列表"),
                        key: "ports.refresh",
                        fallback: Config.Ports().refresh,
                        intervals: Config.Ports.minimumRefreshInterval...Double.greatestFiniteMagnitude
                    )
                }
            }
        }
    }

    @inline(never)
    private func samplingRow(
        _ title: String, detail: String? = nil, key: String, fallback: Double,
        intervals: ClosedRange<Double> = Config.Sampling.intervals
    ) -> AnyView {
        let fallbackText = cleanNumberString(fallback, decimals: 2)
        let text = draft.stringBinding(key, default: fallbackText)
        let num = draft.doubleBinding(key, default: fallback)
        return erasedHStack(spacing: 8) {
            erasedVStack(alignment: .leading, spacing: 1.5) {
                uiText(title, size: 12, weight: .medium)
                if let detail { uiCaption(detail) }
            }
            Spacer(minLength: 4)
            TextField(title, text: text, prompt: Text(fallbackText))
                .tickerTextField()
                .erasedFrame(width: 58)
                .monospacedDigit()
                .accessibilityLabel(title)
            Stepper(title, value: num, in: intervals, step: 0.25)
                .labelsHidden()
            uiCaption(L("秒"))
        }
    }

    // MARK: Activity Tab

    @inline(never)
    private func activityOptions(_ title: String, selection: Binding<String>, choices: [(id: String, label: String)]) -> AnyView {
        erasedHStack {
            uiText(title, size: 12)
            Spacer()
            ChoiceChipStrip(choices: choices.map { ($0.id, $0.label) }, selection: selection)
        }
    }

    @inline(never)
    func portsCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("默认视图"), icon: "waveform.path.ecg") {
                erasedVStack(alignment: .leading, spacing: 9) {
                    activityOptions(L("默认子页"), selection: draft.stringBinding("ports.defaultSubPage", default: "ports"),
                                    choices: ActivitySubPage.allCases.map { ($0.rawValue, $0.title) })
                    SettingsDivider()
                    activityOptions(L("进程排序"), selection: draft.stringBinding("ports.processSort", default: "cpu"),
                                    choices: ProcessSort.allCases.map { ($0.rawValue, $0.title) })
                    toggleRow(L("合并同名进程"), detail: L("将同名多实例折叠为一行"), key: "ports.groupProcesses")
                    erasedVStack(alignment: .leading, spacing: 6) {
                        uiText(L("进程显示数量"), size: 12, weight: .medium)
                        let limit = draft.intBinding("ports.processLimit", default: 40)
                        let presets: [(String, String)] = [("20", "20"), ("40", "40"), ("80", "80"), ("150", "150"), ("0", L("不限制"))]
                        erasedHStack(spacing: 4) {
                            ChoiceChipStrip(
                                choices: presets,
                                selection: Binding(
                                    get: { String(limit.wrappedValue) },
                                    set: { if let v = Int($0) { limit.wrappedValue = v } }
                                ),
                                compact: true,
                                animate: true
                            )
                            if !presets.contains(where: { $0.0 == String(limit.wrappedValue) }) {
                                StatusPill(text: "\(limit.wrappedValue)", color: .accentColor)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        case 1:
            return sectionCard(title: L("端口默认筛选"), icon: "line.3.horizontal.decrease.circle", subtitle: L("仅作为初始状态，页内可随时调整")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("监听与绑定"), key: "ports.showListening")
                    toggleRow(L("已建立连接"), key: "ports.showEstablished")
                    toggleRow(L("仅开发服务"), detail: L("隐藏系统与临时端口，保留开发服务"), key: "ports.devOnly")
                    SettingsDivider()
                    activityOptions(L("协议类型"), selection: draft.stringBinding("ports.transport", default: "all"),
                                    choices: [("all", L("全部")), ("tcp", L("仅 TCP")), ("udp", L("仅 UDP"))])
                }
            }
        case 2:
            return sectionCard(title: L("结束进程"), icon: "shield.lefthalf.filled", subtitle: L("同时作用于端口与进程页")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("结束前确认"), key: "ports.confirmBeforeKill")
                    toggleRow(L("优先正常退出"), detail: L("先请求退出，3 秒后再强制结束"), key: "ports.gracefulFirst")
                }
            }
        default:
            return sectionCard(title: L("排除端口"), icon: "eye.slash", subtitle: L("始终隐藏以下本地端口")) {
                ExcludedPortsEditor(value: draft.anyBinding("ports.excludePorts", fallback: [22]))
            }
        }
    }

    func toggleRow(_ title: String, detail: String? = nil, key: String) -> AnyView {
        SwitchRow(title: title, detail: detail, isOn: draft.boolBinding(key))
    }

    // MARK: Alerts Tab

    @inline(never)
    func alertsCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            let savedNames = draft.savedMenuPresets.compactMap { $0.string("name") }
            return sectionCard(title: L("告警规则"), icon: "bell.badge", subtitle: L("指标持续越过阈值时发送通知或触发联动动作")) {
                AlertsEditor(
                    value: draft.anyBinding("alerts", fallback: []),
                    savedPresetNames: savedNames
                )
            }
        default:
            return sectionCard(title: L("通知测试"), icon: "paperplane.fill", subtitle: L("检查系统通知权限与横幅效果")) {
                TestNotificationControl()
            }
        }
    }

}
