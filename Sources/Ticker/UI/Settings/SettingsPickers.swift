import AppKit
import CoreText
import SwiftUI

// MARK: - Detached AppKit Popover (Avoids SwiftUI .popover + LazyVStack Update Loop)

@MainActor
private final class DetachedPopover: NSObject, NSPopoverDelegate {
    static let shared = DetachedPopover()

    private var popover: NSPopover?
    private weak var anchor: NSView?

    func close() {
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

    func toggle<Content: View>(from view: NSView?, @ViewBuilder content: () -> Content) {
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
        let controller = NSHostingController(rootView: AnyView(content()))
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
}

// MARK: - On-Demand Font Family Picker (Avoids Eager 400-Font ATS Catalog Load)

struct FontFamilyPicker: View {
    @Binding var selection: String
    var allowInherit: Bool = false

    @State private var anchorBox = PopoverAnchor.Box()
    private static var cachedFamilies: [String]?

    @MainActor static func releaseTransientCaches() {
        cachedFamilies = nil
        DetachedPopover.shared.close()
    }

    private static var curated: [String] {
        "SF Mono|Menlo|Monaco|Helvetica Neue|Avenir Next|PingFang SC|DIN Alternate".split(separator: "|").map(String.init)
    }

    private static func loadAllFamilies() -> [String] {
        if let cachedFamilies { return cachedFamilies }
        let loaded = ((CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []).sorted()
        cachedFamilies = loaded
        return loaded
    }

    private var presetValues: [String] {
        var list = ["System-Regular"] + Self.curated
        if allowInherit { list.insert("", at: 0) }
        return list
    }

    var body: some View {
        HStack(spacing: 4) {
            Picker(L("字体"), selection: $selection) {
                if allowInherit { Text(L("跟随默认字体")).tag("") }
                Text(L("系统字体")).tag("System-Regular")
                Divider()
                ForEach(Self.curated, id: \.self) { Text($0).tag($0) }
                if !presetValues.contains(selection), !selection.isEmpty {
                    Divider()
                    Text(selection == "System-Bold" ? L("系统字体（粗体）") : selection).tag(selection)
                }
            }
            .labelsHidden()

            Button {
                let families = Self.loadAllFamilies()
                let current = selection
                let apply = selectionBindingSetter
                DetachedPopover.shared.toggle(from: anchorBox.view) {
                    FontBrowserPopover(
                        allFamilies: families,
                        initialSelection: current,
                        onSelect: { picked in
                            apply(picked)
                            DetachedPopover.shared.close()
                        }
                    )
                }
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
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
        HStack(spacing: 5) {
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

    var body: some View {
        let matches = search.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(search) }
        AnyView(VStack(alignment: .leading, spacing: 8) {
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
                            HStack {
                                Text(family).font(.system(size: 12))
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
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
        })
        .padding(10)
        .focusEffectDisabled()
        .onDisappear { hovered = nil }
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

    var body: some View {
        AnyView(VStack(alignment: .leading, spacing: 8) {
            Text(L("常用告警色")).font(.caption).foregroundStyle(.secondary)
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
        })
        .padding(10)
        .frame(width: 164)
        .focusEffectDisabled()
        .onDisappear { hoveredCode = nil }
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

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.sizes.count != subviews.count {
            cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for size in cache.sizes {
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.sizes.count != subviews.count {
            cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for (view, size) in zip(subviews, cache.sizes) {
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
