import AppKit

/// Owns the NSStatusItem. Rebuilds the drawn image only when the rendered
/// content actually changes (hash of text + colours + appearance).
final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton) -> Void)?
    var onPorts: (() -> Void)?
    @objc private func openPorts() { onPorts?() }
    func openPanel() { if let button = item.button { onOpen?(button) } }
    func setIssue(_ issue: String?) { item.button?.toolTip = issue }
    private let item: NSStatusItem
    private let menu = NSMenu()

    private let images = NSCache<NSString, NSImage>()
    private var lastName = ""
    private var lastImage: NSImage?
    private var lastAppearance: NSAppearance.Name?

    private var fontSize: CGFloat = 11
    private lazy var font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let b = item.button {
            b.target = self
            b.action = #selector(handleClick(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.imagePosition = .imageOnly
            b.imageScaling = .scaleNone
            b.setAccessibilityLabel("Ticker")
        }
        images.countLimit = 101
        item.length = 42
        rebuildMenu()
        render(segments: [MenuBarSegment(text: "--", color: nil)])
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        let ports = NSMenuItem(title: "Ports…", action: #selector(openPorts), keyEquivalent: "")
        ports.target = self
        menu.addItem(ports)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Ticker", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Content

    func show(segments: [MenuBarSegment]) {
        let name = segments.map { seg -> String in
            let key = seg.color.map { "\($0.hashValue)" } ?? "-"
            return seg.text + "\u{1}" + key
        }.joined(separator: "\u{2}")

        let appearance = item.button?.effectiveAppearance.name
        if name == lastName, appearance == lastAppearance, lastImage != nil {
            return
        }
        lastName = name
        if appearance != lastAppearance { images.removeAllObjects() }
        lastAppearance = appearance
        if let cached = images.object(forKey: name as NSString) {
            lastImage = cached
            item.button?.image = cached
        } else {
            render(segments: segments)
            if let lastImage { images.setObject(lastImage, forKey: name as NSString) }
        }
    }

    func showCPU(_ load: CPULoad) {
        let pct = Int((load.total * 100).rounded())
        var color: NSColor? = nil
        if load.total >= 0.85 {
            color = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)
        } else if load.total >= 0.60 {
            color = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1)
        }
        show(segments: [MenuBarSegment(text: "\(pct)%", color: color)])
    }

    private func render(segments: [MenuBarSegment]) {
        let scale = max(item.button?.window?.backingScaleFactor ?? 2, 1)
        let appearance = item.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance {
            image = MenuBarRenderer.render(segments, font: font, scale: scale)
        }
        lastImage = image
        item.button?.image = image
    }

    // MARK: - Actions

    @objc private func handleClick(_ sender: Any?) {
        let isRight = NSApp.currentEvent?.type == .rightMouseUp
        if isRight { popMenu() }
        else if let button = item.button { onOpen?(button) }
    }

    private func popMenu() {
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
