import AppKit
import SwiftUI

// MARK: - Motion Tokens

enum PanelMotion {
    static let reduceMotionFade: Animation = .easeOut(duration: 0.15)
    static let desktopCurve: Animation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.26)
    static let keyboardCurve: Animation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.17)

    static func snappy(reduced: Bool, keyboard: Bool = false) -> Animation {
        reduced ? reduceMotionFade : (keyboard ? keyboardCurve : desktopCurve)
    }

    static func smooth(reduced: Bool) -> Animation {
        reduced ? reduceMotionFade : .timingCurve(0.32, 0.72, 0, 1, duration: 0.30)
    }

    static func reorder(reduced: Bool) -> Animation {
        reduced ? reduceMotionFade : .easeInOut(duration: 0.22)
    }

    static func quick(reduced: Bool) -> Animation {
        reduced ? reduceMotionFade : .easeOut(duration: 0.15)
    }

    static let barDuration = 0.24

    static func transition(reduced: Bool) -> Animation {
        snappy(reduced: reduced)
    }
}

// MARK: - Metadata & Semantics

struct MetricGroup: Identifiable {
    let id: String
    let title: String
    let icon: String
    let keys: [String]
}

struct CardMeta: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
}

enum TickerMeta {
    static let cardIDs = ["cpu", "gpu", "memory", "swap", "network", "thermal", "fan", "disk", "battery", "bluetooth"]

    static func card(_ id: String) -> CardMeta {
        switch id {
        case "cpu": return CardMeta(id: id, title: "CPU", subtitle: L("占用率、簇频率、功耗与核心负载"), icon: "cpu", tint: .blue)
        case "gpu": return CardMeta(id: id, title: "GPU", subtitle: L("图形占用、功耗与神经引擎"), icon: "square.grid.3x3.topleft.filled", tint: .purple)
        case "memory": return CardMeta(id: id, title: L("内存"), subtitle: L("已用、固定、压缩内存与压力状态"), icon: "memorychip", tint: .teal)
        case "swap": return CardMeta(id: id, title: L("交换空间"), subtitle: L("虚拟内存交换占用"), icon: "arrow.left.arrow.right.square", tint: .indigo)
        case "network": return CardMeta(id: id, title: L("网络"), subtitle: L("实时下行与上行速率"), icon: "network", tint: .cyan)
        case "thermal": return CardMeta(id: id, title: L("温度与功耗"), subtitle: L("芯片各传感器温度与总计算功耗"), icon: "thermometer.medium", tint: .orange)
        case "fan": return CardMeta(id: id, title: L("风扇"), subtitle: L("转速与目标值（无风扇机型自动隐藏）"), icon: "fan", tint: .mint)
        case "disk": return CardMeta(id: id, title: L("磁盘"), subtitle: L("可用容量（含可释放）与读写速率"), icon: "internaldrive", tint: .gray)
        case "battery": return CardMeta(id: id, title: L("电池"), subtitle: L("电量、输入功率、整机功耗与健康度"), icon: "battery.75percent", tint: .green)
        case "bluetooth": return CardMeta(id: id, title: L("蓝牙外设"), subtitle: L("已连接蓝牙设备的电量（无设备时自动隐藏）"), icon: "dot.radiowaves.left.and.right", tint: .blue)
        default: return CardMeta(id: id, title: id, subtitle: "", icon: "square.grid.2x2", tint: .accentColor)
        }
    }

    private static func keys(_ list: String) -> [String] {
        list.split(separator: " ").map(String.init)
    }

    private static let groupCacheLock = NSLock()
    private static var cachedGroupsLang: AppLanguage.Resolved?
    private static var cachedGroupsWithCores: [MetricGroup] = []
    private static var cachedGroupsNoCores: [MetricGroup] = []

