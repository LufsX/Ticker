import Darwin
import Foundation

struct PanelSnapshot {
    let timestamp: Double
    let values: [String: Double]
    let recent: [String: [MetricPoint]]
}

struct HistorySnapshot {
    let currentValue: Double?
    let requested: String
    let metric: String
    let window: Int
    let timestamp: Double
    let wallTimestamp: Double
    let bucketSeconds: Double
    let keys: [String]
    let points: [MetricPoint]
    let secondaryPoints: [MetricPoint]
}

enum HistoryWindows {
    static let defaults = [60, 300, 3600]
    static let mediumMaximum = 6 * 3600       // 6 hours at 10s resolution
    static let longMaximum = 7 * 86400        // 7 days at 5-minute resolution
    static let maximum = 90 * 86400           // 90 days at 1-hour resolution
    static let longTermBucketSeconds = 300    // 5-minute buckets for (6h, 7d]
    static let extendedBucketSeconds = 3600   // 1-hour buckets for (7d, 90d]

    static func bounded(_ windows: [Int]) -> [Int] {
        let choices = Set(windows.lazy.filter { $0 > 0 }.map { min($0, maximum) })
        return choices.isEmpty ? defaults : choices.sorted()
    }
}

final class MetricsStore {
    final class CoarseTiers {
        var longTerm: MetricRing
        var extended: MetricRing

        init(agg: MetricRing.Aggregation, longTermCapacity: Int, extendedCapacity: Int) {
            longTerm = MetricRing(capacity: longTermCapacity, seconds: Double(HistoryWindows.longTermBucketSeconds), aggregation: agg)
            extended = MetricRing(capacity: extendedCapacity, seconds: Double(HistoryWindows.extendedBucketSeconds), aggregation: agg)
        }
    }

    final class Series {
        let aggregation: MetricRing.Aggregation
        var recent = MetricRing(capacity: 60, seconds: 1)
        var history: MetricRing
        var coarse: CoarseTiers?
        var lastFrame: UInt64 = 0
        var lastSamplerSegment: Int?
        var lineSegment = 0

        var longTerm: MetricRing { coarse?.longTerm ?? .emptyLongTerm }
        var extended: MetricRing { coarse?.extended ?? .emptyExtended }

