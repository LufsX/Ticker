import Foundation

enum RuleValue: Codable {
    case number(Double), text(String)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .text(try value.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let n): try value.encode(n)
        case .text(let s): try value.encode(s)
        }
    }
}

struct Config: Codable {
    struct Sampling: Codable {
        var active = 1.0, onBattery = 2.0, panelOpen = 1.0, idle = 5.0
    }
    struct Menu: Codable {
        struct Font: Codable { var name = "SFMono-Medium", size = 11.0 }
        struct Item: Codable {
            var metric: String, template: String
            var sparkline: Bool?, sparkWidth: Double?
        }
        struct Threshold: Codable { var warn: Double, crit: Double, colors: [String?] }
        var font = Font(), separator = " · ", compact = false, hideWhenIdle = false
        var items = [Item(metric: "cpu.usage", template: "{v}%"), Item(metric: "temp.cpu", template: "{v}°"), Item(metric: "power.total", template: "{v}W"), Item(metric: "net.down", template: "↓{v}", sparkline: true, sparkWidth: 24)]
        var thresholds = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])]
    }
    struct Panel: Codable {
        var width = 320.0, cards = ["cpu", "gpu", "memory", "network", "thermal", "disk", "battery", "fan"], hiddenCards: [String] = [], curveWindow = [60, 300, 3600]
    }
    struct Ports: Codable {
        var refresh = 2.0, showEstablished = true, showListening = true, excludePorts = [22], confirmBeforeKill = true, gracefulFirst = true
    }
    struct Alert: Codable {
        var metric: String, op: String, value: RuleValue, duration: Double?, action: String
        enum CodingKeys: String, CodingKey { case metric, op, value, duration = "for", action }
    }
    var version = 1, sampling = Sampling(), menubar = Menu(), panel = Panel(), ports = Ports()
    var alerts = [Alert(metric: "cpu.usage", op: ">", value: .number(90), duration: 30, action: "notify"), Alert(metric: "mem.pressure", op: "==", value: .text("critical"), duration: nil, action: "notify")]
    var hotkey = "ctrl+opt+t"
}

final class ConfigFile {
    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["TICKER_CONFIG"] { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ticker/config.json")
    }()
    private struct Stamp: Equatable {
        let inode: ino_t, size: off_t, seconds: Int, nanos: Int
    }
    private var modified: Stamp?
    private(set) var config = Config()
    private(set) var issue: String?

    static func defaults() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Config())
    }

    static func decode(_ data: Data) throws -> Config {
        func merged(_ base: [String: Any], _ overrides: [String: Any]) -> [String: Any] {
            base.merging(overrides) { a, b in
                if let x = a as? [String: Any], let y = b as? [String: Any] { return merged(x, y) }
                return b
            }
        }
        let defaults = try JSONSerialization.jsonObject(with: defaults()) as! [String: Any]
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        let json = try JSONSerialization.data(withJSONObject: merged(defaults, object))
        return try JSONDecoder().decode(Config.self, from: json)
    }

    func reload() -> Bool {
        let url = Self.url
        var info = stat()
        let stamp = stat(url.path, &info) == 0 ? Stamp(inode: info.st_ino, size: info.st_size,
                                                        seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec) : nil
        guard modified != stamp else { return false }
        modified = stamp
        issue = nil
        config = Config()
        guard stamp != nil else { return true }
        do {
            let data = try Data(contentsOf: url)
            do { config = try Self.decode(data) }
            catch { try data.write(to: url.appendingPathExtension("bak"), options: .atomic); throw error }
        } catch {
            issue = "配置读取失败，已恢复默认显示。 " + error.localizedDescription
            NSLog("Ticker: %@", issue!)
        }
        return true
    }
}
