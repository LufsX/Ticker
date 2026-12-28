import AppKit
import CoreText
import SwiftUI

// MARK: - Detached AppKit Popover (Avoids SwiftUI .popover + LazyVStack Update Loop)

@MainActor
private final class DetachedPopover: NSObject, NSPopoverDelegate {
    static let shared = DetachedPopover()

    private var popover: NSPopover?
    private weak var anchor: NSView?

    func close(from view: NSView? = nil) {
        if let view, anchor !== view { return }
        if let active = popover {
            active.contentViewController?.view.window?.makeFirstResponder(nil)
            active.performClose(nil)
            if popover === active {
                active.contentViewController = nil
                active.delegate = nil
                popover = nil
                anchor = nil
            }
        } else {
            popover = nil
            anchor = nil
        }
    }

    func toggle(from view: NSView?, @ErasedViewBuilder content: () -> AnyView) {
        guard let view, view.window != nil else { return }
        if popover?.isShown == true, anchor === view {
            close()
            return
        }
        show(from: view, body: content())
    }

    @inline(never)
    private func show(from view: NSView, body: AnyView) {
        close()
        let next = NSPopover()
        next.behavior = .transient
        next.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        next.delegate = self
        next.appearance = view.effectiveAppearance
        let controller = NSHostingController(rootView: PanelGlassRoot(content: body))
        controller.sizingOptions = [.preferredContentSize]
        next.contentViewController = controller
        popover = next
        anchor = view
        next.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func popoverWillClose(_ notification: Notification) {
        (notification.object as? NSPopover)?.contentViewController?.view.window?.makeFirstResponder(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover {
            closed.contentViewController = nil
            closed.delegate = nil
            if closed === popover {
                popover = nil
                anchor = nil
            }
        }
    }
}

private struct PopoverAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        box.view = v
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        DetachedPopover.shared.close(from: nsView)
    }
}

// MARK: - On-Demand Font Family Picker (Avoids Eager 400-Font ATS Catalog Load)

// An inspector can show six font menus. Build only the selected entries until
// a menu opens, including any custom value already present in the configuration.
struct FontOptionPicker: NSViewRepresentable {
    enum Kind: Hashable {
        case family(allowInherit: Bool)
        case weight
        case size(caption: Bool)

        func title(for value: String) -> String {
            switch self {
            case .family:
                switch value {
                case "": return L("跟随默认")
                case "System-Regular": return L("系统字体")
                case "System-Bold": return L("系统字体（粗体）")
                default: return value
                }
            case .weight:
                return value.isEmpty ? L("跟随默认") : MenuBarFontWeight(rawValue: value)?.title ?? value
            case .size:
                guard let size = Double(value) else { return L("跟随默认") }
                return "\(cleanNumberString(size)) pt"
            }
        }

        private static let presetFamilies = ["SF Mono", "Menlo", "Monaco", "Helvetica Neue", "Avenir Next", "PingFang SC", "DIN Alternate"]

        func isPreset(_ value: String) -> Bool {
            switch self {
            case .family(let allowInherit):
                if allowInherit && value.isEmpty { return true }
                return value == "System-Regular" || Self.presetFamilies.contains(value)
            case .weight:
                return value.isEmpty || MenuBarFontWeight(rawValue: value) != nil
            case .size(let caption):
                if value.isEmpty { return true }
                guard let v = Double(value) else { return false }
                if caption {
                    let steps = (v - 5.0) * 2.0
                    return v >= 5.0 && v <= 11.0 && abs(steps - steps.rounded()) < 1e-6
                }
                return v >= 6.0 && v <= 16.0 && abs(v - v.rounded()) < 1e-6
            }
        }

        func populate(_ menu: NSMenu, selection: String) {
            func add(_ value: String) {
                let item = NSMenuItem(title: title(for: value), action: nil, keyEquivalent: "")
                item.representedObject = value
                menu.addItem(item)
            }
            switch self {
            case .family(let allowInherit):
                if allowInherit { add("") }
                add("System-Regular")
                menu.addItem(.separator())
                for name in Self.presetFamilies {
                    add(name)
                }
            case .weight:
                add("")
                menu.addItem(.separator())
                for weight in MenuBarFontWeight.allCases { add(weight.rawValue) }
            case .size(let caption):
                add("")
                let sizes = caption ? stride(from: 5.0, through: 11.0, by: 0.5) : stride(from: 6.0, through: 16.0, by: 1.0)
                for size in sizes { add(String(size)) }
            }
            if !selection.isEmpty, !menu.items.contains(where: { $0.representedObject as? String == selection }) {
                menu.addItem(.separator())
                add(selection)
            }
        }
    }