    static func metricGroups(includeCores: Bool = true) -> [MetricGroup] {
        let lang = L10n.resolved
        groupCacheLock.lock()
        if cachedGroupsLang == lang {
            let hit = includeCores ? cachedGroupsWithCores : cachedGroupsNoCores
            if !hit.isEmpty {
                groupCacheLock.unlock()
                return hit
            }
        } else {
            cachedGroupsLang = lang
            cachedGroupsWithCores = []
            cachedGroupsNoCores = []
        }
        groupCacheLock.unlock()

        var cpuKeys = keys("cpu.usage cpu.user cpu.system cpu.load1 cpu.load5 cpu.load15 cpu.freq cpu.freq.e cpu.freq.p cpu.power")
        if includeCores {
            cpuKeys += (0..<ProcessInfo.processInfo.processorCount).map { "cpu.core.\($0)" }
        }
        let built = [
            MetricGroup(id: "cpu", title: "CPU", icon: "cpu", keys: cpuKeys),
            MetricGroup(id: "gpu", title: L("GPU 与神经引擎"), icon: "square.grid.3x3.topleft.filled",
                        keys: keys("gpu.usage gpu.freq gpu.power ane.power")),
            MetricGroup(id: "memory", title: L("内存与交换"), icon: "memorychip",
                        keys: keys("mem.pct mem.used mem.app mem.physicalUsed mem.wired mem.compressed mem.total mem.pressure swap.used swap.total")),
            MetricGroup(id: "network", title: L("网络"), icon: "network",
                        keys: keys("net.down net.up net.sessionDown net.sessionUp")),
            MetricGroup(id: "thermal", title: L("温度与功耗"), icon: "thermometer.medium",
                        keys: keys("temp.cpu temp.gpu temp.soc temp.ane power.total")),
            MetricGroup(id: "disk", title: L("磁盘"), icon: "internaldrive",
                        keys: keys("disk.free disk.physicalFree disk.purgeable disk.total disk.io disk.read disk.write")),
            MetricGroup(id: "battery", title: L("电池"), icon: "battery.75percent",
                        keys: keys("battery.pct battery.inputPower battery.inputVoltage battery.inputCurrent battery.systemLoad battery.watt battery.adapter battery.state battery.health battery.cycles battery.temp battery.time battery.maxCap battery.designCap")),
            MetricGroup(id: "fan", title: L("风扇"), icon: "fan",
                        keys: keys("fan.rpm fan.target fan.min fan.max")),
        ]
        groupCacheLock.lock()
        if cachedGroupsLang == lang {
            if includeCores { cachedGroupsWithCores = built }
            else { cachedGroupsNoCores = built }
        }
        groupCacheLock.unlock()
        return built
    }

    static func metricColor(for key: String) -> Color {
        if key == "cpu.system" { return .red }
        if key.hasPrefix("cpu.") { return .blue }
        if key.hasPrefix("gpu.") || key.hasPrefix("ane.") { return .purple }
        if key.hasPrefix("mem.") { return .teal }
        if key.hasPrefix("swap.") { return .indigo }
        if key == "net.down" { return .cyan }
        if key == "net.up" { return .blue }
        if key.hasPrefix("temp.") || key == "power.total" { return .orange }
        if key.hasPrefix("disk.") { return .secondary }
        if key.hasPrefix("battery.") { return .green }
        if key.hasPrefix("fan.") { return .mint }
        return .accentColor
    }

    static func loadColor(percent: Double, base: Color = .accentColor) -> Color {
        if percent >= 85 { return .red }
        if percent >= 65 { return .orange }
        return base
    }

    static func temperatureColor(_ celsius: Double) -> Color {
        if celsius >= 85 { return .red }
        if celsius >= 70 { return .orange }
        return .green
    }

    static func pressureInfo(_ value: Double) -> (label: String, color: Color) {
        switch value {
        case 1: return (L("正常"), .green)
        case 2: return (L("警告"), .orange)
        case 4: return (L("严重"), .red)
        default: return (L("未知"), .secondary)
        }
    }

    /// Representative fallback values for live menu bar preview when a metric has no live reading yet.
    static var previewSamples: [String: Double] { MetricFormat.previewSamples }
}

func cleanNumberString(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    let rounded = (value * 1000).rounded() / 1000
    if let intVal = Int(exactly: rounded) { return String(intVal) }
    return String(rounded)
}

struct DoubleTextField: View {
    let placeholder: String
    @Binding var value: Double
    var width: CGFloat = 64

    @State private var rawText: String?

    var body: some View {
        TextField(placeholder, text: Binding(
            get: {
                if let rawText, Double(rawText.trimmingCharacters(in: .whitespaces)) == value {
                    return rawText
                }
                return cleanNumberString(value)
            },
            set: { next in
                rawText = next
                let trimmed = next.trimmingCharacters(in: .whitespaces)
                if let parsed = Double(trimmed), parsed.isFinite, value != parsed {
                    value = parsed
                }
            }
        ))
        .textFieldStyle(.roundedBorder)
        .frame(width: width)
        .monospacedDigit()
    }
}

