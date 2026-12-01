import Foundation

struct MetricPoint {
    let timestamp: Double
    let value: Double
    var segment = 0  // Changes when sampling resumes after a pause.
}

struct PanelSnapshot {
    let timestamp: Double
    let values: [String: Double]
    let previousValues: [String: Double]
    let recent: [String: [MetricPoint]]
    let history: [String: [MetricPoint]]
}

/// Keeps the last observation in each occupied time bucket. Gaps stay empty.
private struct MetricRing {
    private var slots: ContiguousArray<MetricPoint>
    private var next = 0
    private var count = 0
    private let seconds: Double

    init(capacity: Int, seconds: Double) {
        slots = .init(repeating: MetricPoint(timestamp: 0, value: 0), count: capacity)
        self.seconds = seconds
    }

    mutating func append(_ point: MetricPoint) {
        let last = (next + slots.count - 1) % slots.count
        if count > 0, floor(slots[last].timestamp / seconds) == floor(point.timestamp / seconds) {
            slots[last] = point
            return
        }
        slots[next] = point
        next = (next + 1) % slots.count
        count = min(count + 1, slots.count)
    }

    func points(at now: Double) -> [MetricPoint] {
        let oldestBucket = floor(now / seconds) - Double(slots.count - 1)
        let start = (next + slots.count - count) % slots.count
        var result: [MetricPoint] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            let point = slots[(start + offset) % slots.count]
            if floor(point.timestamp / seconds) >= oldestBucket { result.append(point) }
        }
        return result
    }
}

final class MetricsStore {
    private final class Series {
        var recent = MetricRing(capacity: 60, seconds: 1)
        var history = MetricRing(capacity: 180, seconds: 10)
    }

    private let lock = NSLock()
    private var series: [String: Series] = [:]
    private var current: [String: Double] = [:]
    private var previous: [String: Double] = [:]
    private var timestamp = -Double.infinity

    /// Records a complete sampler frame. Both calls may run on different queues.
    func record(_ values: [String: Double], at time: Double, segment: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard time.isFinite, time >= timestamp else { return }
        previous = current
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
                samples = Series()
                series[key] = samples
            }
            let point = MetricPoint(timestamp: time, value: value, segment: segment)
            samples.recent.append(point)
            samples.history.append(point)
        }
    }

    func snapshot() -> PanelSnapshot { snapshot(includingHistory: false) }

    func snapshot(includingHistory: Bool) -> PanelSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return PanelSnapshot(timestamp: timestamp.isFinite ? timestamp : 0, values: current,
                             previousValues: previous, recent: series.mapValues { $0.recent.points(at: timestamp) },
                             history: includingHistory ? series.mapValues { $0.history.points(at: timestamp) } : [:])
    }
}