    private struct Schema: Hashable {
        let kind: Kind
        let language: AppLanguage.Resolved
        let customSelection: String?
    }

    let label: String
    let kind: Kind
    @Binding var selection: String

    func makeNSView(context: Context) -> LazyPopUpButton {
        LazyPopUpButton.makeConfigured()
    }

    func updateNSView(_ button: LazyPopUpButton, context: Context) {
        button.updateMaterial(usesGlass: context.environment.usesPanelGlass)
        let current = selection
        let binding = $selection
        let custom = kind.isPreset(current) ? nil : current
        button.onSelect = { binding.wrappedValue = $0 }
        button.populate = { [kind] menu in kind.populate(menu, selection: current) }
        button.updateClosedSelection(
            label: label, selection: current, title: kind.title(for: current),
            tag: Schema(kind: kind, language: L10n.resolved, customSelection: custom)
        )
    }

    static func dismantleNSView(_ button: LazyPopUpButton, coordinator: ()) {
        button.dismantle()
    }
}

struct FontFamilyPicker: View {
    @Binding var selection: String
    var allowInherit: Bool = false

    @ViewState private var anchorBox = PopoverAnchor.Box()
    @MainActor static func releaseTransientCaches() {
        DetachedPopover.shared.close()
    }

    @inline(never)
    var body: AnyView {
        erasedHStack(spacing: 4) {
            FontOptionPicker(label: L("字体"), kind: .family(allowInherit: allowInherit), selection: $selection)
                .erasedFlexFrame(maxWidth: .infinity)

            erasedPlainButton {
                let current = selection
                let apply = selectionBindingSetter
                DetachedPopover.shared.toggle(from: anchorBox.view) {
                    FontBrowserPopover(
                        allFamilies: ((CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []).sorted(),
                        initialSelection: current,
                        onSelect: { picked in
                            apply(picked)
                            DetachedPopover.shared.close()
                        }
                    )
                }
            } label: {
                uiIcon("textformat", size: 10.5, style: .secondary)
                    .erasedFrame(width: 22, height: 22)
                    .controlSurface(radius: 5, fill: primaryInk(0.06))
            }
            .background(PopoverAnchor(box: anchorBox))
            .erasedHelp(L("浏览全部系统字体"))
        }
    }

    private var selectionBindingSetter: (String) -> Void {
        let binding = $selection
        return { binding.wrappedValue = $0 }
    }
}

// MARK: - On-Demand Swatch + ColorPicker Field

struct ThresholdColorField: View {
    let hex: String
    let fallbackHex: String
    let onChange: (String) -> Void

    @ViewState private var anchorBox = PopoverAnchor.Box()
    private static var swatches: [String] {
        "#34C759 #30D158 #0A84FF #64D2FF #FF9F0A #FFD60A #FF453A #BF5AF2 #FFFFFF #8E8E93".split(separator: " ").map(String.init)
    }

    @inline(never)
    var body: AnyView {
        let swatchColor = Color(hex: hex) ?? Color(hex: fallbackHex) ?? .accentColor
        return erasedHStack(spacing: 5) {
            erasedPlainButton {
                DetachedPopover.shared.toggle(from: anchorBox.view) {
                    ColorPalettePopover(
                        hex: hex,
                        swatchColor: swatchColor,
                        swatches: Self.swatches,
                        onPick: { code in
                            onChange(code)
                            DetachedPopover.shared.close()
                        },
                        onCustom: onChange
                    )
                }
            } label: {
                Color.clear
                    .erasedFrame(width: 22, height: 22)
                    .cardSurface(radius: 5, fill: swatchColor, stroke: primaryInk(0.22), lineWidth: 0.75)
            }
            .background(PopoverAnchor(box: anchorBox))
            .erasedHelp(L("选择颜色"))

            TextField("#RRGGBB", text: Binding(
                get: { hex },
                set: onChange
            ))
            .tickerTextField()
            .font(.system(size: 10.5).monospaced())
            .accessibilityLabel(L("十六进制色值"))
        }
    }
}

private struct FontBrowserPopover: View {
    let allFamilies: [String]
    let initialSelection: String
    let onSelect: (String) -> Void

