import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension SettingsView {
    // MARK: General Tab

    @inline(never)
    func generalCard(at index: Int, reduced: Bool = false) -> SurfaceCard {
        switch index {
        case 0:
            return sectionCard(title: L("外观"), icon: "circle.lefthalf.filled") {
                erasedHStack(spacing: 8) {
                    themeOption("system", title: L("跟随系统"), icon: "macwindow.on.rectangle", reduced: reduced)
                    themeOption("light", title: L("浅色"), icon: "sun.max.fill", reduced: reduced)
                    themeOption("dark", title: L("深色"), icon: "moon.stars.fill", reduced: reduced)
                }
                if PanelGlass.supported {
                    SettingsDivider()
                    toggleRow(L("液态玻璃"), detail: L("保存后生效。系统开启「减少透明度」时自动停用。"), key: "liquidGlass")
                }
            }
        case 1:
            return sectionCard(title: L("语言"), icon: "globe", subtitle: L("保存后立即生效")) {
                ChoiceChipStrip(
                    choices: AppLanguage.allCases.map { ($0.rawValue, $0.nativeTitle) },
                    selection: draft.stringBinding("language", default: "system")
                )
            }
        case 2:
            return SurfaceCard(padding: 11, cornerRadius: 10) {
                LoginItemSetting()
            }
        case 3:
            return sectionCard(title: L("全局快捷键"), icon: "command", subtitle: L("支持多组全局热键，留空可停用")) {
                erasedVStack(alignment: .leading, spacing: 8) {
                    hotkeyRow(L("打开弹窗"), key: "hotkey")
                    SettingsDivider()
                    hotkeyRow(L("独立监控面板"), key: "hotkeyDashboard")
                    SettingsDivider()
                    hotkeyRow(L("迷你悬浮窗"), key: "hotkeyHUD")
                    SettingsDivider()
                    hotkeyRow(L("保持唤醒开关"), key: "hotkeyAwake")
                    SettingsDivider()
                    hotkeyRow(L("拷贝系统简报"), key: "hotkeyBrief")
                }
            }
        case 4:
            return sectionCard(title: L("配置文件"), icon: "doc.text", subtitle: ConfigFile.url.path) {
                ConfigFileSection(
                    draft: draft,
                    onExport: exportConfigFile,
                    onImport: { importConfigFile(reduced: reduced) },
                    onReset: { resetDraftToDefaults(reduced: reduced) }
                )
            }
        default:
            return sectionCard(title: L("关于 Ticker"), icon: "info.circle") {
                AboutAndUpdatesView(
                    autoCheck: draft.boolBinding("updates.autoCheck"),
                    autoInstall: draft.boolBinding("updates.autoInstall"),
                    channel: draft.stringBinding("updates.channel", default: "stable"),
                    mirror: draft.stringBinding("updates.mirror", default: "direct")
                )
            }
        }
    }

    @inline(never)
    private func hotkeyRow(_ label: String, key: String) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 4) {
            uiText(label, size: 11, weight: .medium, style: .secondary)
            HotkeyRecorderControl(
                spec: draft.stringBinding(key),
                isActive: { previewSamples.isGeneralTabActive },
                onRecordingChanged: onRecordingHotkey
            )
        }
    }

    private func exportConfigFile() {
        let panel = NSSavePanel()
        panel.title = L("导出配置")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ticker-config.json"
        panel.canCreateDirectories = true
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let data = try ConfigFile.contents() ?? ConfigFile.defaults()
                try data.write(to: url, options: .atomic)
                let hasCommands = ((try? ConfigFile.rawDocument(data)["alerts"] as? [[String: Any]]) ?? [])
                    .contains { $0.string("action") == "command" }
                draft.message = hasCommands
                    ? L("配置已导出至 %@（含本地命令规则，分享前请检查敏感信息）", url.lastPathComponent)
                    : L("配置已导出至 %@", url.lastPathComponent)
            } catch {
                draft.message = error.localizedDescription
            }
        }
    }

    private func importConfigFile(reduced: Bool) {
        let panel = NSOpenPanel()
        panel.title = L("导入配置")
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let raw = try Data(contentsOf: url)
                var doc = try ConfigFile.rawDocument(raw)
                // Never allow imported files to carry local command execution flags.
                doc.removeValue(forKey: "allowAlertCommands")
                let hasCommands = (doc["alerts"] as? [[String: Any]] ?? [])
                    .contains { $0.string("action") == "command" }
                let sanitized = try ConfigFile.encodeDocument(doc)
                let current = try ConfigFile.contents()
                var message = hasCommands
                    ? L("已导入配置；检测到本地命令规则，已自动暂停本机命令授权，请检查后手动开启")
                    : L("已导入配置并生效")
                do { try ConfigFile.save(sanitized, replacing: current) }
                catch let displaced as ConfigFile.Displaced { message = displaced.localizedDescription }
                if hasCommands {
                    AlertCommandAuthorization.shared.revokeAll()
                }
                withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                onSaved()
                draft.message = message
            } catch {
                draft.message = L("导入失败：%@", error.localizedDescription)
            }
        }
    }

    private func resetDraftToDefaults(reduced: Bool) {
        let theme = withAnimation(PanelMotion.standard(reduced: reduced)) {
            draft.resetToDefaults()
        }
        onPreviewTheme(theme)
    }

    @inline(never)
    private func themeOption(_ tag: String, title: String, icon: String, reduced: Bool) -> AnyView {
        let current = draft.string(forKey: "theme") ?? "system"
        let active = current == tag
        return erasedTactileButton(scale: 0.975) {
            withAnimation(PanelMotion.micro(reduced: reduced)) {
                draft.setValue(tag, forKey: "theme")
            }
            onPreviewTheme(tag)
        } label: {
            CardBox(
                radius: 8,
                fill: active ? accentInk(0.12) : primaryInk(0.04),
                stroke: active ? accentInk(0.55) : primaryInk(0.08),
                lineWidth: active ? 1.25 : 0.75,
                vPad: 10
            ) {
                erasedVStack(spacing: 6) {
                    uiIcon(icon, size: 16, color: active ? .accentColor : .secondary)
                    uiText(title, size: 11.5, weight: active ? .semibold : .regular, color: active ? .primary : .secondary)
                }
                .erasedFlexFrame(maxWidth: .infinity)
            }
            .erasedMotion(.micro, reduced: reduced, value: active)
        }
    }
}