struct ChoiceChipStrip: View {
    let choices: [(id: String, title: String)]
    @Binding var selection: String
    var compact: Bool = false
    var animate: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            ForEach(choices, id: \.id) { choice in
                FilterChipButton(title: choice.title, active: selection == choice.id, compact: compact) {
                    if animate {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { selection = choice.id }
                    } else {
                        selection = choice.id
                    }
                }
            }
        }
    }
}

// MARK: - Color Hex Helpers

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 7, cleaned.first == "#",
              let value = UInt32(cleaned.dropFirst(), radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }

    func toHex() -> String? {
        guard let cg = NSColor(self).usingColorSpace(.sRGB)?.cgColor,
              let components = cg.components, components.count >= 3 else { return nil }
        let r = Int((min(max(components[0], 0), 1) * 255).rounded())
        let g = Int((min(max(components[1], 0), 1) * 255).rounded())
        let b = Int((min(max(components[2], 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - Font Weight SwiftUI Bridge

extension MenuBarFontWeight {
    var swiftUIWeight: Font.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

// MARK: - Reusable Surface & Pill Components

/// Reusable rounded fill + border background that avoids repeating generic shape/overlay trees.
struct RoundedCardSurface: View {
    let radius: CGFloat
    let fill: Color
    var stroke: Color = .clear
    var lineWidth: CGFloat = 0.75

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(fill)
            .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
    }
}

extension View {
    func cardSurface(
        radius: CGFloat = 8,
        fill: Color = Color.primary.opacity(0.035),
        stroke: Color = Color.primary.opacity(0.07),
        lineWidth: CGFloat = 0.75
    ) -> some View {
        background(RoundedCardSurface(radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth))
    }
}

struct CapsuleSurface: View {
    let fill: Color
    var stroke: Color = .clear
    var lineWidth: CGFloat = 0.75

    var body: some View {
        let shape = Capsule(style: .continuous)
        shape.fill(fill).overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
    }
}

/// The tab bars and their selection indicators share the same fill and hairline.
struct SegmentSurface: View {
    let radius: CGFloat
    var selected = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        RoundedCardSurface(
            radius: radius,
            fill: selected
                ? Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.88 : 0.85)
                : (isLight ? Color.black.opacity(0.06) : Color.primary.opacity(0.055)),
            stroke: isLight
                ? Color.black.opacity(selected ? 0.11 : 0.07)
                : Color.primary.opacity(selected ? 0.10 : 0.06),
            lineWidth: 0.5
        )
    }
}

struct SectionIconBadge: View {
    let icon: String
    var tint: Color = .accentColor
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.54, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .cardSurface(radius: size * 0.29, fill: tint.opacity(0.13), stroke: tint.opacity(0.22), lineWidth: 0.5)
    }
}

struct SurfaceCard: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let highlighted: Bool
    let content: AnyView
    @Environment(\.colorScheme) private var colorScheme

    init<Content: View>(
        padding: CGFloat = 10,
        cornerRadius: CGFloat = 10,
        highlighted: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.highlighted = highlighted
        self.content = AnyView(content())
    }

    var body: some View {
        let isLight = colorScheme == .light
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.76 : 0.62))
                    .shadow(color: .black.opacity(isLight ? 0.045 : 0.035), radius: 2, y: 1)
                    .overlay(shape.strokeBorder(
                        highlighted ? Color.accentColor.opacity(0.46)
                            : (isLight ? Color.black.opacity(0.09) : Color.white.opacity(0.09)),
                        lineWidth: highlighted ? 1 : 0.75
                    ))
            )
    }
}

struct FormRow: View {
    let label: String
    let width: CGFloat
    var spacing: CGFloat = 8
    var primary: Bool = false
    let content: AnyView

    init<Content: View>(_ label: String, width: CGFloat, spacing: CGFloat = 8, primary: Bool = false, @ViewBuilder content: () -> Content) {
        self.label = label
        self.width = width
        self.spacing = spacing
        self.primary = primary
        self.content = AnyView(content())
    }

