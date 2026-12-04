import AppKit
import SwiftUI

// MARK: - On-Demand Font Family Picker (Avoids Eager 400-Font ATS Catalog Load)

struct FontFamilyPicker: View {
    @Binding var selection: String
    var allowInherit: Bool = false

    @State private var showBrowser = false
    @State private var search = ""
    @State private var allFamilies: [String] = []

    private static var curated: [String] {
        "SF Mono|Menlo|Monaco|Helvetica Neue|Avenir Next|PingFang SC|DIN Alternate".split(separator: "|").map(String.init)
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
                if allFamilies.isEmpty {
                    allFamilies = NSFontManager.shared.availableFontFamilies.sorted()
                }
                showBrowser.toggle()
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(L("浏览全部系统字体"))
            .popover(isPresented: $showBrowser, arrowEdge: .bottom) {
                FontBrowserPopover(
                    allFamilies: allFamilies,
                    selection: $selection,
                    search: $search,
                    onClose: { showBrowser = false }
                )
            }
        }
    }
}

// MARK: - On-Demand Swatch + ColorPicker Field

struct ThresholdColorField: View {
    let hex: String
    let fallbackHex: String
    let onChange: (String) -> Void

    @State private var showPalette = false
    private static var swatches: [String] {
        "#34C759 #30D158 #0A84FF #64D2FF #FF9F0A #FFD60A #FF453A #BF5AF2 #FFFFFF #8E8E93".split(separator: " ").map(String.init)
    }

    var body: some View {
        let swatchColor = Color(hex: hex) ?? Color(hex: fallbackHex) ?? .accentColor
        HStack(spacing: 5) {
            Button {
                showPalette.toggle()
            } label: {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(swatchColor)
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(L("选择颜色"))
            .popover(isPresented: $showPalette, arrowEdge: .bottom) {
                ColorPalettePopover(
                    hex: hex,
                    swatchColor: swatchColor,
                    swatches: Self.swatches,
                    onPick: { code in
                        onChange(code)
                        showPalette = false
                    },
                    onCustom: onChange
                )
            }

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
    @Binding var selection: String
    @Binding var search: String
    let onClose: () -> Void

    @State private var revealed = false
    @State private var hovered: String?
    @Namespace private var hoverNS
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let matches = search.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索系统字体…"), text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element) { idx, family in
                        let isHovered = hovered == family
                        let isSelected = selection == family
                        Button {
                            selection = family
                            onClose()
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
                            .background {
                                if isHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                        .matchedGeometryEffect(id: "font-hover-pill", in: hoverNS)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { over in
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                if over { hovered = family } else if hovered == family { hovered = nil }
                            }
                        }
                        .opacity(revealed ? 1 : 0)
                        .animation(
                            reduced
                                ? PanelMotion.reduceMotionFade
                                : .easeOut(duration: 0.14).delay(Double(min(idx, 7)) * 0.02),
                            value: revealed
                        )
                    }
                }
            }
            .frame(width: 220, height: 220)
        }
        .padding(10)
        .scaleEffect(revealed || reduced ? 1 : 0.95, anchor: .top)
        .opacity(revealed ? 1 : 0)
        .focusEffectDisabled()
        .onAppear {
            withAnimation(PanelMotion.snappy(reduced: reduced)) { revealed = true }
        }
        .onDisappear { revealed = false; hovered = nil }
    }
}

private struct ColorPalettePopover: View {
    let hex: String
    let swatchColor: Color
    let swatches: [String]
    let onPick: (String) -> Void
    let onCustom: (String) -> Void

    @State private var revealed = false
    @State private var hoveredCode: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("常用告警色")).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 5), spacing: 6) {
                ForEach(Array(swatches.enumerated()), id: \.element) { idx, code in
                    let isSelected = hex.uppercased() == code
                    let isHovered = hoveredCode == code
                    Button {
                        onPick(code)
                    } label: {
                        Circle()
                            .fill(Color(hex: code) ?? .gray)
                            .frame(width: 20, height: 20)
                            .scaleEffect(isHovered && !reduced ? 1.12 : 1.0)
                            .overlay(Circle().strokeBorder(isSelected ? Color.primary : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 0.75))
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            hoveredCode = over ? code : (hoveredCode == code ? nil : hoveredCode)
                        }
                    }
                    .opacity(revealed ? 1 : 0)
                    .animation(
                        reduced
                            ? PanelMotion.reduceMotionFade
                            : .easeOut(duration: 0.13).delay(Double(idx) * 0.02),
                        value: revealed
                    )
                }
            }
            Divider()
            ColorPicker(L("更多颜色…"), selection: Binding(
                get: { swatchColor },
                set: { picked in if let out = picked.toHex() { onCustom(out) } }
            ), supportsOpacity: false)
            .font(.caption)
        }
        .padding(10)
        .frame(width: 164)
        .scaleEffect(revealed || reduced ? 1 : 0.94, anchor: .topLeading)
        .opacity(revealed ? 1 : 0)
        .focusEffectDisabled()
        .onAppear {
            withAnimation(PanelMotion.snappy(reduced: reduced)) { revealed = true }
        }
        .onDisappear { revealed = false; hoveredCode = nil }
    }
}

// MARK: - Simple Wrapping Flow Layout for Chips (macOS 14 Layout protocol)

struct FlowChipRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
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

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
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
