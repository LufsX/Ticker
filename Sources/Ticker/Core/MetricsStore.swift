import Darwin
import Foundation

struct PanelSnapshot {
    let timestamp: Double
    let values: [String: Double]
    let recent: [String: [MetricPoint]]
    var energy: SessionEnergy? = nil
    var powerSampleTime: Double = .nan
    var samplingCadence: Double = 1
}

/// Integrate consecutive whole-system samples only. Missing data and sleep break the interval.
struct SessionEnergy {
    private var last: (time: Double, watts: Double, segment: Int)?
    private(set) var wattHours = 0.0
    private(set) var duration = 0.0

    mutating func record(_ watts: Double?, at time: Double, segment: Int, interrupted: Bool) {
        guard let watts, watts.isFinite, watts >= 0 else { last = nil; return }
        if let last, !interrupted, segment == last.segment, time > last.time {
            let dt = time - last.time
            wattHours += (last.watts + watts) * 0.5 * dt / 3600
            duration += dt
        }
        last = (time, watts, segment)
    }
}

struct HistorySubSeries {
    let key: String
    let currentValue: Double?
    let bucketSeconds: Double
    let points: [MetricPoint]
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
    var subSeries: [HistorySubSeries] = []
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
        var evictedFineSegment: Int?

        var longTerm: MetricRing { coarse?.longTerm ?? .emptyLongTerm }
        var extended: MetricRing { coarse?.extended ?? .emptyExtended }