    @ViewState private var search = ""
    @ViewState private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let matches = search.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(search) }
        return erasedVStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索系统字体…"), text: $search)
                .tickerTextField()
            ScrollView {
                AnyView(LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches, id: \.self) { family in
                        let isHovered = hovered == family
                        let isSelected = initialSelection == family
                        erasedPlainButton {
                            onSelect(family)
                        } label: {
                            erasedHStack {
                                uiText(family, size: 12)
                                Spacer()
                                if isSelected {
                                    uiIcon("checkmark", size: 10, weight: .semibold, color: .accentColor)
                                }
                            }
                            .padding(horizontal: 8, vertical: 5)
                            .erasedRoundedFill(isHovered ? primaryInk(0.08) : Color.clear, radius: 6)
                            .erasedMotion(.micro, reduced: reduced, value: isHovered)
                            .erasedContentRect()
                        }
                        .erasedOnHover { over in
                            if over { hovered = family } else if hovered == family { hovered = nil }
                        }
                    }
                })
                .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
                .stabilizeVerticalScroll()
            }
            .erasedFrame(width: 220, height: 220)
        }
        .erasedPadding(10)
        .focusEffectDisabled()
        .erasedOnDisappear { hovered = nil }
    }
}

private struct ColorPalettePopover: View {
    let hex: String
    let swatchColor: Color
    let swatches: [String]
    let onPick: (String) -> Void
    let onCustom: (String) -> Void

    @ViewState private var hoveredCode: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return erasedVStack(alignment: .leading, spacing: 8) {
            uiCaption(L("常用告警色"))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 5), spacing: 6) {
                ForEach(swatches, id: \.self) { code in
                    let isSelected = hex.uppercased() == code
                    let isHovered = hoveredCode == code
                    erasedPlainButton {
                        onPick(code)
                    } label: {
                        Circle()
                            .fill(Color(hex: code) ?? .gray)
                            .erasedFrame(width: 20, height: 20)
                            .scaleEffect(isHovered && !reduced ? 1.14 : 1.0)
                            .overlay(Circle().strokeBorder(isSelected ? Color.primary : primaryInk(0.2), lineWidth: isSelected ? 2 : 0.75))
                            .erasedMotion(.tactile, reduced: reduced, value: isHovered)
                    }
                    .erasedOnHover { over in
                        hoveredCode = over ? code : (hoveredCode == code ? nil : hoveredCode)
                    }
                }
            }
            Divider()
            ColorPicker(L("更多颜色…"), selection: Binding(
                get: { swatchColor },
                set: { picked in
                    if let out = picked.toHex(), out.caseInsensitiveCompare(hex) != .orderedSame {
                        onCustom(out)
                    }
                }
            ), supportsOpacity: false)
            .font(.caption)
        }
        .erasedPadding(10)
        .erasedFrame(width: 164)
        .focusEffectDisabled()
        .erasedOnDisappear { hoveredCode = nil }
    }
}

// MARK: - Simple Wrapping Flow Layout for Chips (macOS 14 Layout protocol)

struct FlowChipRow: Layout {
    var spacing: CGFloat = 6
    var constrainWidth = false

    struct Cache {
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    private func resolvedSizes(maxWidth: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGSize] {
        if cache.sizes.count != subviews.count { updateCache(&cache, subviews: subviews) }
        guard constrainWidth, maxWidth.isFinite else { return cache.sizes }
        return subviews.indices.map { i in
            let unspec = cache.sizes[i]
            if unspec.width <= maxWidth { return unspec }
            let wrapped = subviews[i].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            return CGSize(width: min(wrapped.width, maxWidth), height: wrapped.height)
        }
    }

    private func layoutRows(
        maxWidth: CGFloat,
        origin: CGPoint = .zero,
        sizes: [CGSize],
        place: ((Int, CGPoint, CGSize) -> Void)? = nil
    ) -> CGSize {
        var x = origin.x
        var y = origin.y
        var rowHeight: CGFloat = 0
        for (i, size) in sizes.enumerated() {
            if x > origin.x && x + size.width > origin.x + maxWidth {
                x = origin.x
                y += rowHeight + spacing
                rowHeight = 0
            }
            let width = constrainWidth ? min(size.width, maxWidth) : size.width
            place?(i, CGPoint(x: x, y: y), CGSize(width: width, height: size.height))
            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x - origin.x, height: (y - origin.y) + rowHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let maxW = proposal.width ?? .infinity
        return layoutRows(maxWidth: maxW, sizes: resolvedSizes(maxWidth: maxW, subviews: subviews, cache: &cache))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let sizes = resolvedSizes(maxWidth: bounds.width, subviews: subviews, cache: &cache)
        _ = layoutRows(maxWidth: bounds.width, origin: bounds.origin, sizes: sizes) { i, point, size in
            subviews[i].place(at: point, proposal: ProposedViewSize(size))
        }
    }
}

// MARK: - Metric Menu

struct MetricMenuTarget {
    let id: String
    let title: String
    let isNew: Bool
}

@MainActor
final class NativeMetricMenuPresenter: NSObject, NSMenuDelegate {
    private enum Submenu {
        case categories
        case metrics(MetricGroup)
        case cores
    }

