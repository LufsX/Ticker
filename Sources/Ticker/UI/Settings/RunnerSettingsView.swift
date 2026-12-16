import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class RunnerEditorUI {
    @ObservationIgnored private weak var recommendedPack: PetPackManifest?
    @ObservationIgnored private var recommendedBase = ""
    @ObservationIgnored private var recommendedLanguage: AppLanguage.Resolved?
    @ObservationIgnored private var recommendations: [RunnerDraftStore.Entry] = []

    func recommendedRules(for pack: PetPackManifest, base: String) -> [RunnerDraftStore.Entry] {
        let language = L10n.resolved
        if recommendedPack !== pack || recommendedBase != base || recommendedLanguage != language {
            recommendedPack = pack
            recommendedBase = base
            recommendedLanguage = language
            recommendations = PetPack.recommendedStateRules(for: pack, defaultAnimation: base)
        }
        return recommendations
    }

    var tab: RunnerTab = .states
    var tabDirection: Int = 1
    var library: [MenuBarRunner.LibraryEntry] = []
    var libraryCount = 0
    var libraryRevision = 0
    var loadedLibraryRevision: Int?
    var rowIDs: [UUID] = []
    var expandedStateID: UUID?
    var defaultExpanded = false
    var dropTargetID: UUID?
    var importError: String?
    var importBusy = false
    var dropTargeted = false
    var previewAllAnimations = false
    var hoveredTab: RunnerTab?
    var hoveredStateID: UUID?
    var defaultHovered = false
    var hoveredBuiltin: String?
    var lastBuiltinIndex = 0
    var hoveredAssetPath: String?
}

struct RunnerSettingsSection: View {
    let draft: SettingsDraft
    let labelWidth: CGFloat
    let previewSamples: PreviewSampleModel

    @State var ui = RunnerEditorUI()
    @Environment(\.accessibilityReduceMotion) var reduced

    var store: RunnerDraftStore { RunnerDraftStore(draft: draft) }

