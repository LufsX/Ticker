import Foundation

enum MenuBarPreset: String, CaseIterable, Identifiable {
    case stackedClassic
    case minimalSingle
    case developerFull
    case sparklineCompact

    var id: Self { self }

    var title: String {
        switch self {
        case .stackedClassic: return L("双行经典")
        case .minimalSingle: return L("极简单行")
        case .developerFull: return L("开发全览")
        case .sparklineCompact: return L("迷你曲线")
        }
    }

    var icon: String {
        switch self {
        case .stackedClassic: return "rectangle.split.1x2"
        case .minimalSingle: return "minus"
        case .developerFull: return "cpu"
        case .sparklineCompact: return "waveform.path.ecg"
        }
    }

    func makeMenu() -> Config.Menu {
        var menu = Config.Menu()
        switch self {
        case .stackedClassic:
            break
        case .minimalSingle:
            menu.layout = "single"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " · "
            menu.leftPadding = 2
            menu.rightPadding = 2
            menu.itemSpacing = 3
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage", template: "CPU {v}%"),
                Config.Menu.Item(metric: "mem.pct", template: "MEM {v}%"),
                Config.Menu.Item(metric: "net.down", template: "↓ {v} {u}"),
            ]
        case .developerFull:
            menu.layout = "stacked"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " | "
            menu.leftPadding = 1
            menu.rightPadding = 1
            menu.itemSpacing = 2
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage"),
                Config.Menu.Item(metric: "gpu.usage"),
                Config.Menu.Item(metric: "mem.pct"),
                Config.Menu.Item(metric: "temp.cpu"),
                Config.Menu.Item(metric: "power.total"),
                Config.Menu.Item(metric: "net.up"),
                Config.Menu.Item(metric: "net.down"),
            ]
        case .sparklineCompact:
            menu.layout = "single"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " | "
            menu.leftPadding = 2
            menu.rightPadding = 2
            menu.itemSpacing = 3
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage", template: "CPU {v}%", sparkline: true, sparkWidth: 26),
                Config.Menu.Item(metric: "mem.pct", template: "MEM {v}%", sparkline: true, sparkWidth: 22),
                Config.Menu.Item(metric: "net.down", template: "↓ {v} {u}", sparkline: true, sparkWidth: 24),
            ]
        }
        return menu
    }

    func matches(_ menu: Config.Menu) -> Bool {
        let target = makeMenu()
        return menu.layout == target.layout
            && (menu.labelPosition?.lowercased() ?? "bottom") == (target.labelPosition?.lowercased() ?? "bottom")
            && menu.labelFont == target.labelFont
            && menu.font.name == target.font.name
            && menu.font.resolvedWeight == target.font.resolvedWeight
            && menu.font.size == target.font.size
            && menu.separator == target.separator
            && menu.leftPadding == target.leftPadding
            && menu.rightPadding == target.rightPadding
            && menu.itemSpacing == target.itemSpacing
            && menu.groupOptions?[MenuBarGrouping.main]?.hasLayout != true
            && menu.items.filter { !$0.isRunner } == target.items
    }
}

enum SamplingPreset: String, CaseIterable, Identifiable {
    case balanced
    case powerSaver
    case responsive

    var id: Self { self }

    var title: String {
        switch self {
        case .balanced: return L("均衡默认")
        case .powerSaver: return L("极致省电")
        case .responsive: return L("高频监控")
        }
    }

    var icon: String {
        switch self {
        case .balanced: return "dial.medium"
        case .powerSaver: return "battery.100percent"
        case .responsive: return "bolt.fill"
        }
    }

    var summary: String {
        switch self {
        case .balanced: return L("1s · 进程 3s")
        case .powerSaver: return L("2s · 进程 5s")
        case .responsive: return L("0.5s · 进程 1s")
        }
    }

    var intervals: (active: String, onBattery: String, panelOpen: String, idle: String, processes: String, ports: String) {
        switch self {
        case .balanced: return ("1", "2", "1", "5", "3", "2")
        case .powerSaver: return ("2", "4", "1.5", "10", "5", "4")
        case .responsive: return ("0.5", "1", "0.5", "3", "1", "1")
        }
    }

    var keyValuePairs: [(String, String)] {
        let p = intervals
        return [
            ("sampling.active", p.active),
            ("sampling.onBattery", p.onBattery),
            ("sampling.panelOpen", p.panelOpen),
            ("sampling.idle", p.idle),
            ("sampling.processes", p.processes),
            ("ports.refresh", p.ports),
        ]
    }
}