        init(key: String, historyCapacity: Int, longTermCapacity: Int, extendedCapacity: Int) {
            let agg: MetricRing.Aggregation = key == "mem.pressure" ? .maximum : (key == "battery.state" ? .latest : .mean)
            aggregation = agg
            history = MetricRing(capacity: historyCapacity, seconds: 10, aggregation: agg)
            if longTermCapacity > 0 || extendedCapacity > 0 {
                coarse = CoarseTiers(agg: agg, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
            }
        }

        func ensureCoarse(longTermCapacity: Int, extendedCapacity: Int) -> CoarseTiers? {
            if longTermCapacity == 0 && extendedCapacity == 0 {
                coarse = nil
                return nil
            }
            if let coarse { return coarse }
            let created = CoarseTiers(agg: aggregation, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
            coarse = created
            return created
        }
    }

    static var historyURL: URL {
        ConfigFile.url.deletingLastPathComponent().appendingPathComponent("history.bin")
    }

    let lock = NSLock()
    var series: [String: Series] = [:]
    var cachedSortedKeys: [String]?
    private var cachedHistoryKeys: (frame: UInt64, keys: [String])?
    var frame: UInt64 = 0
    var current: [String: Double] = [:]
    var timestamp = -Double.infinity

    var longestWindow = HistoryWindows.defaults.max()!
    var historyCapacity = (HistoryWindows.defaults.max()! + 9) / 10 + 1
    var longTermCapacity = 0
    var extendedCapacity = 0

    func configureHistory(windows: [Int]) {
        let choices = HistoryWindows.bounded(windows)
        let longest = choices.last!
        let mediumSpan = choices.last { $0 <= HistoryWindows.mediumMaximum } ?? 60
        let nextHistoryCap = (mediumSpan + 9) / 10 + 1
        let longSpan = choices.last { $0 > HistoryWindows.mediumMaximum && $0 <= HistoryWindows.longMaximum } ?? 0
        let longBucket = HistoryWindows.longTermBucketSeconds
        let nextLongCap = longSpan > 0 ? (longSpan + longBucket - 1) / longBucket + 1 : 0
        let extBucket = HistoryWindows.extendedBucketSeconds
        let nextExtendedCap = longest > HistoryWindows.longMaximum ? (longest + extBucket - 1) / extBucket + 1 : 0

        lock.lock()
        defer { lock.unlock() }
        longestWindow = longest
        guard historyCapacity != nextHistoryCap || longTermCapacity != nextLongCap || extendedCapacity != nextExtendedCap else { return }
        for samples in series.values {
            let previousLong = samples.longTerm
            let previousExtended = samples.extended
            let detail = samples.history.points(at: timestamp)
            if let coarse = samples.ensureCoarse(longTermCapacity: nextLongCap, extendedCapacity: nextExtendedCap) {
                if extendedCapacity != nextExtendedCap {
                    coarse.extended = previousExtended.resized(to: nextExtendedCap, at: timestamp)
                    if extendedCapacity == 0 && nextExtendedCap > 0 {
                        let seedSource = previousLong.containsPoints(at: timestamp) ? previousLong.points(at: timestamp) : detail
                        for point in seedSource {
                            coarse.extended.append(point, averagingSince: clearedAt)
                        }
                        if previousLong.containsPoints(at: timestamp), let tailCutoff = seedSource.last?.timestamp {
                            for point in detail where point.timestamp > tailCutoff {
                                coarse.extended.append(point, averagingSince: clearedAt)
                            }
                        }
                    }
                }
                if longTermCapacity != nextLongCap {
                    coarse.longTerm = previousLong.resized(to: nextLongCap, at: timestamp)
                    if longTermCapacity == 0 && nextLongCap > 0 {
                        if previousExtended.containsPoints(at: timestamp) {
                            coarse.longTerm.seed(from: previousExtended.points(at: timestamp, since: timestamp - Double(longSpan)), before: detail.first, now: timestamp, cutoff: clearedAt)
                        }
                        for point in detail {
                            coarse.longTerm.append(point, averagingSince: clearedAt)
                        }
                    }
                }
            }
            if historyCapacity != nextHistoryCap {
                let coarseRing = previousLong.containsPoints(at: timestamp) ? previousLong : previousExtended
                let older = nextHistoryCap > historyCapacity ? coarseRing.points(at: timestamp, since: timestamp - Double(mediumSpan)) : []
                samples.history = samples.history.resized(to: nextHistoryCap, at: timestamp, older: older, cutoff: clearedAt)
            }
        }
        historyCapacity = nextHistoryCap
        longTermCapacity = nextLongCap
        extendedCapacity = nextExtendedCap
        cachedHistoryKeys = nil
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
        frame &+= 1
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
                samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
                series[key] = samples
                cachedSortedKeys = nil
            }
            if samples.lastSamplerSegment != nil,
               samples.lastFrame != (frame &- 1) || samples.lastSamplerSegment != segment || missedTicks {
                samples.lineSegment += 1
            }
            samples.lastFrame = frame
            samples.lastSamplerSegment = segment
            let point = MetricPoint(timestamp: time, value: value, segment: samples.lineSegment)
            samples.recent.append(point)
            samples.history.append(point, averagingSince: clearedAt)
            if let coarse = samples.coarse {
                if coarse.longTerm.capacity > 0 {
                    coarse.longTerm.append(point, averagingSince: clearedAt)
                }
                if coarse.extended.capacity > 0 {
                    coarse.extended.append(point, averagingSince: clearedAt)
                }
            }
        }
    }

    // Only these overview rows draw sparklines. Other rows use the current reading.
    static let overviewTrendsByCard: [String: [String]] = [
        "cpu": ["cpu.usage", "cpu.system"],
        "gpu": ["gpu.usage", "gpu.power"],
        "memory": ["mem.used", "swap.used"],
        "swap": ["swap.used"],
        "network": ["net.down", "net.up"],
        "thermal": ["temp.cpu", "temp.gpu"],
        "fan": ["fan.rpm"],
        "disk": ["disk.free"],
        "battery": ["battery.pct"]
    ]
    private static let overviewTrends = ["cpu.usage", "cpu.system", "mem.used", "swap.used", "net.down", "net.up", "gpu.usage", "gpu.power", "temp.cpu", "temp.gpu", "fan.rpm", "disk.free", "battery.pct"]