    @inline(never)
    var body: AnyView {
        let enabled = store.enabled
        let libraryRequest = enabled && (ui.tab == .library || (ui.tab == .states && (ui.defaultExpanded || ui.expandedStateID != nil)))
            ? ui.libraryRevision : nil
        let countRequest = enabled && libraryRequest == nil && ui.loadedLibraryRevision != ui.libraryRevision ? ui.libraryRevision : nil
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            headerRow(enabled: enabled)
            if !enabled {
                RunnerPositionRow(draft: draft, previewSamples: previewSamples, labelWidth: labelWidth, enabled: false)
                    .padding(.top, 8)
            }

            StagedDisclosure(isExpanded: enabled, freezeOnCollapse: true) {
                let tabSlide = PanelMotion.slide(direction: ui.tabDirection, distance: 14, reduced: reduced)
                erasedVStack(alignment: .leading, spacing: 10) {
                    SettingsDivider()
                    tabStrip
                    ZStack(alignment: .topLeading) {
                        let currentTab = ui.tab
                        tabView(for: currentTab)
                            .id(currentTab)
                            .transition(tabSlide)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .clipped()
                }
                .padding(.top, 9)
            }
        }
        .onAppear {
            if store.states.isEmpty { ui.defaultExpanded = true }
        }
        .onChange(of: ui.previewAllAnimations) { _, on in
            previewSamples.previewAllAnimations = on
            MenuBarRunner.setPreviewAllActive(on)
        }
        .onDisappear { handleDisappear() }
        .task(id: countRequest, priority: .utility) {
            await loadLibraryCount(request: countRequest)
        }
        .onChange(of: enabled) { _, on in
            if !on {
                ui.previewAllAnimations = false
                draft.previewRunnerState = nil
                ui.library = []
                ui.loadedLibraryRevision = nil
            }
        }
        .task(id: libraryRequest, priority: .utility) {
            await loadLibraryEntries(request: libraryRequest)
        })
    }

    @inline(never)
    private func headerRow(enabled: Bool) -> AnyView {
        erasedHStack(alignment: .center, spacing: 8) {
            erasedVStack(alignment: .leading, spacing: 1.5) {
                Text(L("启用动态图标"))
                    .font(.system(size: 12, weight: .medium))
                settingsText(L("空闲或锁屏时自动降频暂停"), font: .caption, style: .secondary)
            }
            Spacer(minLength: 6)
            if enabled {
                FilterChipButton(
                    title: ui.previewAllAnimations ? L("停止预览") : L("预览全部"),
                    icon: ui.previewAllAnimations ? "pause.fill" : "play.fill",
                    active: ui.previewAllAnimations,
                    compact: true
                ) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        ui.previewAllAnimations.toggle()
                    }
                }
                .help(L("同时播放状态规则与素材库中的全部动画"))
                .transition(.opacity)
            }
            SettingsSwitch(isOn: Binding(
                get: { enabled },
                set: { on in
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        store.setEnabled(on)
                        if !on { ui.previewAllAnimations = false }
                    }
                }
            ), mini: false)
        }
    }

    @inline(never)
    private func handleDisappear() {
        if ui.previewAllAnimations {
            ui.previewAllAnimations = false
            previewSamples.previewAllAnimations = false
            MenuBarRunner.setPreviewAllActive(false)
        }
        ui.library = []
        ui.loadedLibraryRevision = nil
    }

    @MainActor
    @inline(never)
    private func loadLibraryCount(request: Int?) async {
        guard request != nil else { return }
        let count = await MenuBarRunner.libraryCount()
        if !Task.isCancelled, ui.loadedLibraryRevision != ui.libraryRevision { ui.libraryCount = count }
    }

    @MainActor
    @inline(never)
    private func loadLibraryEntries(request: Int?) async {
        guard let request, ui.loadedLibraryRevision != request else { return }
        let entries = await MenuBarRunner.listLibrary()
        if !Task.isCancelled {
            ui.loadedLibraryRevision = request
            ui.library = entries
            ui.libraryCount = entries.count
        }
    }

    func resolvedRowIDs(for count: Int) -> [UUID] {
        syncStableUUIDs(ui.rowIDs, count: count)
    }

    private func tabView(for item: RunnerTab) -> AnyView {
        switch item {
        case .states: return statesTab
        case .library: return libraryTab
        case .appearance: return appearanceTab
        }
    }

    // MARK: - Segmented Tab Strip

    @inline(never)
    private var tabStrip: AnyView {
        let items = RunnerTab.allCases
        let selectedIndex = items.firstIndex(of: ui.tab) ?? 0
        let spacing: CGFloat = 3
        return AnyView(erasedZStack(alignment: .leading) {
            SlidingTrackHighlight(
                count: items.count,
                selectedIndex: selectedIndex,
                spacing: spacing,
                surface: AnyView(SegmentSurface(radius: 6, selected: true).shadow(color: .black.opacity(0.07), radius: 1.5, y: 0.5))
            )

            erasedHStack(spacing: spacing) {
                ForEach(items) { item in
                    tabButton(for: item)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(2.5)
        .background(SegmentSurface(radius: 8)))
    }

    @inline(never)
    private func tabButton(for item: RunnerTab) -> AnyView {
        let selected = ui.tab == item
        let isHovered = ui.hoveredTab == item && !selected
        let badge: Int? = {
            switch item {
            case .states: return store.states.isEmpty ? nil : store.states.count
            case .library:
                let count = ui.library.isEmpty ? ui.libraryCount : ui.library.count
                return count == 0 ? nil : count
            case .appearance: return nil
            }
        }()
        return AnyView(Button {
            guard ui.tab != item else { return }
            ui.tabDirection = item.order >= ui.tab.order ? 1 : -1
            withAnimation(PanelMotion.stage(reduced: reduced)) { ui.tab = item }
        } label: {
            erasedHStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                Text(item.title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.primary : (isHovered ? Color.primary.opacity(0.85) : Color.secondary))
                    .lineLimit(1)
                if let badge {
                    Text("\(badge)")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .padding(horizontal: 4.5, vertical: 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08))
                        )
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.045) : Color.clear)
            )
            .animation(PanelMotion.quick(reduced: reduced), value: selected)
            .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            ui.hoveredTab = over ? item : (ui.hoveredTab == item ? nil : ui.hoveredTab)
        })
    }


    // MARK: - Tab 2: Asset Library

    @inline(never)
    private var libraryTab: AnyView {
        erasedVStack(alignment: .leading, spacing: 9) {
            libraryDropZone

            if let importError = ui.importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if ui.library.isEmpty {
                EmptyStateView(
                    icon: "photo.stack",
                    title: L("素材库为空"),
                    detail: L("导入动图或宠物包后，可为不同状态分别指定图标与动作")
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(ui.library) { item in
                        libraryRow(item)
                            .transition(PanelMotion.card(reduced: reduced))
                    }
                }
            }
        }
    }

    @inline(never)
    private var libraryDropZone: AnyView {
        @Bindable var ui = ui
        return AnyView(erasedVStack(spacing: 7) {
            Image(systemName: ui.dropTargeted ? "arrow.down.doc.fill" : "square.and.arrow.down.on.square")
                .font(.system(size: 18))
                .foregroundStyle(ui.dropTargeted ? Color.accentColor : Color.secondary)
            Text(L("拖入动图或宠物包，或点击导入"))
                .font(.system(size: 12, weight: .semibold))
            settingsText(L("支持 GIF / APNG / WebP、图片文件夹及 ZIP 动画/宠物包"), font: .caption2, style: .secondary)
                .multilineTextAlignment(.center)
            erasedHStack(spacing: 8) {
                ActionButton(title: L("导入文件 / 文件夹…"), icon: "plus", prominent: true) {
                    openImportPanel(forStateIndex: nil)
                }
                ActionButton(title: "RunnerGallery", icon: "arrow.up.right.square") {
                    if let url = URL(string: "https://runcat-dev.github.io/RunnerGallery/") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(horizontal: 10, vertical: 12)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(ui.dropTargeted ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    ui.dropTargeted ? Color.accentColor : Color.primary.opacity(0.10),
                    style: StrokeStyle(lineWidth: ui.dropTargeted ? 1.5 : 0.75, dash: [4, 3])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $ui.dropTargeted) { handleDrop($0) }
        .disabled(ui.importBusy))
    }

    @inline(never)
    private func libraryRow(_ item: MenuBarRunner.LibraryEntry) -> CardBox {
        let usage = store.usage(for: item.storedPath)
        let inUse = usage.isDefault || usage.stateCount > 0

        return CardBox(
            erasedRadius: 8,
            fill: usage.isDefault ? Color.accentColor.opacity(0.06) : Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: usage.isDefault ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
            hPad: 9,
            vPad: 7,
            content: AnyView(erasedHStack(spacing: 9) {
                AsyncRunnerIconBadge(
                    style: RunnerStyle.custom.rawValue,
                    path: item.storedPath,
                    animation: nil,
                    template: item.isMonochrome,
                    playing: ui.previewAllAnimations && ui.tab == .library,
                    frameUpdates: previewSamples.runnerFrame,
                    fallbackImage: item.thumb,
                    badgeWidth: 38,
                    badgeHeight: 26,
                    batchPreview: true
                )

                libraryRowMeta(item, isDefault: usage.isDefault, stateCount: usage.stateCount, inUse: inUse)
                Spacer(minLength: 4)
                libraryRowActions(item, isDefault: usage.isDefault, inUse: inUse)
            }
            .animation(PanelMotion.quick(reduced: reduced), value: usage.isDefault))
        )
    }

    @inline(never)
    private func libraryRowMeta(_ item: MenuBarRunner.LibraryEntry, isDefault: Bool, stateCount: Int, inUse: Bool) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 2) {
            erasedHStack(spacing: 5) {
                Text(item.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if item.isPetPack {
                    StatusPill(text: L("宠物包（%d 个动作）", item.animationCount), color: .purple)
                }
            }
            erasedHStack(spacing: 5) {
                if isDefault {
                    Text(L("平时显示使用中")).font(.caption2).foregroundStyle(Color.accentColor)
                }
                if stateCount > 0 {
                    settingsText(L("%d 个状态引用", stateCount), font: .caption2, style: .secondary)
                }
                if !inUse {
                    settingsText(L("未使用"), font: .caption2, style: .tertiary)
                }
                settingsText(item.cliID, font: .system(size: 9.5, design: .monospaced), style: .tertiary, lineLimit: 1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    @inline(never)
    private func libraryRowActions(_ item: MenuBarRunner.LibraryEntry, isDefault: Bool, inUse: Bool) -> AnyView {
        erasedHStack(spacing: 9) {
            CopyActionButton(title: L("复制 ID"), mini: true) { item.cliID }
                .help(L("复制图标 ID（%@），可用于命令行 --icon 参数", item.cliID))

            if !isDefault {
                ActionButton(title: L("设为默认"), mini: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        store.setBaseAsset(item.storedPath, template: item.isMonochrome)
                        ui.importError = nil
                    }
                }
                .transition(.opacity)
            }

            EditorIconButton(
                systemName: "trash",
                help: inUse ? L("当前正在使用，无法删除") : L("从素材库删除"),
                disabled: inUse,
                destructive: true
            ) {
                deleteLibraryItem(item)
            }
        }
    }

    @inline(never)
    private func deleteLibraryItem(_ item: MenuBarRunner.LibraryEntry) {
        do {
            try MenuBarRunner.deleteFromLibrary(item.storedPath)
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                ui.library.removeAll { $0.storedPath == item.storedPath }
                ui.libraryCount = ui.library.count
                ui.libraryRevision &+= 1
                ui.importError = nil
            }
        } catch {
            ui.importError = error.localizedDescription
        }
    }

    // MARK: - Tab 3: Appearance

    @inline(never)
    private var appearanceTab: AnyView {
        erasedVStack(alignment: .leading, spacing: 10) {
            RunnerPositionRow(draft: draft, previewSamples: previewSamples, labelWidth: labelWidth, enabled: true)
            settingsText(L("在下方「显示项目」中拖拽动态图标可调整分组与顺序"), font: .caption2, style: .secondary)
            SettingsDivider(opacity: 0.4)
            appearanceColorSection
            SettingsDivider(opacity: 0.4)
            appearanceCLISection
        }
    }

    @inline(never)
    private var appearanceColorSection: AnyView {
        let colorMode = RunnerColorMode.mode(for: store.rawColor, defaultTag: "threshold")
        return erasedVStack(alignment: .leading, spacing: 6) {
            FormRow(L("默认颜色"), width: labelWidth, primary: true) {
                ChoiceChipStrip(
                    choices: [("threshold", L("跟随阈值")), ("system", L("跟随系统")), ("custom", L("自定义"))],
                    selection: Binding(
                        get: { colorMode },
                        set: { picked in
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                RunnerColorMode.apply(picked: picked, currentMode: colorMode, defaultTag: "threshold", fallbackHex: "#0A84FF") {
                                    store.setBaseColor($0)
                                }
                            }
                        }
                    ),
                    compact: true
                )
                Spacer(minLength: 0)
            }
            if colorMode == "custom" {
                FormRow("", width: labelWidth) {
                    ThresholdColorField(hex: store.rawColor ?? "", fallbackHex: "#0A84FF") {
                        store.setBaseColor($0)
                    }
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            }
            settingsText(L("仅对内置图标和开启「单色模板」的剪影生效，全彩宠物包保留原色"), font: .caption2, style: .secondary)
        }
    }

    @inline(never)
    private var appearanceCLISection: AnyView {
        erasedVStack(alignment: .leading, spacing: 5) {
            HStack {
                settingsText(L("命令行切换状态"), font: .system(size: 11, weight: .medium), style: .secondary)
                Spacer()
                CopyActionButton(title: L("复制命令"), mini: true) {
                    "\(Bundle.main.executablePath ?? "Ticker") --set-state working"
                }
            }
            settingsText(L("Ticker --set-state <状态名|auto>"), font: .system(size: 10.5, design: .monospaced), style: .secondary)
                .padding(horizontal: 8, vertical: 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }


    // MARK: - Helpers & Import

    func scaledNumberBinding(uiScale: Double, get: @escaping () -> Double?, set: @escaping (Double?) -> Void) -> Binding<String> {
        Binding(
            get: { get().map { cleanNumberString($0 / uiScale, decimals: 2) } ?? "" },
            set: { text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { set(nil) }
                else if let v = Double(trimmed), v.isFinite { set(v * uiScale) }
            }
        )
    }

    func conditionSummary(for row: RunnerDraftStore.Entry) -> String {
        switch RunnerDraftStore.trigger(of: row) {
        case "idle": return L("系统空闲")
        case "alert": return L("告警触发")
        case "manual": return L("手动")
        default:
            let metric = row["metric"] as? String ?? "cpu.usage"
            let op = row["op"] as? String ?? ">="
            let valStr = DiscreteMetricSpec.formatValue(metric: metric, rawValue: row["value"], longLabels: false)
            return "\(MetricFormat.label(metric).caption) \(op) \(valStr)"
        }
    }

    func iconSummary(style: String, path: String?, animation: String?) -> String {
        guard style == RunnerStyle.custom.rawValue else {
            return (RunnerStyle(rawValue: style) ?? .cat).title
        }
        let assetName = path.flatMap { p in
            ui.library.first(where: { $0.storedPath == p })?.displayName ?? MenuBarRunner.displayName(forStoredPath: p)
        } ?? L("自定义")
        if let animation, !animation.isEmpty {
            return L("%@（%@）", assetName, PetPack.stateLabel(animation))
        }
        return assetName
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !ui.importBusy, !matching.isEmpty else { return false }
        ui.importBusy = true
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in matching {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolved = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                if let resolved { lock.lock(); urls.append(resolved); lock.unlock() }
            }
        }
        group.notify(queue: .main) {
            if urls.isEmpty {
                ui.importBusy = false
                ui.importError = L("未选择可导入的动画或图片文件。")
            } else {
                startImport(urls, forStateIndex: nil)
            }
        }
        return true
    }

    func openImportPanel(forStateIndex stateIndex: Int?) {
        let panel = NSOpenPanel()
        panel.title = stateIndex == nil ? L("导入自定义动画") : L("导入状态图标")
        panel.message = L("支持 GIF / APNG / WebP、图片文件夹及 ZIP 动画/宠物包")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.gif, .png, .webP, .jpeg, .tiff, .heic, .zip, .folder]
        if let apng = UTType(filenameExtension: "apng") { types.append(apng) }
        panel.allowedContentTypes = types

        presentModalPanel(panel) {
            if !panel.urls.isEmpty { startImport(panel.urls, forStateIndex: stateIndex) }
        }
    }

    private func startImport(_ urls: [URL], forStateIndex stateIndex: Int?) {
        ui.importBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MenuBarRunner.importSources(urls) }
            DispatchQueue.main.async {
                ui.importBusy = false
                switch result {
                case .success(let imported):
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        if let stateIndex {
                            store.mutateState(at: stateIndex) { entry in
                                entry["style"] = RunnerStyle.custom.rawValue
                                entry["customPath"] = imported.storedPath
                                entry.removeValue(forKey: "animation")
                                entry["template"] = imported.asset.isMonochrome
                            }
                        } else {
                            draft.selectRunnerAsset(imported.storedPath, template: imported.asset.isMonochrome)
                        }
                        ui.libraryRevision &+= 1
                        ui.importError = nil
                    }
                case .failure(let error):
                    ui.importError = error.localizedDescription
                }
            }
        }
    }
}

private struct RunnerPositionRow: View {
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let labelWidth: CGFloat
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let group = enabled ? draft.menuEditorSlots().first(where: \.hasRunner) : nil
        return AnyView(FormRow(L("菜单栏位置"), width: labelWidth, primary: true) {
            settingsText(group?.title ?? L("启用后可调整分组与顺序"), font: .system(size: 11.5), style: .secondary, lineLimit: 1)
            Spacer(minLength: 4)
            if let group, group.hasMetrics, let id = MenuBarGrouping.nextGroupID(in: draft.menuItems) {
                ActionButton(title: L("移至独立分组"), icon: "rectangle.stack.badge.plus", mini: true) {
                    guard var rows = draft.rawValue(forKey: "menubar.items") as? [RunnerDraftStore.Entry],
                          let index = rows.firstIndex(where: { $0["metric"] as? String == Config.Menu.Item.runnerMetric }) else { return }
                    rows[index]["group"] = id
                    withAnimation(PanelMotion.reorder(reduced: reduced)) {
                        draft.setValue(rows, forKey: "menubar.items")
                        previewSamples.selectedSlotID = id
                    }
                }
            }
        })
    }
}