    private final class PayloadBox: NSObject {
        let metric: String
        let targetID: String
        init(metric: String, targetID: String) {
            self.metric = metric
            self.targetID = targetID
        }
    }

    private let groups = TickerMeta.metricGroups(includeCores: false)
    private let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    private let metricsByGroup: [String: Set<String>]
    private let allExistingMetrics: Set<String>
    private let onSelect: (String, String) -> Void
    private var submenus: [ObjectIdentifier: (String, Submenu)] = [:]

    private init(rows: [[String: Any]], onSelect: @escaping (String, String) -> Void) {
        var byGroup: [String: Set<String>] = [:]
        var all = Set<String>()
        for row in rows {
            guard let key = row.string("metric"), key != Config.Menu.Item.runnerMetric else { continue }
            let gid = row.string("group") ?? MenuBarGrouping.main
            byGroup[gid, default: []].insert(key)
            all.insert(key)
        }
        self.metricsByGroup = byGroup
        self.allExistingMetrics = all
        self.onSelect = onSelect
    }

    @inline(never)
    static func popUp(
        from view: NSView?,
        primary: MetricMenuTarget,
        others: [MetricMenuTarget] = [],
        showPrimaryHeader: Bool = false,
        rows: [[String: Any]],
        onSelect: @escaping (String, String) -> Void
    ) {
        guard let view, view.window != nil else { return }
        let presenter = NativeMetricMenuPresenter(rows: rows, onSelect: onSelect)
        let menu = presenter.buildRootMenu(primary, others: others, showPrimaryHeader: showPrimaryHeader)
        let origin = NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 3 : -3)
        // NSMenu keeps its delegate and item targets weak during synchronous tracking.
        withExtendedLifetime(presenter) {
            _ = menu.popUp(positioning: nil, at: origin, in: view)
        }
    }

    private func buildRootMenu(_ primary: MetricMenuTarget, others: [MetricMenuTarget], showPrimaryHeader: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if showPrimaryHeader || !others.isEmpty {
            menu.addItem(.sectionHeader(title: L("添加到「%@」", primary.title)))
        }
        appendCategoryItems(to: menu, targetID: primary.id)
        if !others.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: L("添加到其他分组")))
            for target in others {
                let title = target.isNew ? "+ \(target.title)" : target.title
                let icon = target.isNew ? "rectangle.stack.badge.plus" : "square.stack.3d.up"
                addSubmenu(.categories, to: menu, targetID: target.id, title: title, icon: icon)
            }
        }
        return menu
    }

    private func appendCategoryItems(to menu: NSMenu, targetID: String) {
        for group in groups {
            addSubmenu(.metrics(group), to: menu, targetID: targetID, title: group.title, icon: group.icon)
        }
    }

    private func addSubmenu(_ kind: Submenu, to menu: NSMenu, targetID: String, title: String, icon: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(symbolConfig)
        let sub = NSMenu()
        sub.autoenablesItems = false
        sub.delegate = self
        submenus[ObjectIdentifier(sub)] = (targetID, kind)
        item.submenu = sub
        menu.addItem(item)
    }

    private func makeMetricItem(key: String, targetID: String) -> NSMenuItem {
        let item = NSMenuItem(
            title: MetricFormat.label(key).name,
            action: #selector(handlePick(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = PayloadBox(metric: key, targetID: targetID)
        if metricsByGroup[targetID]?.contains(key) == true {
            item.state = .on
        } else if allExistingMetrics.contains(key) {
            item.state = .mixed
        }
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let (targetID, kind) = submenus.removeValue(forKey: ObjectIdentifier(menu)) else { return }
        switch kind {
        case .categories:
            appendCategoryItems(to: menu, targetID: targetID)
        case .cores:
            for i in 0..<ProcessInfo.processInfo.processorCount {
                menu.addItem(makeMetricItem(key: "cpu.core.\(i)", targetID: targetID))
            }
        case .metrics(let group):
            for key in group.keys {
                menu.addItem(makeMetricItem(key: key, targetID: targetID))
            }
            if group.id == "cpu", ProcessInfo.processInfo.processorCount > 0 {
                menu.addItem(.separator())
                addSubmenu(.cores, to: menu, targetID: targetID, title: L("单核占用"), icon: "cpu")
            }
        }
    }

    @objc private func handlePick(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? PayloadBox else { return }
        onSelect(box.metric, box.targetID)
    }
}

struct NativeMetricMenuButton: View {
    let openMenu: (NSView?) -> Void
    @ErasedViewBuilder let content: (@escaping () -> Void) -> AnyView
    @ViewState private var anchorBox = PopoverAnchor.Box()

    var body: AnyView {
        AnyView(content { openMenu(anchorBox.view) }
            .background(PopoverAnchor(box: anchorBox)))
    }
}