private struct ConfigFileSection: View {
    let draft: SettingsDraft
    let onExport: () -> Void
    let onImport: () -> Void
    let onReset: () -> Void
    @ViewState private var confirmImport = false

    private func withConfigFileURL(_ body: (URL) -> Void) {
        do {
            let url = try ConfigFile.ensureExists()
            draft.checkDisk()
            body(url)
        } catch {
            draft.message = error.localizedDescription
        }
    }

    @inline(never)
    var body: AnyView {
        erasedVStack(alignment: .leading, spacing: 9) {
            erasedHStack(spacing: 5) {
                ActionButton(title: L("打开 JSON"), icon: "square.and.pencil") {
                    withConfigFileURL { url in
                        if !NSWorkspace.shared.open(url) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }

                ActionButton(title: L("在访达中显示"), icon: "folder") {
                    withConfigFileURL { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
                }

                Spacer(minLength: 4)

                ActionButton(title: L("导出…"), icon: "square.and.arrow.up", action: onExport)
                ActionButton(title: L("导入…"), icon: "square.and.arrow.down") {
                    if draft.dirty { confirmImport = true } else { onImport() }
                }
                .alert(L("放弃未保存的更改并导入配置？"), isPresented: $confirmImport) {
                    Button(L("取消"), role: .cancel) {}
                    Button(L("导入…"), role: .destructive) {
                        DispatchQueue.main.async { onImport() }
                    }
                }
            }

            SettingsDivider()

            ResetDefaultsRow(draft: draft, onReset: onReset)
        }
    }
}

private struct ResetDefaultsRow: View {
    let draft: SettingsDraft
    let onReset: () -> Void

    @ViewState private var confirming = false
    @ViewState private var feedback: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(erasedGroup {
            if confirming {
                erasedHStack(spacing: 6) {
                    uiIcon("exclamationmark.triangle.fill", size: 11, color: .orange)
                    uiText(L("确认恢复全部默认设置？"), size: 11.5, weight: .medium, lineLimit: 2)
                    Spacer(minLength: 4)
                    ActionButton(title: L("取消")) {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) { confirming = false }
                    }
                    ActionButton(title: L("确认重置"), destructive: true) {
                        withAnimation(PanelMotion.standard(reduced: reduced)) {
                            confirming = false
                            onReset()
                            feedback = draft.dirty ? L("已重置，点击「保存」生效") : L("当前已是默认设置")
                        }
                    }
                }
                .padding(horizontal: 8, vertical: 6)
                .cardSurface(radius: 8, fill: Color.orange.opacity(0.08), stroke: Color.orange.opacity(0.28))
                .erasedTransition(.card, reduced: reduced)
            } else {
                erasedHStack(spacing: 8) {
                    erasedVStack(alignment: .leading, spacing: 1.5) {
                        uiText(L("重置全部设置"), size: 12, weight: .medium)
                        Text(feedback ?? L("点击「保存」后生效"))
                            .font(.caption)
                            .foregroundStyle(feedback != nil ? Color.accentColor : Color.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    ActionButton(title: L("恢复默认"), icon: "arrow.counterclockwise", destructive: true) {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            feedback = nil
                            confirming = true
                        }
                    }
                }
                .erasedTransition()
            }
        }
        .erasedMotion(.snappy, reduced: reduced, value: confirming)
        .onChange(of: draft.dirty) { _, isDirty in
            if !isDirty && feedback == L("已重置，点击「保存」生效") {
                feedback = nil
            }
        })
    }
}