    var body: some View {
        HStack(spacing: spacing) {
            Text(label)
                .font(.system(size: primary ? 12 : 11.5))
                .foregroundStyle(primary ? Color.primary : Color.secondary)
                .frame(width: width, alignment: .leading)
            content
        }
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var mini: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: mini ? 8 : 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: mini ? 11.5 : 12))
                if let detail, !detail.isEmpty {
                    Text(detail).font(mini ? .caption2 : .caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: mini ? 4 : 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(mini ? .mini : .small)
                .accessibilityLabel(title)
        }
    }
}

struct TickerButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .accentColor
    var destructive: Bool = false
    var mini: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            prominent: prominent,
            tint: destructive ? .red : tint,
            destructive: destructive,
            mini: mini
        )
    }

    private struct BodyView: View {
        let configuration: Configuration
        let prominent: Bool
        let tint: Color
        let destructive: Bool
        let mini: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let pressed = configuration.isPressed
            let fg: Color = {
                if prominent { return isEnabled ? .white : Color.secondary.opacity(0.6) }
                if !isEnabled { return Color.secondary.opacity(0.5) }
                return destructive ? .red : .primary
            }()
            let bg: Color = {
                if prominent {
                    return isEnabled
                        ? tint.opacity(pressed ? 0.8 : (hovered ? 0.92 : 1.0))
                        : Color.primary.opacity(0.065)
                }
                if !isEnabled { return Color.primary.opacity(0.04) }
                if destructive { return Color.red.opacity(pressed ? 0.16 : (hovered ? 0.11 : 0.05)) }
                return Color(nsColor: .controlBackgroundColor).opacity(pressed ? 0.72 : (hovered ? 0.96 : 0.82))
            }()
            let stroke: Color = {
                if prominent { return isEnabled ? Color.white.opacity(0.18) : Color.primary.opacity(0.08) }
                if !isEnabled { return Color.primary.opacity(0.06) }
                if destructive { return Color.red.opacity(hovered ? 0.35 : 0.2) }
                return Color.primary.opacity(hovered ? 0.2 : 0.12)
            }()

            configuration.label
                .font(.system(size: mini ? 10.5 : 11, weight: prominent ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(fg)
                .padding(.horizontal, mini ? 7 : 8.5)
                .frame(height: mini ? 19 : 22)
                .cardSurface(radius: mini ? 5 : 5.5, fill: bg, stroke: stroke)
                .shadow(color: prominent && isEnabled ? tint.opacity(pressed ? 0.12 : 0.22) : .clear, radius: 1.5, y: 0.5)
                .scaleEffect(pressed && isEnabled ? 0.97 : 1.0)
                .animation(.easeOut(duration: pressed ? 0.08 : 0.12), value: (hovered ? 2 : 0) | (pressed ? 1 : 0))
                .onHover { hovered = $0 }
        }
    }
}

struct ActionButton: View {
    let title: String
    var icon: String? = nil
    var prominent: Bool = false
    var mini: Bool = false
    var destructive: Bool = false
    let action: () -> Void

    var body: some View {
        let role: ButtonRole? = destructive ? .destructive : nil
        Button(role: role, action: action) { labelView }
            .buttonStyle(TickerButtonStyle(prominent: prominent, destructive: destructive, mini: mini))
    }

    @ViewBuilder
    private var labelView: some View {
        if let icon {
            Label(title, systemImage: icon)
        } else {
            Text(title)
        }
    }
}

struct CopyActionButton: View {
    let title: String
    var copiedTitle: String = L("已复制")
    var icon: String = "doc.on.doc"
    var mini: Bool = false
    let text: () -> String

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        Button(action: performCopy) {
            HStack(spacing: mini ? 3.5 : 4.5) {
                Image(systemName: copied ? "checkmark" : icon)
                    .foregroundStyle(copied ? Color.green : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? copiedTitle : title)
                    .contentTransition(.numericText())
            }
        }
        .buttonStyle(TickerButtonStyle(mini: mini))
        .animation(PanelMotion.quick(reduced: reduced), value: copied)
        .onDisappear { resetTask?.cancel() }
    }

    @inline(never)
    private func performCopy() {
        let value = text()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            copied = true
        }
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                copied = false
            }
        }
    }
}

struct StatusPill: View {
    let text: String
    var color: Color = .secondary
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(filled ? .white : color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(CapsuleSurface(
                fill: filled ? color : color.opacity(0.13),
                stroke: color.opacity(filled ? 0 : 0.24),
                lineWidth: 0.5
            ))
    }
}

