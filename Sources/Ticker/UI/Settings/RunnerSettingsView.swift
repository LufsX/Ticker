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
    var expanded: Bool = true

    @ViewState var ui = RunnerEditorUI()
    @Environment(\.accessibilityReduceMotion) var reduced

    var store: RunnerDraftStore { RunnerDraftStore(draft: draft) }

    @inline(never)
    var body: AnyView {
        let enabled = store.enabled
        let menuVisible = previewSamples.isMenuPaneVisible
        let needsCustomPicker: Bool = {
            if ui.tab == .library { return true }
            guard ui.tab == .states else { return false }
            if ui.defaultExpanded && store.style == RunnerStyle.custom.rawValue { return true }
            if let expandedID = ui.expandedStateID,
               let idx = ui.rowIDs.firstIndex(of: expandedID) {
                let rows = store.states
                if rows.indices.contains(idx) {
                    let row = rows[idx]
                    let explicitStyle = row.string("style") ?? ""
                    let explicitPath = row.string("customPath") ?? ""
                    return explicitStyle == RunnerStyle.custom.rawValue || !explicitPath.isEmpty
                }
            }
            return false
        }()
        let libraryRequest = menuVisible && expanded && enabled && needsCustomPicker
            ? ui.libraryRevision : nil
        let countRequest = menuVisible && expanded && enabled && libraryRequest == nil && ui.loadedLibraryRevision != ui.libraryRevision ? ui.libraryRevision : nil
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            headerRow(enabled: enabled)
            if !enabled {
                RunnerPositionRow(draft: draft, previewSamples: previewSamples, labelWidth: labelWidth, enabled: false)
                    .erasedPadding(.top, 8)
            }

            StagedDisclosure(isExpanded: enabled, freezeOnCollapse: true) {
                let tabSlide = PanelMotion.slide(direction: ui.tabDirection, distance: 14, reduced: reduced)
                erasedVStack(alignment: .leading, spacing: 10) {
                    SettingsDivider()
                    tabStrip
                    if expanded {
                        ZStack(alignment: .topLeading) {
                            let currentTab = ui.tab
                            tabView(for: currentTab)
                                .id(currentTab)
                                .erasedTransition(tabSlide)
                        }
                        .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
                        .clipped()
                    }
                }
                .erasedPadding(.top, 9)
            }
        }
        .onChange(of: expanded, initial: true) { _, isExpanded in
            if isExpanded && store.states.isEmpty && !ui.defaultExpanded {
                ui.defaultExpanded = true
            }
        }
        .onChange(of: menuVisible) { _, visible in
            if !visible { handleDisappear() }
        }
        .onDisappear { handleDisappear() }
        .task(id: countRequest, priority: .utility) {
            await loadLibraryCount(request: countRequest)
        }
        .onChange(of: enabled) { _, on in
            if !on {
                previewSamples.previewAllAnimations = false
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
                uiText(L("显示动态图标"), size: 12, weight: .medium)
                uiCaption(L("空闲或锁屏时自动暂停"))
            }
            Spacer(minLength: 6)
            if enabled {
                FilterChipButton(
                    title: previewSamples.previewAllAnimations ? L("停止预览") : L("预览全部"),
                    icon: previewSamples.previewAllAnimations ? "pause.fill" : "play.fill",
                    active: previewSamples.previewAllAnimations,
                    compact: true
                ) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        previewSamples.previewAllAnimations.toggle()
                    }
                }
                .erasedHelp(L("同时播放列表中的全部动画"))
                .erasedTransition()
            }
            SettingsSwitch(isOn: Binding(
                get: { enabled },
                set: { on in
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        store.setEnabled(on)
                        if !on { previewSamples.previewAllAnimations = false }
                    }
                }
            ), mini: false)
        }
    }

    @inline(never)
    private func handleDisappear() {
        if previewSamples.previewAllAnimations { previewSamples.previewAllAnimations = false }
        ui.library = []
        ui.loadedLibraryRevision = nil
    }

    @MainActor
    @inline(never)
    private func loadLibraryCount(request: Int?) async {
        guard request != nil else { return }
        let count = await MenuBarRunner.libraryCount()
        if !Task.isCancelled, previewSamples.isMenuPaneVisible, ui.loadedLibraryRevision != ui.libraryRevision {
            ui.libraryCount = count
        }
    }

    @MainActor
    @inline(never)
    private func loadLibraryEntries(request: Int?) async {
        guard let request, ui.loadedLibraryRevision != request else { return }
        let entries = await MenuBarRunner.listLibrary()
        if !Task.isCancelled, previewSamples.isMenuPaneVisible {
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
        .erasedFixedSize(horizontal: false, vertical: true)
        .erasedPadding(2.5)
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
        return erasedPlainButton {
            guard ui.tab != item else { return }
            ui.tabDirection = item.order >= ui.tab.order ? 1 : -1
            withAnimation(PanelMotion.stage(reduced: reduced)) { ui.tab = item }
        } label: {
            erasedHStack(spacing: 4) {
                uiIcon(item.icon, size: 10, weight: selected ? .semibold : .regular, color: selected ? .accentColor : (isHovered ? .primary : .secondary))
                uiText(item.title, size: 11, weight: selected ? .semibold : .medium, color: selected ? .primary : (isHovered ? primaryInk(0.85) : .secondary), lineLimit: 1)
                if let badge {
                    uiText("\(badge)", size: 9.5, weight: .semibold, color: selected ? .accentColor : .secondary, monospacedDigit: true)
                        .padding(horizontal: 4.5, vertical: 1)
                        .erasedCapsuleSurface(fill: selected ? accentInk(0.16) : primaryInk(0.08))
                }
            }
            .erasedFlexFrame(maxWidth: .infinity)
            .erasedPadding(.vertical, 5)
            .erasedRoundedFill(isHovered ? primaryInk(0.045) : Color.clear, radius: 6)
            .erasedMotion(.quick, reduced: reduced, value: selected)
            .erasedMotion(.quick, reduced: reduced, value: isHovered)
            .erasedContentRect()
        }
        .erasedOnHover { over in
            ui.hoveredTab = over ? item : (ui.hoveredTab == item ? nil : ui.hoveredTab)
        }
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
                    title: L("暂无素材"),
                    detail: L("导入后可分配给不同状态")
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(ui.library) { item in
                        libraryRow(item)
                            .erasedTransition(.card, reduced: reduced)
                    }
                }
            }
        }
    }

    @inline(never)
    private var libraryDropZone: AnyView {
        @Bindable var ui = ui
        return AnyView(erasedVStack(spacing: 7) {
            uiIcon(ui.dropTargeted ? "arrow.down.doc.fill" : "square.and.arrow.down.on.square", size: 18, color: ui.dropTargeted ? .accentColor : .secondary)
            uiText(L("拖入动图或宠物包"), size: 12, weight: .semibold)
            uiCaption(L("支持 GIF、APNG、WebP、图片文件夹及 ZIP"), small: true)
                .multilineTextAlignment(.center)
            erasedHStack(spacing: 8) {
                ActionButton(title: L("导入…"), icon: "plus", prominent: true) {
                    openImportPanel(forStateIndex: nil)
                }
                ActionButton(title: "RunnerGallery", icon: "arrow.up.right.square") {
                    if let url = URL(string: "https://runcat-dev.github.io/RunnerGallery/") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .erasedPadding(.top, 2)
        }
        .erasedFlexFrame(maxWidth: .infinity)
        .padding(horizontal: 10, vertical: 12)
        .erasedRoundedFill(ui.dropTargeted ? accentInk(0.10) : primaryInk(0.035), radius: 9)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    ui.dropTargeted ? Color.accentColor : primaryInk(0.10),
                    style: StrokeStyle(lineWidth: ui.dropTargeted ? 1.5 : 0.75, dash: [4, 3])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $ui.dropTargeted) { handleDrop($0) }
        .erasedDisabled(ui.importBusy))
    }

    @inline(never)
    private func libraryRow(_ item: MenuBarRunner.LibraryEntry) -> AnyView {
        let usage = store.usage(for: item.storedPath)
        let inUse = usage.isDefault || usage.stateCount > 0

        return CardBox(
            erasedRadius: 8,
            fill: usage.isDefault ? accentInk(0.06) : Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: usage.isDefault ? accentInk(0.35) : primaryInk(0.08),
            hPad: 9,
            vPad: 7,
            content: erasedHStack(spacing: 9) {
                AsyncRunnerIconBadge(
                    style: RunnerStyle.custom.rawValue,
                    path: item.storedPath,
                    animation: nil,
                    template: item.isMonochrome,
                    playing: previewSamples.previewAllAnimations && ui.tab == .library,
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
            .erasedMotion(.quick, reduced: reduced, value: usage.isDefault)
        )
    }

    @inline(never)
    private func libraryRowMeta(_ item: MenuBarRunner.LibraryEntry, isDefault: Bool, stateCount: Int, inUse: Bool) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 2) {
            erasedHStack(spacing: 5) {
                uiText(item.displayName, size: 12, weight: .semibold, lineLimit: 1)
                if item.isPetPack {
                    StatusPill(text: L("宠物包（%d 个动作）", item.animationCount), color: .purple)
                }
            }
            erasedHStack(spacing: 5) {
                if isDefault {
                    uiText(L("默认图标"), size: 10, color: .accentColor)
                }
                if stateCount > 0 {
                    uiCaption(L("%d 个状态使用", stateCount), small: true)
                }
                if !inUse {
                    uiCaption(L("未使用"), small: true, style: .tertiary)
                }
                uiText(item.cliID, size: 9.5, design: .monospaced, style: .tertiary, lineLimit: 1, truncation: .middle)
                    .textSelection(.enabled)
            }
        }
    }

    @inline(never)
    private func libraryRowActions(_ item: MenuBarRunner.LibraryEntry, isDefault: Bool, inUse: Bool) -> AnyView {
        erasedHStack(spacing: 9) {
            CopyActionButton(title: L("复制 ID"), mini: true) { item.cliID }
                .erasedHelp(L("复制图标 ID（%@），可用于命令行 --icon 参数", item.cliID))

            if !isDefault {
                ActionButton(title: L("设为默认"), mini: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        store.setBaseAsset(item.storedPath, template: item.isMonochrome)
                        ui.importError = nil
                    }
                }
                .erasedTransition()
            }

            EditorIconButton(
                systemName: "trash",
                help: inUse ? L("使用中，无法删除") : L("从素材库删除"),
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
            uiCaption(L("可在下方「显示项目」拖拽调整位置"), small: true)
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
                .erasedTransition()
            }
            uiCaption(L("仅对内置图标与单色模板生效"), small: true)
        }
    }

    @inline(never)
    private var appearanceCLISection: AnyView {
        erasedVStack(alignment: .leading, spacing: 5) {
            erasedHStack {
                uiText(L("命令行切换状态"), size: 11, weight: .medium, style: .secondary)
                Spacer()
                CopyActionButton(title: L("复制命令"), mini: true) {
                    "\(Bundle.main.executablePath ?? "Ticker") --set-state working"
                }
            }
            uiText(L("Ticker --set-state <状态名|auto>"), size: 10.5, design: .monospaced, style: .secondary)
                .padding(horizontal: 8, vertical: 5)
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
                .erasedRoundedFill(primaryInk(0.045), radius: 6)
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
            let metric = row.string("metric") ?? "cpu.usage"
            let op = row.string("op") ?? ">="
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
        panel.message = L("支持 GIF、APNG、WebP、图片文件夹及 ZIP")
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
                            store.setStateAsset(at: stateIndex, path: imported.storedPath, template: imported.asset.isMonochrome)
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
        return FormRow(L("菜单栏位置"), width: labelWidth, primary: true) {
            uiText(group?.title ?? L("启用后可调整分组与顺序"), size: 11.5, style: .secondary, lineLimit: 1)
            Spacer(minLength: 4)
            if let group, group.hasMetrics, let id = MenuBarGrouping.nextGroupID(in: draft.menuItems) {
                ActionButton(title: L("移至独立分组"), icon: "rectangle.stack.badge.plus", mini: true) {
                    guard var rows = draft.rawValue(forKey: "menubar.items") as? [RunnerDraftStore.Entry],
                          let index = rows.firstIndex(where: { $0.string("metric") == Config.Menu.Item.runnerMetric }) else { return }
                    rows[index]["group"] = id
                    withAnimation(PanelMotion.reorder(reduced: reduced)) {
                        draft.setValue(rows, forKey: "menubar.items")
                        previewSamples.selectedSlotID = id
                    }
                }
            }
        }
    }
}
