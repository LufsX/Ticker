import SwiftUI

extension SettingsView {
    // MARK: Sampling Tab

    @inline(never)
    func samplingCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("采样预设"), icon: "leaf", subtitle: L("一键套用采集与刷新频率")) {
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
            return sectionCard(title: L("硬件与状态栏"), icon: "timer", subtitle: L("0.25–60 秒，间隔越长越省电")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    samplingRow(L("接电活跃"), detail: L("接通电源且正在使用"), key: "sampling.active", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("电池供电"), detail: L("未接电源时自动降频"), key: "sampling.onBattery", fallback: 2)
                    Divider().opacity(0.45)
                    samplingRow(L("面板展开"), detail: L("弹窗可见时"), key: "sampling.panelOpen", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("空闲降频"), detail: L("60 秒无操作后"), key: "sampling.idle", fallback: 5)
                    Divider().opacity(0.45)
                    toggleRow(
                        L("后台指标降频"),
                        detail: L("面板收起时降低未显示指标的采样频率以省电，关闭可保留更细历史"),
                        key: "sampling.throttleBackgroundMetrics"
                    )
                }
            }
        case 2:
            return sectionCard(title: L("锁屏与息屏记录"), icon: "lock.shield", subtitle: L("锁屏或息屏时按空闲频率继续记录历史与告警（系统休眠时始终暂停）")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(
                        L("接电时继续记录"),
                        detail: L("接通电源时锁屏或息屏仍采集数据，适合长时间任务监控"),
                        key: "sampling.recordWhileLockedOnAC"
                    )
                    Divider().opacity(0.45)
                    toggleRow(
                        L("电池供电时继续记录"),
                        detail: L("未接电源时锁屏或息屏仍采集数据，可能略微增加待机耗电"),
                        key: "sampling.recordWhileLockedOnBattery"
                    )
                }
            }
        default:
            return sectionCard(title: L("活动页按需刷新"), icon: "waveform.path.ecg", subtitle: L("仅当前子页可见时扫描，收起即停")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    samplingRow(
                        L("进程列表"),
                        detail: L("频繁刷新可能更消耗 CPU"),
                        key: "sampling.processes",
                        fallback: Config.Sampling.defaultProcessInterval
                    )
                    Divider().opacity(0.45)
                    samplingRow(
                        L("端口列表"),
                        detail: L("监听与连接扫描频率"),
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
        _ title: String, detail: String, key: String, fallback: Double,
        intervals: ClosedRange<Double> = Config.Sampling.intervals
    ) -> AnyView {
        let fallbackText = Int(exactly: fallback).map { String($0) } ?? String(fallback)
        let text = stringBinding(key, default: fallbackText)
        let num = doubleBinding(key, default: fallback)
        return AnyView(erasedHStack(spacing: 8) {
            erasedVStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12, weight: .medium))
                settingsText(detail, font: .caption, style: .secondary)
            }
            Spacer(minLength: 4)
            TextField(title, text: text, prompt: Text(fallbackText))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
                .monospacedDigit()
                .accessibilityLabel(title)
            Stepper(title, value: num, in: intervals, step: 0.25)
                .labelsHidden()
            settingsText(L("秒"), font: .caption, style: .secondary)
        })
    }

    // MARK: Activity Tab

    @inline(never)
    private func activityOptions(_ title: String, selection: Binding<String>, choices: [(id: String, label: String)]) -> AnyView {
        AnyView(HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            ChoiceChipStrip(choices: choices.map { ($0.id, $0.label) }, selection: selection)
        })
    }

    @inline(never)
    func portsCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("活动默认项"), icon: "waveform.path.ecg", subtitle: L("打开活动页时的默认视图，页内仍可随时切换")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    activityOptions(L("默认子页"), selection: stringBinding("ports.defaultSubPage", default: "ports"),
                                    choices: ActivitySubPage.allCases.map { ($0.rawValue, $0.title) })
                    Divider().opacity(0.45)
                    activityOptions(L("进程排序"), selection: stringBinding("ports.processSort", default: "cpu"),
                                    choices: ProcessSort.allCases.map { ($0.rawValue, $0.title) })
                    toggleRow(L("默认合并同名进程"), detail: L("同名多实例合并为一行"), key: "ports.groupProcesses")
                    erasedVStack(alignment: .leading, spacing: 6) {
                        erasedVStack(alignment: .leading, spacing: 1) {
                            Text(L("进程显示数量")).font(.system(size: 12, weight: .medium))
                            settingsText(L("列表中最多显示的进程数，选不限制可查看全部"), font: .caption, style: .secondary)
                        }
                        let limit = intBinding("ports.processLimit", default: 40)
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
            return sectionCard(title: L("端口默认筛选"), icon: "line.3.horizontal.decrease.circle", subtitle: L("打开端口页时的默认筛选，页内仍可随时切换")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("监听与绑定"), key: "ports.showListening")
                    toggleRow(L("已建立连接"), key: "ports.showEstablished")
                    toggleRow(L("仅开发服务"), detail: L("保留开发服务与自定义端口，过滤系统及临时回环端口"), key: "ports.devOnly")
                    Divider().opacity(0.45)
                    activityOptions(L("协议类型"), selection: stringBinding("ports.transport", default: "all"),
                                    choices: [("all", L("全部")), ("tcp", L("仅 TCP")), ("udp", L("仅 UDP"))])
                }
            }
        case 2:
            return sectionCard(title: L("结束进程安全"), icon: "shield.lefthalf.filled", subtitle: L("端口与进程页共用；刷新频率在「采样」中设置")) {
                erasedVStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("结束前确认"), key: "ports.confirmBeforeKill")
                    toggleRow(L("优先优雅退出"), detail: L("先发 SIGTERM 等待 3 秒"), key: "ports.gracefulFirst")
                }
            }
        default:
            return sectionCard(title: L("排除端口"), icon: "eye.slash", subtitle: L("始终隐藏的本地端口号")) {
                ExcludedPortsEditor(value: anyBinding("ports.excludePorts", fallback: [22]))
            }
        }
    }

    func toggleRow(_ title: String, detail: String? = nil, key: String) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: boolBinding(key))
    }

    func switchRow(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: isOn)
    }

    // MARK: Alerts Tab

    @inline(never)
    func alertsCard(at index: Int) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("告警规则"), icon: "bell.badge", subtitle: L("越过阈值并持续达标时发送通知，支持冷却与恢复提醒")) {
                AlertsEditor(value: anyBinding("alerts", fallback: []))
            }
        default:
            return sectionCard(title: L("通知测试"), icon: "paperplane.fill", subtitle: L("验证系统通知权限与横幅展示")) {
                TestNotificationControl()
            }
        }
    }

}