struct FilterChipButton: View {
    let title: String
    var icon: String? = nil
    let active: Bool
    var compact: Bool = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 3 : 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 11 : 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? Color.accentColor : (hovered ? Color.primary : Color.secondary))
            .padding(.horizontal, compact ? 6.5 : 8)
            .padding(.vertical, compact ? 3.5 : 4)
            .background(CapsuleSurface(
                fill: active ? Color.accentColor.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045),
                stroke: active ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.14 : 0.08)
            ))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(PanelMotion.quick(reduced: reduced), value: (active ? 2 : 0) | (hovered ? 1 : 0))
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.05), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75))
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary.opacity(0.82))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TickerButtonStyle(prominent: true))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }
}

struct MiniProgressBar: NSViewRepresentable {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 4

    final class Track: NSView {
        private let fill = CALayer()
        private var fraction: CGFloat?
        private var tint: NSColor = .clear

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer?.addSublayer(fill)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = bounds.height / 2
            fill.bounds = CGRect(origin: .zero, size: bounds.size)
            fill.position = CGPoint(x: bounds.minX, y: bounds.midY)
            fill.cornerRadius = bounds.height / 2
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                fill.backgroundColor = tint.cgColor
                CATransaction.commit()
            }
        }

        func update(_ next: CGFloat, color: NSColor, reduced: Bool) {
            if tint != color { tint = color; updateColors() }
            if reduced { fill.removeAllAnimations() }
            guard next != fraction else { return }
            let scale = max(0.001, next)
            let opacity: Float = next > 0.005 ? 1 : 0
            let animate = fraction != nil && window != nil && !reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.barDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            fill.transform = CATransform3DMakeScale(scale, 1, 1)
            fill.opacity = opacity
            fraction = next
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Track { Track(frame: .zero) }
    func updateNSView(_ view: Track, context: Context) {
        let clamped = CGFloat((min(max(fraction, 0), 1) * 100).rounded() / 100)
        view.update(clamped, color: NSColor(tint), reduced: context.environment.accessibilityReduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Track, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: height)
    }
}

struct ProgressBarSegment {
    let fraction: Double
    let color: Color
}

/// Core Animation multi-segment track matching `MiniProgressBar`'s render-server interpolation.
struct SegmentedProgressBar: NSViewRepresentable {
    let segments: [ProgressBarSegment]
    var height: CGFloat = 4.5

    final class Track: NSView {
        private var layers: [CALayer] = []
        private var fractions: [CGFloat]?
        private var colors: [NSColor] = []

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = bounds.height / 2
            applyLayout(fractions ?? [])
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                for (idx, segLayer) in layers.enumerated() where idx < colors.count {
                    segLayer.backgroundColor = colors[idx].cgColor
                }
                CATransaction.commit()
            }
        }

        private func applyLayout(_ values: [CGFloat]) {
            let width = bounds.width
            let height = bounds.height
            guard width > 0, height > 0 else { return }
            let gap: CGFloat = 1
            let activeIndices = values.indices.filter { values[$0] > 0.002 }
            let total = activeIndices.reduce(CGFloat(0)) { $0 + max(0, values[$1]) }
            let scale: CGFloat = total > 1 ? 1 / total : 1
            let lastActive = activeIndices.last
            var x: CGFloat = 0

            for (idx, segLayer) in layers.enumerated() {
                let frac = idx < values.count ? values[idx] : 0
                if frac > 0.002, x < width {
                    let isLast = idx == lastActive
                    let remaining = max(0, width - x)
                    let rawW = width * frac * scale
                    let drawW = min(remaining, max(1.5, rawW - (isLast ? 0 : gap)))
                    segLayer.frame = CGRect(x: x, y: 0, width: drawW, height: height)
                    segLayer.opacity = 1
                    x += drawW + (isLast ? 0 : gap)
                } else {
                    segLayer.frame = CGRect(x: x, y: 0, width: 0, height: height)
                    segLayer.opacity = 0
                }
            }
        }

        func update(_ next: [(CGFloat, NSColor)], reduced: Bool) {
            let nextFractions = next.map(\.0)
            let nextColors = next.map(\.1)

            if layers.count != next.count {
                while layers.count < next.count {
                    let seg = CALayer()
                    layer?.addSublayer(seg)
                    layers.append(seg)
                }
                while layers.count > next.count {
                    layers.removeLast().removeFromSuperlayer()
                }
            }

            let colorsChanged = colors.count != nextColors.count || zip(colors, nextColors).contains { $0 != $1 }
            if colorsChanged {
                colors = nextColors
                updateColors()
            }

            if reduced {
                for seg in layers { seg.removeAllAnimations() }
            }

            guard fractions != nextFractions else { return }
            let animate = fractions != nil && window != nil && bounds.width > 0 && !reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.barDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            applyLayout(nextFractions)
            fractions = nextFractions
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Track { Track(frame: .zero) }
    func updateNSView(_ view: Track, context: Context) {
        let mapped = segments.map {
            (CGFloat((min(max($0.fraction, 0), 1) * 200).rounded() / 200), NSColor($0.color))
        }
        view.update(mapped, reduced: context.environment.accessibilityReduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Track, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: height)
    }
}

