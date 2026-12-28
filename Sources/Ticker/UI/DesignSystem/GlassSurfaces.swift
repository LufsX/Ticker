import SwiftUI

@MainActor @Observable
final class PanelGlass {
    static let shared = PanelGlass()
    var enabled = true

    nonisolated static var supported: Bool {
        #if compiler(>=6.2) && canImport(SwiftUICore, _version: 7.0)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }
}

private enum PanelGlassKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var panelGlassEnabled: Bool {
        get { self[PanelGlassKey.self] }
        set { self[PanelGlassKey.self] = newValue }
    }

    var usesPanelGlass: Bool {
        PanelGlass.supported && panelGlassEnabled && !accessibilityReduceTransparency
    }
}

// Each AppKit hosting view starts a separate SwiftUI environment, including cached pages.
struct PanelGlassRoot<Content: View>: View {
    let content: Content

    var body: some View {
        content.environment(\.panelGlassEnabled, PanelGlass.shared.enabled)
    }
}

private struct GlassControl: View {
    let content: AnyView
    let radius: CGFloat?
    let fill: Color
    let stroke: Color
    let lineWidth: CGFloat
    let tint: Color?
    let interactive: Bool
    @Environment(\.usesPanelGlass) private var usesGlass
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        #if compiler(>=6.2) && canImport(SwiftUICore, _version: 7.0)
        if #available(macOS 26, *), usesGlass {
            // The system desaturates tinted glass in inactive windows. Keep a
            // base color under the label so selection and primary actions stay legible.
            let base = enabled ? (tint ?? .clear).opacity(0.85) : .clear
            let glass = Glass.regular.tint(enabled ? tint : nil).interactive(interactive && enabled && !reduced)
            if let radius {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                content.background(base, in: shape).glassEffect(glass, in: shape)
                    .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth).allowsHitTesting(false))
            } else {
                content.background(base, in: Capsule()).glassEffect(glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(stroke, lineWidth: lineWidth).allowsHitTesting(false))
            }
        } else {
            original
        }
        #else
        original
        #endif
    }

    private var original: AnyView {
        if let radius {
            return content.cardSurface(radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth)
        }
        return content.erasedCapsuleSurface(fill: fill, stroke: stroke, lineWidth: lineWidth)
    }
}

// Keep the material behind the content so scrolling, editing and chart gestures
// never depend on the glass layer. Preserve highlight and drop-target outlines.
struct GlassCardBackground: View {
    let radius: CGFloat
    let fill: Color
    let stroke: Color
    let lineWidth: CGFloat
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            #if compiler(>=6.2) && canImport(SwiftUICore, _version: 7.0)
            if #available(macOS 26, *), usesGlass {
                Color.clear.glassEffect(.clear, in: shape)
            }
            #endif
            shape.fill(usesGlass ? fill.opacity(0.24) : fill)
                .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
        }
        .allowsHitTesting(false)
    }
}

private struct GlassControlGroup: View {
    let content: AnyView
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        #if compiler(>=6.2) && canImport(SwiftUICore, _version: 7.0)
        if #available(macOS 26, *), usesGlass {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension AnyView {
    func controlSurface(radius: CGFloat? = nil, fill: Color = .clear, stroke: Color = .clear,
                        lineWidth: CGFloat = 0.75, tint: Color? = nil, interactive: Bool = true) -> AnyView {
        AnyView(GlassControl(content: self, radius: radius, fill: fill, stroke: stroke,
                             lineWidth: lineWidth, tint: tint, interactive: interactive))
    }

    func glassControlGroup() -> AnyView {
        AnyView(GlassControlGroup(content: self))
    }
}

func selectionSurface(radius: CGFloat? = nil, fill: Color = accentInk(0.14),
                      stroke: Color = accentInk(0.28), lineWidth: CGFloat = 0.6) -> AnyView {
    AnyView(Color.clear)
        .controlSurface(radius: radius, fill: fill, stroke: stroke,
                        lineWidth: lineWidth, tint: accentInk(0.16), interactive: false)
        .erasedAllowsHitTesting(false)
}

private struct TickerTextField: View {
    let field: AnyView
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        if usesGlass {
            field.textFieldStyle(.plain)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(GlassCardBackground(
                    radius: 6, fill: Color(nsColor: .textBackgroundColor),
                    stroke: primaryInk(0.12), lineWidth: 0.5
                ))
        } else {
            field.textFieldStyle(.roundedBorder)
        }
    }
}

extension View {
    func tickerTextField() -> AnyView {
        AnyView(TickerTextField(field: AnyView(self)))
    }
}
