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

    @inline(never)
    func toggle(from view: NSView?, @ErasedViewBuilder content: () -> AnyView) {
        guard let view, view.window != nil else { return }
        if popover?.isShown == true, anchor === view {
            close()
            return
        }
        close()
        let next = NSPopover()
        next.behavior = .transient
        next.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        next.delegate = self
        next.appearance = view.effectiveAppearance
        let controller = NSHostingController(rootView: content())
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
                case "": return L("跟随默认字体")
                case "System-Regular": return L("系统字体")
                case "System-Bold": return L("系统字体（粗体）")
                default: return value
                }
            case .weight:
                return value.isEmpty ? L("跟随默认") : MenuBarFontWeight(rawValue: value)?.title ?? value
            case .size:
                guard let size = Double(value) else { return L("跟随默认") }
                return L("%@ pt", cleanNumberString(size))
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
                for name in ["SF Mono", "Menlo", "Monaco", "Helvetica Neue", "Avenir Next", "PingFang SC", "DIN Alternate"] {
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
        let selection: String
    }

    let label: String
    let kind: Kind
    @Binding var selection: String

    func makeNSView(context: Context) -> LazyPopUpButton {
        LazyPopUpButton.makeConfigured()
    }

    func updateNSView(_ button: LazyPopUpButton, context: Context) {
        let current = selection
        let binding = $selection
        button.onSelect = { binding.wrappedValue = $0 }
        button.populate = { [kind] menu in kind.populate(menu, selection: current) }
        button.updateClosedSelection(
            label: label, selection: current, title: kind.title(for: current),
            tag: Schema(kind: kind, language: L10n.resolved, selection: current)
        )
    }

    static func dismantleNSView(_ button: LazyPopUpButton, coordinator: ()) {
        button.dismantle()
    }
}

struct FontFamilyPicker: View {
    @Binding var selection: String
    var allowInherit: Bool = false

    @State private var anchorBox = PopoverAnchor.Box()
    @MainActor static func releaseTransientCaches() {
        DetachedPopover.shared.close()
    }

    var body: some View {
        erasedHStack(spacing: 4) {
            FontOptionPicker(label: L("字体"), kind: .family(allowInherit: allowInherit), selection: $selection)
                .frame(maxWidth: .infinity)

            Button {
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
                settingsSymbol("textformat", font: .system(size: 10.5), style: .secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .background(PopoverAnchor(box: anchorBox))
            .help(L("浏览全部系统字体"))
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

    @State private var anchorBox = PopoverAnchor.Box()
    private static var swatches: [String] {
        "#34C759 #30D158 #0A84FF #64D2FF #FF9F0A #FFD60A #FF453A #BF5AF2 #FFFFFF #8E8E93".split(separator: " ").map(String.init)
    }

    var body: some View {
        let swatchColor = Color(hex: hex) ?? Color(hex: fallbackHex) ?? .accentColor
        erasedHStack(spacing: 5) {
            Button {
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
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(swatchColor)
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .background(PopoverAnchor(box: anchorBox))
            .help(L("选择颜色"))

            TextField("#RRGGBB", text: Binding(
                get: { hex },
                set: onChange
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 10.5).monospaced())
            .accessibilityLabel(L("十六进制色值"))
        }
    }
}

private struct FontBrowserPopover: View {
    let allFamilies: [String]
    let initialSelection: String
    let onSelect: (String) -> Void

    @State private var search = ""
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let matches = search.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(search) }
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索系统字体…"), text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                AnyView(LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches, id: \.self) { family in
                        let isHovered = hovered == family
                        let isSelected = initialSelection == family
                        Button {
                            onSelect(family)
                        } label: {
                            erasedHStack {
                                Text(family).font(.system(size: 12))
                                Spacer()
                                if isSelected {
                                    settingsSymbol("checkmark", font: .system(size: 10, weight: .semibold), tint: Color.accentColor)
                                }
                            }
                            .padding(horizontal: 8, vertical: 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .animation(PanelMotion.micro(reduced: reduced), value: isHovered)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { over in
                            if over { hovered = family } else if hovered == family { hovered = nil }
                        }
                    }
                })
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .stabilizeVerticalScroll()
            }
            .frame(width: 220, height: 220)
        }
        .padding(10)
        .focusEffectDisabled()
        .onDisappear { hovered = nil })
    }
}

private struct ColorPalettePopover: View {
    let hex: String
    let swatchColor: Color
    let swatches: [String]
    let onPick: (String) -> Void
    let onCustom: (String) -> Void

    @State private var hoveredCode: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            settingsText(L("常用告警色"), font: .caption, style: .secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 5), spacing: 6) {
                ForEach(swatches, id: \.self) { code in
                    let isSelected = hex.uppercased() == code
                    let isHovered = hoveredCode == code
                    Button {
                        onPick(code)
                    } label: {
                        Circle()
                            .fill(Color(hex: code) ?? .gray)
                            .frame(width: 20, height: 20)
                            .scaleEffect(isHovered && !reduced ? 1.14 : 1.0)
                            .overlay(Circle().strokeBorder(isSelected ? Color.primary : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 0.75))
                            .animation(PanelMotion.tactile(reduced: reduced), value: isHovered)
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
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
        .padding(10)
        .frame(width: 164)
        .focusEffectDisabled()
        .onDisappear { hoveredCode = nil })
    }
}

// MARK: - Simple Wrapping Flow Layout for Chips (macOS 14 Layout protocol)

struct FlowChipRow: Layout {
    var spacing: CGFloat = 6

    struct Cache {
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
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
            place?(i, CGPoint(x: x, y: y), size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x - origin.x, height: (y - origin.y) + rowHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.sizes.count != subviews.count { updateCache(&cache, subviews: subviews) }
        return layoutRows(maxWidth: proposal.width ?? .infinity, sizes: cache.sizes)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.sizes.count != subviews.count { updateCache(&cache, subviews: subviews) }
        _ = layoutRows(maxWidth: bounds.width, origin: bounds.origin, sizes: cache.sizes) { i, point, size in
            subviews[i].place(at: point, proposal: ProposedViewSize(size))
        }
    }
}