struct StagedDisclosure: View {
    let isExpanded: Bool
    let content: () -> AnyView
    @Environment(\.accessibilityReduceMotion) private var reduced

    init<Content: View>(isExpanded: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.isExpanded = isExpanded
        self.content = { AnyView(content()) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                content()
                    .transition(
                        reduced
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -4)),
                                removal: .opacity.combined(with: .offset(y: -4))
                            )
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
        .animation(PanelMotion.snappy(reduced: reduced), value: isExpanded)
    }
}

struct SmoothSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    @State private var hovered = false
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let knob: CGFloat = 12
            let travel = max(1, geo.size.width - knob)
            let active = hovered || dragging
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.11))
                    .frame(height: 4)
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: max(4, fraction * travel + knob / 2), height: 4)
                    .animation(dragging || reduced ? nil : PanelMotion.snappy(reduced: false), value: fraction)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(active ? 0.28 : 0.2), radius: active ? 2 : 1.5, y: 0.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
                    .frame(width: knob, height: knob)
                    .scaleEffect(active && !reduced ? 1.12 : 1.0)
                    .offset(x: fraction * travel)
                    .animation(PanelMotion.quick(reduced: reduced), value: active)
                    .animation(dragging || reduced ? nil : PanelMotion.snappy(reduced: false), value: fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging { dragging = true }
                        let raw = range.lowerBound + min(max(Double((drag.location.x - knob / 2) / travel), 0), 1) * span
                        let snapped = (raw / step).rounded() * step
                        value = min(range.upperBound, max(range.lowerBound, snapped))
                    }
                    .onEnded { _ in dragging = false }
            )
        }
        .frame(height: 18)
    }
}

struct IssueBanner: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TickerButtonStyle(mini: true))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .cardSurface(radius: 8, fill: Color.orange.opacity(0.11), stroke: Color.orange.opacity(0.28))
    }
}