    func snapshot(trendKeys: [String]? = nil, window: Int = 60) -> PanelSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let requested = trendKeys ?? Self.overviewTrends
        var recent = [String: [MetricPoint]](minimumCapacity: requested.count)
        let now = timestamp.isFinite ? timestamp : 0
        for key in requested where current[key] != nil {
            let pts = window <= 60
                ? (series[key]?.recent.points(at: now) ?? [])
                : extractSeries(for: key, window: window, now: now).points
            if !pts.isEmpty {
                recent[key] = pts
            }
        }
        return PanelSnapshot(timestamp: now, values: current, recent: recent)
    }

    private func extractSeries(for key: String, window: Int, now: Double) -> (points: [MetricPoint], bucketSeconds: Double) {
        if let samples = series[key], timestamp.isFinite {
            let start = now - Double(max(1, window))
            if window <= 60 {
                return (samples.recent.points(at: now, since: start), 1)
            }
            // Use a coarser tier on its own once it can draw a meaningful curve.
            // While it fills, keep its older points and use finer samples for the tail.
            let extended = window > HistoryWindows.longMaximum || (window > HistoryWindows.mediumMaximum && samples.longTerm.capacity == 0)
                ? samples.extended.points(at: now, since: start) : []
            if extended.count >= 24 && window > HistoryWindows.longMaximum {
                return (extended, samples.extended.seconds)
            }
            let long = window > HistoryWindows.mediumMaximum ? samples.longTerm.points(at: now, since: start) : []
            if long.count >= 24 {
                return (Self.merging(extended, with: long), samples.longTerm.seconds)
            }
            let medium = samples.history.points(at: now, since: start)
            if medium.count >= 8 {
                return (Self.merging(extended, with: Self.merging(long, with: medium)), samples.history.seconds)
            }
            let recent = samples.recent.points(at: now, since: start)
            let detail = Self.merging(medium, with: recent)
            let merged = Self.merging(extended, with: Self.merging(long, with: detail))
            let bucket = extended.count >= 24 ? samples.extended.seconds : (medium.isEmpty ? 1 : samples.history.seconds)
            return (merged, bucket)
        }
        let fallbackBucket = window <= 60 ? 1 : window <= HistoryWindows.mediumMaximum ? 10 : window <= HistoryWindows.longMaximum ? Double(HistoryWindows.longTermBucketSeconds) : Double(HistoryWindows.extendedBucketSeconds)
        return ([], fallbackBucket)
    }

    private func seriesHasPoints(_ s: Series, at now: Double) -> Bool {
        if s.recent.containsPoints(at: now) || s.history.containsPoints(at: now) { return true }
        guard let coarse = s.coarse else { return false }
        return coarse.longTerm.containsPoints(at: now) || coarse.extended.containsPoints(at: now)
    }

    func invalidateKeyCaches() {
        cachedSortedKeys = nil
        cachedHistoryKeys = nil
    }

    func historySnapshot(for requested: String, window: Int) -> HistorySnapshot {
        let wallNow = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        let now = timestamp.isFinite ? timestamp : 0
        let keys: [String]
        if let cached = cachedHistoryKeys, cached.frame == frame {
            keys = cached.keys
        } else {
            let allKeys: [String]
            if let cached = cachedSortedKeys {
                allKeys = cached
            } else {
                let sorted = series.keys.sorted()
                cachedSortedKeys = sorted
                allKeys = sorted
            }
            let active = allKeys.filter { key in
                guard let s = series[key] else { return false }
                return seriesHasPoints(s, at: now)
            }
            cachedHistoryKeys = (frame, active)
            keys = active
        }
        let key = keys.contains(requested) ? requested : keys.first ?? requested
        let primary = extractSeries(for: key, window: window, now: now)
        let secondary: [MetricPoint] = key == "cpu.usage" ? extractSeries(for: "cpu.system", window: window, now: now).points : []
        return HistorySnapshot(currentValue: current[key], requested: requested, metric: key, window: window,
                               timestamp: now, wallTimestamp: wallNow, bucketSeconds: primary.bucketSeconds,
                               keys: keys, points: primary.points, secondaryPoints: secondary)
    }

    private static func merging(_ coarse: [MetricPoint], with finer: [MetricPoint]) -> [MetricPoint] {
        guard let boundary = finer.first?.timestamp else { return coarse }
        guard let first = coarse.first, first.timestamp < boundary else { return finer }
        return coarse.prefix { $0.timestamp < boundary } + finer
    }


    var clearedAt = -Double.infinity
}
