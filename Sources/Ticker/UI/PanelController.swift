import AppKit
import SwiftUI

enum PanelPage: String, CaseIterable {
    case metrics = "概览", ports = "端口", history = "历史", settings = "设置"
}

enum PanelMotion {
    static func transition(reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.16) }
}

private struct PageBody<Content: View>: View {
    let page: PanelPage
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack(alignment: .topLeading) {
            content.id(page).transition(.opacity)
        }
        .animation(PanelMotion.transition(reduced: reduced), value: page)
    }
}

@MainActor
final class PanelController: NSObject, NSPopoverDelegate {
    var onPage: ((PanelPage?) -> Void)?
    var onSaved: (() -> Void)?
    let ports = PortsModel()
    let history = HistoryModel()
    let settings = SettingsDraft()
    let metrics = PanelModel()
    private var page = PanelPage.metrics
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        return popover
    }()
    private var host: NSHostingController<AnyView>?
    private var width = Config.Panel().width
    private var cards = Config.Panel().cards
    private var screenSize = CGSize(width: 1024, height: 768)

    func configure(_ config: Config, issue: String?) {
        let supported = Set(Config.Panel().cards + ["swap"])
        var seen = Set<String>()
        let selection = config.panel.cards.filter { supported.contains($0) && !config.panel.hiddenCards.contains($0) && seen.insert($0).inserted }
        let layoutChanged = width != config.panel.width || cards != selection
        width = config.panel.width
        cards = selection
        history.configure(HistoryWindows.bounded(config.panel.curveWindow))
        ports.configure(config.ports)
        settings.runtimeIssue = issue
        if showing(.settings) { settings.checkDisk() }
        if layoutChanged && popover.isShown { render() }
    }

    func showing(_ target: PanelPage) -> Bool { popover.isShown && page == target }

    func show(relativeTo button: NSStatusBarButton, page target: PanelPage? = nil) {
        if popover.isShown {
            if let target { navigate(target) } else { popover.performClose(nil) }
            return
        }
        page = target ?? .metrics
        if let screen = button.window?.screen { screenSize = screen.visibleFrame.size }
        render()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if popover.isShown { activatePage() }
    }

    private func activatePage() {
        if page == .settings { settings.checkDisk() }
        onPage?(page)
    }
    private func navigate(_ target: PanelPage) {
        guard target != page else { return }
        releasePage()
        page = target
        render()
        activatePage()
    }
    private func releasePage() {
        switch page {
        case .metrics: metrics.snapshot = nil
        case .ports: ports.close()
        case .history: history.snapshot = nil
        case .settings: settings.releaseSavedValues()
        }
    }
    func popoverDidClose(_ notification: Notification) {
        onPage?(nil)
        popover.contentViewController = nil
        host = nil
        releasePage()
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .metrics: MetricsPanel(model: metrics, cards: cards)
        case .ports: PortsView(model: ports)
        case .history: HistoryView(model: history)
        case .settings: SettingsView(draft: settings) { [weak self] in self?.onSaved?() }
        }
    }
    private func render() {
        let minimum: CGFloat = page == .settings ? 490 : page == .history ? 390 : 280
        let view = AnyView(VStack(spacing: 0) {
            Picker("Ticker", selection: Binding(get: { self.page }, set: { self.navigate($0) })) {
                ForEach(PanelPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(10)
            Divider()
            PageBody(page: page, content: content).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(width: min(max(minimum, width), screenSize.width - 24), height: min(540, screenSize.height - 40)))
        if let host { host.rootView = view }
        else {
            let controller = NSHostingController(rootView: view)
            controller.sizingOptions = [.preferredContentSize]
            host = controller
            popover.contentViewController = controller
        }
    }
}