struct CategorizedMetricPicker: NSViewRepresentable, Equatable {
    let label: String
    @Binding var selection: String
    var includeCores: Bool = true
    var allowedKeys: Set<String>? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label
            && lhs.selection == rhs.selection
            && lhs.includeCores == rhs.includeCores
            && lhs.allowedKeys == rhs.allowedKeys
    }

    final class PopUpControl: NSPopUpButton, NSMenuDelegate {
        var currentSelection = ""
        var includeCores = true
        var allowedKeys: Set<String>?
        var renderedLang: AppLanguage.Resolved?
        var populated = false
        var onSelect: ((String) -> Void)?

        func configure(label: String, selection: String, includeCores: Bool, allowedKeys: Set<String>?) {
            setAccessibilityLabel(label)
            let lang = L10n.resolved
            let schemaChanged = self.includeCores != includeCores || self.allowedKeys != allowedKeys || self.renderedLang != lang
            self.includeCores = includeCores
            self.allowedKeys = allowedKeys
            self.renderedLang = lang
            self.currentSelection = selection
            if schemaChanged { populated = false }

            if populated, let menu, let existing = menu.items.first(where: { ($0.representedObject as? String) == selection }) {
                if selectedItem !== existing { select(existing) }
                return
            }
            populated = false
            guard let menu else { return }
            let title = MetricFormat.label(selection).name
            if menu.numberOfItems == 1, let only = menu.item(at: 0) {
                if only.title != title { only.title = title }
                only.representedObject = selection
                select(only)
            } else {
                menu.removeAllItems()
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = selection
                menu.addItem(item)
                select(item)
            }
            invalidateIntrinsicContentSize()
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            if !populated {
                populateFullMenu(menu)
            }
            for item in menu.items {
                if let key = item.representedObject as? String {
                    item.state = (key == currentSelection) ? .on : .off
                }
            }
            if let match = menu.items.first(where: { ($0.representedObject as? String) == currentSelection }) {
                select(match)
            }
        }

        private func populateFullMenu(_ menu: NSMenu) {
            menu.removeAllItems()
            let baseGroups = TickerMeta.metricGroups(includeCores: includeCores)
            var groups: [MetricGroup] = []
            for g in baseGroups {
                let keys = allowedKeys.map { allowed in g.keys.filter { allowed.contains($0) } } ?? g.keys
                if !keys.isEmpty {
                    groups.append(MetricGroup(id: g.id, title: g.title, icon: g.icon, keys: keys))
                }
            }
            for i in 0..<groups.count {
                if i > 0 { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: groups[i].title))
                for key in groups[i].keys {
                    let item = NSMenuItem(title: MetricFormat.label(key).name, action: nil, keyEquivalent: "")
                    item.representedObject = key
                    menu.addItem(item)
                }
            }
            func inGroups(_ key: String) -> Bool {
                groups.contains { $0.keys.contains(key) }
            }
            var extras: [String] = []
            if let allowedKeys {
                for k in allowedKeys.sorted() where !inGroups(k) { extras.append(k) }
            }
            if !currentSelection.isEmpty && !inGroups(currentSelection) && !extras.contains(currentSelection) {
                extras.append(currentSelection)
            }
            if !extras.isEmpty {
                if !groups.isEmpty { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: L("其他")))
                for key in extras {
                    let item = NSMenuItem(title: MetricFormat.label(key).name, action: nil, keyEquivalent: "")
                    item.representedObject = key
                    menu.addItem(item)
                }
            }
            populated = true
        }

        @objc func handlePick() {
            guard let key = selectedItem?.representedObject as? String, key != currentSelection else { return }
            currentSelection = key
            invalidateIntrinsicContentSize()
            onSelect?(key)
        }
    }

    func makeNSView(context: Context) -> PopUpControl {
        let button = PopUpControl(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let menu = NSMenu()
        menu.delegate = button
        button.menu = menu
        button.target = button
        button.action = #selector(PopUpControl.handlePick)
        return button
    }

    func updateNSView(_ button: PopUpControl, context: Context) {
        let binding = $selection
        button.onSelect = { next in binding.wrappedValue = next }
        button.configure(label: label, selection: selection, includeCores: includeCores, allowedKeys: allowedKeys)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PopUpControl, context: Context) -> CGSize {
        let intrinsic = nsView.intrinsicContentSize
        let natural = min(220, max(82, intrinsic.width))
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = min(natural, max(64, proposed))
        } else {
            width = natural
        }
        return CGSize(width: width, height: intrinsic.height)
    }
}

enum ChartCurve {
    /// Limit each tangent to both adjacent secants, keeping each cubic within its endpoints.
    static func append(_ points: [CGPoint], baseline: CGFloat, stroke: inout Path, area: inout Path) {
        guard points.count >= 2, let first = points.first, let last = points.last else { return }
        var curve = Path()
        curve.move(to: first)
        func slope(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            b.x - a.x > 0.0001 ? (b.y - a.y) / (b.x - a.x) : 0
        }
        var secant = slope(first, points[1])
        var tangent = secant
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let next = i + 1 < points.count ? slope(b, points[i + 1]) : secant
            let endTangent = secant.sign == next.sign ? (abs(secant) < abs(next) ? secant : next) : 0
            let dx = (b.x - a.x) / 3
            curve.addCurve(to: b, control1: CGPoint(x: a.x + dx, y: a.y + dx * tangent),
                           control2: CGPoint(x: b.x - dx, y: b.y - dx * endTangent))
            tangent = endTangent
            secant = next
        }
        stroke.addPath(curve)
        curve.addLine(to: CGPoint(x: last.x, y: baseline))
        curve.addLine(to: CGPoint(x: first.x, y: baseline))
        curve.closeSubpath()
        area.addPath(curve)
    }
}
