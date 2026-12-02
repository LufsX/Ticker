import Foundation

struct MetricPoint {
    let timestamp: Double
    let value: Double
    var segment = 0  // Changes when sampling resumes after a pause.
}

struct PanelSnapshot {
    let timestamp: Double
    let values: [String: Double]
    let recent: [String: [MetricPoint]]
    let history: [String: [MetricPoint]]
}

/// Keeps the last observation in each occupied time bucket. Gaps stay empty.
private struct MetricRing {
    private var slots = ContiguousArray<MetricPoint>()
    private let capacity: Int
    private var next = 0
    private let seconds: Double

    init(capacity: Int, seconds: Double) {
        self.capacity = capacity
        self.seconds = seconds
        slots.reserveCapacity(capacity)
    }

    mutating func append(_ point: MetricPoint) {
        let last = (next + capacity - 1) % capacity
        if !slots.isEmpty, floor(slots[last].timestamp / seconds) == floor(point.timestamp / seconds) {
            slots[last] = point
            return
        }
        // Reserve once, but only touch memory for buckets that actually have a sample.
        if slots.count < capacity { slots.append(point) }
        else { slots[next] = point }
        next = (next + 1) % capacity
    }

    func containsPoints(at now: Double) -> Bool {
        guard !slots.isEmpty else { return false }
        let last = slots[(next + capacity - 1) % capacity]
        return floor(now / seconds) - floor(last.timestamp / seconds) < Double(capacity)
    }

    func points(at now: Double) -> [MetricPoint] {
        let oldestBucket = floor(now / seconds) - Double(capacity - 1)
        let start = slots.count == capacity ? next : 0
        var result: [MetricPoint] = []
        result.reserveCapacity(slots.count)
        for offset in slots.indices {
            let point = slots[(start + offset) % capacity]
            if floor(point.timestamp / seconds) >= oldestBucket { result.append(point) }
        }
        return result
    }
}

enum HistoryWindows {
    static let defaults = [60, 300, 3600]
    static let maximum = 6 * 3600

    static func bounded(_ windows: [Int]) -> [Int] {
        let choices = Set(windows.lazy.filter { $0 > 0 }.map { min($0, maximum) })
        return choices.isEmpty ? defaults : choices.sorted()
    }
}

final class MetricsStore {
    private final class Series {
        var recent = MetricRing(capacity: 60, seconds: 1)
        var history: MetricRing
        var lastSamplerSegment: Int?
        var lineSegment = 0

        init(capacity: Int) {
            history = MetricRing(capacity: capacity, seconds: 10)
        }
    }

    private let lock = NSLock()
    private var series: [String: Series] = [:]
    private var current: [String: Double] = [:]
    private var timestamp = -Double.infinity

    private var historyCapacity = (HistoryWindows.defaults.max()! + 9) / 10 + 1

    func configureHistory(windows: [Int]) {
        let longest = HistoryWindows.bounded(windows).max()!
        let capacity = (longest + 9) / 10 + 1
        lock.lock()
        defer { lock.unlock() }
        guard historyCapacity != capacity else { return }
        for samples in series.values {
            var resized = MetricRing(capacity: capacity, seconds: 10)
            for point in samples.history.points(at: timestamp) { resized.append(point) }
            samples.history = resized
        }
        historyCapacity = capacity
    }

    func menuTrends(keys: [String]) -> [String: [MetricPoint]] {
        guard !keys.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        var trends: [String: [MetricPoint]] = [:]
        for key in keys where trends[key] == nil {
            trends[key] = series[key]?.recent.points(at: timestamp)
        }
        return trends
    }

    /// Records a complete sampler frame.
    func record(_ values: [String: Double], at time: Double, segment: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard time.isFinite, time >= timestamp else { return }
        let missedTicks = time - timestamp > 65  // Sampler cadence is at most 60 seconds.
        let previous = current
        current = values
        timestamp = time
        for (key, value) in values {
            guard value.isFinite else {
                current.removeValue(forKey: key)
                continue
            }
            let samples: Series
            if let existing = series[key] {
                samples = existing
            } else {
                samples = Series(capacity: historyCapacity)
                series[key] = samples
            }
            if samples.lastSamplerSegment != nil,
               previous[key] == nil || samples.lastSamplerSegment != segment || missedTicks {
                samples.lineSegment += 1
            }
            samples.lastSamplerSegment = segment
            let point = MetricPoint(timestamp: time, value: value, segment: samples.lineSegment)
            samples.recent.append(point)
            samples.history.append(point)
        }
    }

    // Only these overview rows draw sparklines. Other rows use the current reading.
    private static let overviewTrends = ["cpu.usage", "mem.used", "swap.used", "net.down", "net.up", "gpu.usage", "gpu.power", "temp.cpu", "temp.gpu", "fan.rpm", "disk.free", "battery.pct"]
    func snapshot() -> PanelSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var recent = [String: [MetricPoint]]()
        for key in Self.overviewTrends { recent[key] = series[key]?.recent.points(at: timestamp) }
        return PanelSnapshot(timestamp: timestamp.isFinite ? timestamp : 0, values: current, recent: recent, history: [:])
    }

    func historySnapshot(for requested: String) -> HistorySnapshot {
        lock.lock()
        defer { lock.unlock() }
        let keys = series.compactMap { $0.value.history.containsPoints(at: timestamp) ? $0.key : nil }.sorted()
        let key = keys.contains(requested) ? requested : keys.first ?? requested
        let samples = series[key]
        let frame = PanelSnapshot(timestamp: timestamp.isFinite ? timestamp : 0, values: [:],
                                  recent: [key: samples?.recent.points(at: timestamp) ?? []],
                                  history: [key: samples?.history.points(at: timestamp) ?? []])
        return HistorySnapshot(requested: requested, metric: key, keys: keys, frame: frame)
    }
}

struct HistorySnapshot {
    let requested: String, metric: String, keys: [String], frame: PanelSnapshot
}