        init(key: String, historyCapacity: Int, longTermCapacity: Int, extendedCapacity: Int) {
            let agg: MetricRing.Aggregation = (key == "mem.pressure" || key == "thermal.state") ? .maximum : (key == "battery.state" ? .latest : .mean)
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

    static func monotonicNow() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    static var historyURL: URL {
        ConfigFile.url.deletingLastPathComponent().appendingPathComponent("history.bin")
    }

    static var historyWalURL: URL {
        historyURL.deletingLastPathComponent().appendingPathComponent("history.wal")
    }

    let lock = NSLock()
    var series: [String: Series] = [:]
    var cachedSortedKeys: [String]?
    private var energy = SessionEnergy()
    private var cachedHistoryKeys: (time: Double, seriesCount: Int, keys: [String])?
    var frame: UInt64 = 0
    var current: [String: Double] = [:]
    var timestamp = -Double.infinity

    /// Fixed hardware specs that never change during a session and do not belong in History charts.
    static func isStaticMetadataKey(_ key: String) -> Bool {
        switch key {
        case "mem.total", "disk.total", "battery.designCap", "fan.min", "fan.max",
             "fan.count", "fan.manual", "fan.anyManual",
             "cpu.maxMHz.e", "cpu.maxMHz.p", "cpu.maxMHz.s", "gpu.maxMHz",
             "battery.chargeReason",
             "disk.smart.hours", "disk.smart.cycles", "disk.smart.unsafe",
             "disk.smart.errors", "disk.smart.warning", "disk.smart.critical", "disk.smart.spare", "disk.smart.tbr",
             "wifi.channel", "wifi.width", "wifi.band", "wifi.phy":
            return true
        default:
            return key.hasPrefix("fan.") && key != "fan.rpm" && key != "fan.target" && !FanMetricKeys.isHistorySeriesKey(key)
        }
    }

    /// Per-fan series recorded internally so `fan.rpm` / `fan.target` can plot all fans together
    /// without cluttering the History metric list with separate per-fan entries.
    static func isMergedSubSeriesKey(_ key: String) -> Bool {
        FanMetricKeys.isHistorySeriesKey(key)
    }

    var longestWindow = HistoryWindows.defaults.max()!
    var historyCapacity = (HistoryWindows.defaults.max()! + 9) / 10 + 1
    var longTermCapacity = 0
    var extendedCapacity = 0
    var diskHistoryDeferred = false
    var checkpointPending = false
    var needsHistoryCheckpoint: Bool { lock.withLock { checkpointPending } }
    var historyEpoch: UInt16 = 0

    var isHistoryHydrated: Bool {
        lock.withLock { !diskHistoryDeferred }
    }

    var hasRecentOrWALData: Bool {
        if Darwin.access(Self.historyWalURL.path, F_OK) == 0 { return true }
        return lock.withLock {
            guard timestamp.isFinite else { return false }
            return series.values.contains { $0.recent.containsPoints(at: timestamp) }
        }
    }

    func deferDiskHistory() {
        // Probe on the first read even when the existing files are inaccessible.
        lock.withLock {
            if series.isEmpty {
                diskHistoryDeferred = true
            }
        }
    }

    func ensureDiskHistoryLoaded(monotonicNow: Double) {
        guard monotonicNow.isFinite else { return }
        lock.lock()
        let needsLoad = diskHistoryDeferred
        lock.unlock()
        if needsLoad {
            hydrateFromDisk(monotonicNow: monotonicNow)
        }
    }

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

    func menuTrends(keys: [String], reusing recent: [String: [MetricPoint]]) -> [String: [MetricPoint]] {
        guard !keys.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        var trends = [String: [MetricPoint]](minimumCapacity: keys.count)
        for key in keys where trends[key] == nil {
            trends[key] = recent[key] ?? series[key]?.recent.points(at: timestamp)
        }
        return trends
    }

    /// Records a complete sampler frame.
    func record(_ values: [String: Double], at time: Double, segment: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard time.isFinite, time >= timestamp else { return }
        let missedTicks = time - timestamp > 65  // Sampler cadence is at most 60 seconds.
        energy.record(values["battery.systemLoad"], at: time, segment: segment, interrupted: missedTicks)
        frame &+= 1
        current = values
        timestamp = time
        let b1 = floor(time)
        let b10 = floor(time / 10.0)
        let b300 = floor(time / Double(HistoryWindows.longTermBucketSeconds))
        let b3600 = floor(time / Double(HistoryWindows.extendedBucketSeconds))
        for (key, value) in values {
            guard value.isFinite else {
                current.removeValue(forKey: key)
                continue
            }
            let samples: Series
            if let existing = series[key] {
                samples = existing
            } else {
                if Self.isStaticMetadataKey(key) { continue }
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
            samples.recent.append(point, precomputedBucket: b1)
            samples.history.append(point, averagingSince: clearedAt, precomputedBucket: b10)
            if let coarse = samples.coarse {
                if coarse.longTerm.capacity > 0 {
                    coarse.longTerm.append(point, averagingSince: clearedAt, precomputedBucket: b300)
                }
                if coarse.extended.capacity > 0 {
                    coarse.extended.append(point, averagingSince: clearedAt, precomputedBucket: b3600)
                }
            }
        }
    }

    // Only these overview rows draw sparklines. Other rows use the current reading.
    static let overviewTrendsByCard: [String: [String]] = [
        // The CPU and GPU headline trends depend on the selected display mode.
        "gpu": ["gpu.power"],
        "power": ["battery.systemLoad", "power.total"],
        "memory": ["mem.used", "swap.used"],
        "swap": ["swap.used"],
        "network": ["net.down", "net.up"],
        "thermal": ["temp.cpu", "temp.gpu"],
        "fan": ["fan.rpm", "fan.0.rpm", "fan.1.rpm", "fan.2.rpm", "fan.3.rpm"],
        "disk": ["disk.free"],
        "battery": ["battery.pct"]
    ]
    private static let overviewTrends = ["cpu.usage", "cpu.system", "mem.used", "swap.used", "net.down", "net.up", "gpu.usage", "gpu.power", "temp.cpu", "temp.gpu", "fan.rpm", "disk.free", "battery.pct"]

    func snapshot(
        trendKeys: [String]? = nil,
        window: Int = 60,
        reusingMinute minute: PanelSnapshot? = nil,
        powerSampleTime: Double = .nan,
        samplingCadence: Double = 1
    ) -> PanelSnapshot {
        lock.lock()
        if window > 60 && diskHistoryDeferred {
            lock.unlock()
            ensureDiskHistoryLoaded(monotonicNow: Self.monotonicNow())
            lock.lock()
        }
        defer { lock.unlock() }
        let requested = trendKeys ?? Self.overviewTrends
        var recent = [String: [MetricPoint]](minimumCapacity: requested.count)
        let now = timestamp.isFinite ? timestamp : 0
        // Only share one-minute arrays from the same sampler tick. Long windows
        // have different bucket widths even when their end timestamps match.
        let shared = window == 60 && minute?.timestamp == now ? minute?.recent : nil
        for key in requested where current[key] != nil {
            let pts = window <= 60
                ? (shared?[key] ?? series[key]?.recent.points(at: now) ?? [])
                : extractSeries(for: key, window: window, now: now).points
            if !pts.isEmpty {
                recent[key] = pts
            }
        }
        return PanelSnapshot(
            timestamp: now,
            values: current,
            recent: recent,
            energy: energy.duration > 0 ? energy : nil,
            powerSampleTime: powerSampleTime,
            samplingCadence: samplingCadence
        )
    }

    private func extractSeries(
        for key: String,
        window: Int,
        now: Double,
        upperBound: Double? = nil
    ) -> (points: [MetricPoint], bucketSeconds: Double) {
        func clampUpper(_ raw: [MetricPoint]) -> [MetricPoint] {
            guard let upper = upperBound, !raw.isEmpty, raw.last!.timestamp > upper else { return raw }
            var trimmed = raw
            while let last = trimmed.last, last.timestamp > upper {
                trimmed.removeLast()
            }
            return trimmed
        }
        if let samples = series[key], timestamp.isFinite {
            let start = now - Double(max(1, window))
            if window <= 60 {
                return (clampUpper(samples.recent.points(at: now, since: start)), 1)
            }
            // Use a coarser tier on its own once it can draw a meaningful curve.
            // While it fills, keep its older points and use finer samples for the tail.
            let coarse = window > HistoryWindows.mediumMaximum ? samples.coarse : nil
            let extendedRing = coarse?.extended ?? .emptyExtended
            let longRing = coarse?.longTerm ?? .emptyLongTerm
            let extended = window > HistoryWindows.longMaximum || (window > HistoryWindows.mediumMaximum && longRing.capacity == 0)
                ? extendedRing.pointIndices(at: now, since: start) : 0..<0
            if extended.count >= 24 && window > HistoryWindows.longMaximum {
                return (clampUpper(extendedRing.points(in: extended)), extendedRing.seconds)
            }
            let long = window > HistoryWindows.mediumMaximum ? longRing.pointIndices(at: now, since: start) : 0..<0
            var medium = 0..<0
            var recent = 0..<0
            let bucket: Double
            if long.count >= 24 {
                bucket = longRing.seconds
            } else {
                medium = samples.history.pointIndices(at: now, since: start)
                if medium.count >= 8 {
                    if extended.isEmpty && long.isEmpty {
                        return (clampUpper(samples.history.points(in: medium)), samples.history.seconds)
                    }
                } else {
                    recent = samples.recent.pointIndices(at: now, since: start)
                }
                bucket = medium.isEmpty ? samples.recent.seconds : samples.history.seconds
            }

            // Trim overlaps before decoding points. Finer tiers replace the coarse tail.
            var boundary = Double.infinity
            func prefix(_ indices: Range<Int>, in ring: MetricRing) -> Range<Int> {
                guard !indices.isEmpty else { return indices }
                let end = ring.lowerBound(for: boundary, in: indices)
                boundary = min(boundary, ring.timestamp(at: indices.lowerBound))
                return indices.lowerBound..<end
            }
            if let first = recent.first { boundary = samples.recent.timestamp(at: first) }
            medium = prefix(medium, in: samples.history)
            let longPrefix = prefix(long, in: longRing)
            let extendedPrefix = prefix(extended, in: extendedRing)
            var points: [MetricPoint] = []
            points.reserveCapacity(extendedPrefix.count + longPrefix.count + medium.count + recent.count)
            extendedRing.appendPoints(in: extendedPrefix, to: &points)
            longRing.appendPoints(in: longPrefix, to: &points)
            samples.history.appendPoints(in: medium, to: &points)
            samples.recent.appendPoints(in: recent, to: &points)
            return (clampUpper(points), bucket)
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

    func historySnapshot(for requested: String, window: Int, until endTimestamp: Double? = nil) -> HistorySnapshot {
        let wallNow = Date().timeIntervalSince1970
        lock.lock()
        if diskHistoryDeferred {
            lock.unlock()
            ensureDiskHistoryLoaded(monotonicNow: Self.monotonicNow())
            lock.lock()
        }
        defer { lock.unlock() }
        let liveNow = timestamp.isFinite ? timestamp : 0
        let effectiveNow = endTimestamp.map { min(liveNow, $0) } ?? liveNow
        let effectiveWall = wallNow - max(0, liveNow - effectiveNow)
        let upper = endTimestamp.map { min(liveNow, $0) }
        let keys: [String]
        if let cached = cachedHistoryKeys,
           cached.seriesCount == series.count,
           liveNow - cached.time < 15.0 {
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
            var active = allKeys.filter { key in
                guard !Self.isStaticMetadataKey(key), !Self.isMergedSubSeriesKey(key), let s = series[key] else { return false }
                return seriesHasPoints(s, at: liveNow)
            }
            // Optional providers need an entry point even before their first sample.
            for key in ["mem.bw", "wifi.rssi", "wifi.noise", "wifi.snr", "wifi.rate",
                        "disk.smart.health", "disk.smart.wear", "disk.smart.temp", "disk.smart.tbw"]
                where !active.contains(key) { active.append(key) }
            cachedHistoryKeys = (liveNow, series.count, active)
            keys = active
        }
        let canonicalRequested: String = {
            if let fan = FanMetricKeys.parsePerFanKey(requested) {
                return fan.isTarget ? "fan.target" : "fan.rpm"
            }
            return requested
        }()
        let key = keys.contains(canonicalRequested) ? canonicalRequested : keys.first ?? canonicalRequested
        let primary = extractSeries(for: key, window: window, now: effectiveNow, upperBound: upper)
        let secondary: [MetricPoint] = key == "cpu.usage" ? extractSeries(for: "cpu.system", window: window, now: effectiveNow, upperBound: upper).points : []
        var subSeries: [HistorySubSeries] = []
        if key == "fan.rpm" || key == "fan.target" {
            let isTarget = key == "fan.target"
            for slot in FanMetricKeys.slots {
                let slotKey = isTarget ? slot.target : slot.rpm
                guard series[slotKey] != nil else { continue }
                let extracted = extractSeries(for: slotKey, window: window, now: effectiveNow, upperBound: upper)
                if !extracted.points.isEmpty {
                    let cur = upper == nil ? current[slotKey] : extracted.points.last?.value
                    subSeries.append(HistorySubSeries(key: slotKey, currentValue: cur, bucketSeconds: extracted.bucketSeconds, points: extracted.points))
                }
            }
            if subSeries.count < 2 { subSeries.removeAll() }
        }
        let currentVal = upper == nil ? current[key] : primary.points.last?.value
        return HistorySnapshot(currentValue: currentVal, requested: requested, metric: key, window: window,
                               timestamp: effectiveNow, wallTimestamp: effectiveWall, bucketSeconds: primary.bucketSeconds,
                               keys: keys, points: primary.points, secondaryPoints: secondary, subSeries: subSeries)
    }


    var clearedAt = -Double.infinity
}
