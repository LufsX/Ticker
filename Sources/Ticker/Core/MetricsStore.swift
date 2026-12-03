import Foundation

struct MetricPoint {
    let timestamp: Double
    let value: Double
    let min: Double
    let max: Double
    var segment = 0  // Changes when sampling resumes after a pause.

    init(timestamp: Double, value: Double, min: Double? = nil, max: Double? = nil, segment: Int = 0) {
        self.timestamp = timestamp
        self.value = value
        self.min = min ?? value
        self.max = max ?? value
        self.segment = segment
    }

    var hasSpread: Bool { max > min }
}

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

/// Aggregates observations in occupied time buckets. Gaps stay empty; `capacity == 0` allocates nothing.
private struct MetricRing {
    enum Aggregation { case latest, mean, maximum }
    private struct Reading {
        let timestamp: Double, value: Double
    }
    private struct Bounds {
        let low: Double, high: Double
    }
    private var slots = ContiguousArray<Reading>()
    // Materialize min/max envelope bounds only when a bucket actually observes spread.
    private var bounds = ContiguousArray<Bounds>()
    // Most rings contain one continuous series. Materialize per-slot IDs on the first gap.
    private var uniformSegment = 0
    private var segments = ContiguousArray<Int>()
    let capacity: Int
    private var lastBucket = -Double.infinity
    private var next = 0
    let seconds: Double
    private let aggregation: Aggregation
    private var activeBucketSum = 0.0
    private var activeBucketCount = 0
    private var activeBucketSegment = 0

    init(capacity: Int, seconds: Double, aggregation: Aggregation = .latest) {
        self.capacity = max(0, capacity)
        self.seconds = seconds
        self.aggregation = aggregation
        if self.capacity > 0 {
            // Keep the first minute of recent data reserved and grow longer tiers as they fill.
            slots.reserveCapacity(min(self.capacity, 60))
        }
    }

    mutating func append(_ point: MetricPoint, averagingSince cutoff: Double = -.infinity) {
        guard capacity > 0 else { return }
        let last = next > 0 ? next - 1 : slots.count - 1
        let bucket = floor(point.timestamp / seconds)
        let sameBucket = bucket == lastBucket
        let index = sameBucket ? last : next
        var storedValue = point.value
        var lo = point.min, hi = point.max
        if aggregation != .latest {
            if sameBucket && slots[last].timestamp >= cutoff && activeBucketSegment == point.segment {
                lo = min(lo, bounds.isEmpty ? slots[last].value : bounds[last].low)
                hi = max(hi, bounds.isEmpty ? slots[last].value : bounds[last].high)
                if aggregation == .mean {
                    activeBucketSum += point.value
                    activeBucketCount += 1
                    storedValue = activeBucketSum / Double(activeBucketCount)
                } else {
                    storedValue = max(slots[last].value, point.value)
                }
            } else {
                activeBucketSum = point.value
                activeBucketCount = 1
                activeBucketSegment = point.segment
            }
            lo = min(lo, storedValue)
            hi = max(hi, storedValue)
        }
        let needsBounds = aggregation != .latest && (lo != storedValue || hi != storedValue)
        if needsBounds && bounds.isEmpty {
            bounds.reserveCapacity(slots.capacity)
            for existing in slots { bounds.append(Bounds(low: existing.value, high: existing.value)) }
        }
        if slots.isEmpty { uniformSegment = point.segment }
        if segments.isEmpty && point.segment != uniformSegment {
            segments.reserveCapacity(slots.capacity)
            segments.append(contentsOf: repeatElement(uniformSegment, count: slots.count))
        }
        let reading = Reading(timestamp: point.timestamp, value: storedValue)
        if index == slots.count {
            // Grow long windows as they fill. Cap the last growth at the configured ring size.
            if index == slots.capacity {
                let size = min(capacity, max(1, index * 2))
                slots.reserveCapacity(size)
                if needsBounds || !bounds.isEmpty { bounds.reserveCapacity(size) }
                if !segments.isEmpty { segments.reserveCapacity(size) }
            }
            slots.append(reading)
            if needsBounds || !bounds.isEmpty { bounds.append(Bounds(low: lo, high: hi)) }
            if !segments.isEmpty { segments.append(point.segment) }
        } else {
            slots[index] = reading
            if !bounds.isEmpty { bounds[index] = Bounds(low: lo, high: hi) }
            if !segments.isEmpty { segments[index] = point.segment }
        }
        if !sameBucket {
            lastBucket = bucket
            next = next + 1 == capacity ? 0 : next + 1
        }
    }

    func containsPoints(at now: Double) -> Bool {
        guard capacity > 0, !slots.isEmpty else { return false }
        return floor(now / seconds) - lastBucket < Double(capacity)
    }

    func points(at now: Double, since start: Double? = nil) -> [MetricPoint] {
        guard capacity > 0, !slots.isEmpty else { return [] }
        let earliest = max(start ?? -.infinity, (floor(now / seconds) - Double(capacity - 1)) * seconds)
        let first = slots.count == capacity ? next : 0
        var low = 0, high = slots.count
        while low < high {
            let mid = (low + high) / 2
            let position = first + mid
            let index = position < capacity ? position : position - capacity
            if slots[index].timestamp < earliest { low = mid + 1 }
            else { high = mid }
        }
        var result: [MetricPoint] = []
        result.reserveCapacity(slots.count - low)
        var index = first + low
        if index >= capacity { index -= capacity }
        for _ in low..<slots.count {
            let reading = slots[index]
            let seg = segments.isEmpty ? uniformSegment : segments[index]
            if bounds.isEmpty {
                result.append(MetricPoint(timestamp: reading.timestamp, value: reading.value, segment: seg))
            } else {
                let b = bounds[index]
                result.append(MetricPoint(timestamp: reading.timestamp, value: reading.value, min: b.low, max: b.high, segment: seg))
            }
            index += 1
            if index == capacity { index = 0 }
        }
        return result
    }

    mutating func seed(from coarse: [MetricPoint], before first: MetricPoint?, now: Double, cutoff: Double = -.infinity) {
        let boundary = first?.timestamp ?? .infinity
        let start = (floor(now / seconds) - Double(capacity - 1)) * seconds
        guard boundary > start + seconds else { return }
        for point in coarse.prefix(while: { $0.timestamp < boundary }) where point.timestamp >= start {
            append(point, averagingSince: cutoff)
        }
    }

    func resized(to capacity: Int, at now: Double, older: [MetricPoint] = [], cutoff: Double = -.infinity) -> MetricRing {
        var ring = MetricRing(capacity: capacity, seconds: seconds, aggregation: aggregation)
        if capacity > 0 {
            let existing = points(at: now)
            ring.seed(from: older, before: existing.first, now: now, cutoff: cutoff)
            for point in existing { ring.append(point, averagingSince: cutoff) }
            if !existing.isEmpty {
                ring.activeBucketSum = activeBucketSum
                ring.activeBucketCount = activeBucketCount
                ring.activeBucketSegment = activeBucketSegment
            }
        }
        return ring
    }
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
    private final class Series {
        var recent = MetricRing(capacity: 60, seconds: 1)
        var history: MetricRing
        var longTerm: MetricRing
        var extended: MetricRing
        var lastFrame: UInt64 = 0
        var lastSamplerSegment: Int?
        var lineSegment = 0

        init(key: String, historyCapacity: Int, longTermCapacity: Int, extendedCapacity: Int) {
            let agg: MetricRing.Aggregation = key == "mem.pressure" ? .maximum : (key == "battery.state" ? .latest : .mean)
            history = MetricRing(capacity: historyCapacity, seconds: 10, aggregation: agg)
            longTerm = MetricRing(capacity: longTermCapacity, seconds: Double(HistoryWindows.longTermBucketSeconds), aggregation: agg)
            extended = MetricRing(capacity: extendedCapacity, seconds: Double(HistoryWindows.extendedBucketSeconds), aggregation: agg)
        }
    }

    static var historyURL: URL {
        ConfigFile.url.deletingLastPathComponent().appendingPathComponent("history.bin")
    }

    private let lock = NSLock()
    private var series: [String: Series] = [:]
    private var frame: UInt64 = 0
    private var current: [String: Double] = [:]
    private var timestamp = -Double.infinity

    private var longestWindow = HistoryWindows.defaults.max()!
    private var historyCapacity = (HistoryWindows.defaults.max()! + 9) / 10 + 1
    private var longTermCapacity = 0
    private var extendedCapacity = 0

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
            if extendedCapacity != nextExtendedCap {
                samples.extended = samples.extended.resized(to: nextExtendedCap, at: timestamp)
                if extendedCapacity == 0 && nextExtendedCap > 0 {
                    let seedSource = previousLong.containsPoints(at: timestamp) ? previousLong.points(at: timestamp) : detail
                    for point in seedSource {
                        samples.extended.append(point, averagingSince: clearedAt)
                    }
                    if previousLong.containsPoints(at: timestamp), let tailCutoff = seedSource.last?.timestamp {
                        for point in detail where point.timestamp > tailCutoff {
                            samples.extended.append(point, averagingSince: clearedAt)
                        }
                    }
                }
            }
            if longTermCapacity != nextLongCap {
                samples.longTerm = samples.longTerm.resized(to: nextLongCap, at: timestamp)
                if longTermCapacity == 0 && nextLongCap > 0 {
                    if previousExtended.containsPoints(at: timestamp) {
                        samples.longTerm.seed(from: previousExtended.points(at: timestamp, since: timestamp - Double(longSpan)), before: detail.first, now: timestamp, cutoff: clearedAt)
                    }
                    for point in detail {
                        samples.longTerm.append(point, averagingSince: clearedAt)
                    }
                }
            }
            if historyCapacity != nextHistoryCap {
                let coarse = previousLong.containsPoints(at: timestamp) ? previousLong : previousExtended
                let older = nextHistoryCap > historyCapacity ? coarse.points(at: timestamp, since: timestamp - Double(mediumSpan)) : []
                samples.history = samples.history.resized(to: nextHistoryCap, at: timestamp, older: older, cutoff: clearedAt)
            }
        }
        historyCapacity = nextHistoryCap
        longTermCapacity = nextLongCap
        extendedCapacity = nextExtendedCap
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
            if samples.longTerm.capacity > 0 {
                samples.longTerm.append(point, averagingSince: clearedAt)
            }
            if samples.extended.capacity > 0 {
                samples.extended.append(point, averagingSince: clearedAt)
            }
        }
    }

    // Only these overview rows draw sparklines. Other rows use the current reading.
    private static let overviewTrends = ["cpu.usage", "cpu.system", "mem.used", "swap.used", "net.down", "net.up", "gpu.usage", "gpu.power", "temp.cpu", "temp.gpu", "fan.rpm", "disk.free", "battery.pct"]
    func snapshot() -> PanelSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var recent = [String: [MetricPoint]]()
        for key in Self.overviewTrends { recent[key] = series[key]?.recent.points(at: timestamp) }
        return PanelSnapshot(timestamp: timestamp.isFinite ? timestamp : 0, values: current, recent: recent)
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

    func historySnapshot(for requested: String, window: Int) -> HistorySnapshot {
        let wallNow = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        let now = timestamp.isFinite ? timestamp : 0
        let keys = series.compactMap { entry -> String? in
            let s = entry.value
            return (s.recent.containsPoints(at: now) || s.history.containsPoints(at: now) || s.longTerm.containsPoints(at: now) || s.extended.containsPoints(at: now)) ? entry.key : nil
        }.sorted()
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

    // MARK: - Compact Binary Persistence

    private static let fileMagic: [UInt8] = [0x54, 0x4B, 0x48, 0x53] // "TKHS"
    private static let fileVersion: UInt16 = 2
    private var clearedAt = -Double.infinity

    // The sampler queue owns mutations. UI snapshots can read between series.
    @discardableResult
    func saveToDisk(monotonicNow: Double) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let wallNow = Date().timeIntervalSince1970
        let keys = lock.withLock { Array(series.keys) }
        let url = Self.historyURL
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: temporary, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let file = try FileHandle(forWritingTo: temporary)
            var header = Data(Self.fileMagic)
            appendLE(Self.fileVersion, to: &header)
            appendLE(UInt16(0), to: &header)
            appendLE(wallNow.bitPattern, to: &header)
            appendLE(UInt32(0), to: &header)
            try file.write(contentsOf: header)
            var count: UInt32 = 0
            for key in keys {
                guard let length = UInt16(exactly: key.utf8.count), length > 0 else { continue }
                let rings = lock.withLock { series[key].map { [$0.recent, $0.history, $0.longTerm, $0.extended] } } ?? []
                guard rings.contains(where: { $0.containsPoints(at: monotonicNow) }) else { continue }
                var chunk = Data()
                appendLE(length, to: &chunk)
                chunk.append(contentsOf: key.utf8)
                var segmentBase: Int?
                for ring in rings {
                    let points = ring.points(at: monotonicNow, since: clearedAt)
                    if segmentBase == nil { segmentBase = points.first?.segment }
                    encodeTier(points, segmentBase: segmentBase ?? 0, wallNow: wallNow, monotonicNow: monotonicNow, to: &chunk)
                }
                if segmentBase != nil {
                    try file.write(contentsOf: chunk)
                    count += 1
                }
            }
            try file.seek(toOffset: UInt64(header.count - 4))
            var encodedCount = Data()
            appendLE(count, to: &encodedCount)
            try file.write(contentsOf: encodedCount)
            try file.close()
            if count == 0 && !FileManager.default.fileExists(atPath: url.path) { return true }
            guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return true
        } catch {
            NSLog("Ticker: failed to save history: %@", error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func loadFromDisk(monotonicNow: Double) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let url = Self.historyURL
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 20 else { return false }
        let wallNow = Date().timeIntervalSince1970
        // Startup owns the sampler queue. Publish decoded rings only after validating the whole file.
        lock.lock()
        defer { lock.unlock() }
        guard series.isEmpty else { return false }
        return data.withUnsafeBytes { buf in
            var cursor = 4
            guard buf.prefix(4).elementsEqual(Self.fileMagic),
                  let version: UInt16 = readLE(from: buf, at: &cursor), version == 1 || version == Self.fileVersion,
                  let _: UInt16 = readLE(from: buf, at: &cursor),
                  let saved: UInt64 = readLE(from: buf, at: &cursor), Double(bitPattern: saved).isFinite,
                  let count: UInt32 = readLE(from: buf, at: &cursor), count <= 2048 else { return false }
            let allowBounds = version >= 2
            let maxLongAge = Double(min(longestWindow, HistoryWindows.longMaximum))
            let maxLongCap = HistoryWindows.longMaximum / HistoryWindows.longTermBucketSeconds + 1
            let maxExtCap = HistoryWindows.maximum / HistoryWindows.extendedBucketSeconds + 1
            var restored: [String: Series] = [:]
            for _ in 0..<count {
                guard let length: UInt16 = readLE(from: buf, at: &cursor), length > 0,
                      cursor + Int(length) <= buf.count,
                      let key = String(bytes: buf[cursor..<cursor + Int(length)], encoding: .utf8),
                      restored[key] == nil else { return false }
                cursor += Int(length)
                guard let recent = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: 60, capacity: 60, allowBounds: allowBounds),
                      let medium = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(historyCapacity * 10), capacity: HistoryWindows.mediumMaximum / 10 + 1, allowBounds: allowBounds),
                      let long = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: maxLongAge, capacity: maxLongCap, allowBounds: allowBounds)
                else { return false }
                let extended: [MetricPoint]
                if version >= 2 {
                    guard let ext = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(longestWindow), capacity: maxExtCap, allowBounds: true)
                    else { return false }
                    extended = ext
                } else {
                    extended = []
                }
                guard !recent.isEmpty || !medium.isEmpty || !long.isEmpty || !extended.isEmpty else { continue }
                let samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
                for p in recent { samples.recent.append(p) }
                samples.history.seed(from: long.isEmpty ? extended : long, before: medium.first, now: monotonicNow)
                for p in medium { samples.history.append(p) }
                if longTermCapacity > 0 {
                    if !extended.isEmpty {
                        samples.longTerm.seed(from: extended, before: long.first ?? medium.first, now: monotonicNow)
                    }
                    for p in long.isEmpty ? medium : long { samples.longTerm.append(p) }
                }
                if extendedCapacity > 0 {
                    if !extended.isEmpty {
                        for p in extended { samples.extended.append(p) }
                    } else {
                        for p in long.isEmpty ? medium : long { samples.extended.append(p) }
                    }
                }
                samples.lineSegment = max(recent.last?.segment ?? 0, medium.last?.segment ?? 0, long.last?.segment ?? 0, extended.last?.segment ?? 0) + 1
                restored[key] = samples
            }
            guard cursor == buf.count, !restored.isEmpty else { return false }
            series = restored
            timestamp = monotonicNow
            return true
        }
    }

    // Save, clear and record are ordered by the sampler queue.
    func clearDiskHistory(at now: Double) throws {
        do { try FileManager.default.removeItem(at: Self.historyURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        clearedAt = now
    }

    static func diskHistorySizeBytes() -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: historyURL.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private func encodeTier(_ points: [MetricPoint], segmentBase: Int, wallNow: Double, monotonicNow: Double, to data: inout Data) {
        appendLE(UInt32(points.count), to: &data)
        guard !points.isEmpty else { return }
        let firstSeg = points[0].segment
        let hasSegments = firstSeg != segmentBase || points.contains { $0.segment != firstSeg }
        let hasBounds = points.contains { $0.min != $0.value || $0.max != $0.value }
        let flags: UInt8 = (hasSegments ? 1 : 0) | (hasBounds ? 2 : 0)
        data.append(flags)

        let pairBytes = points.count * 16
        let segBytes = hasSegments ? points.count * 4 : 0
        let boundBytes = hasBounds ? points.count * 16 : 0
        let baseOffset = data.count
        data.count += pairBytes + segBytes + boundBytes
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = baseOffset
            let timeDelta = wallNow - monotonicNow
            for p in points {
                var wallBits = (p.timestamp + timeDelta).bitPattern.littleEndian
                var valBits = p.value.bitPattern.littleEndian
                memcpy(base + offset, &wallBits, 8)
                memcpy(base + offset + 8, &valBits, 8)
                offset += 16
            }
            if hasSegments {
                for p in points {
                    var segBits = Int32(clamping: p.segment - segmentBase).littleEndian
                    memcpy(base + offset, &segBits, 4)
                    offset += 4
                }
            }
            if hasBounds {
                for p in points {
                    var loBits = p.min.bitPattern.littleEndian
                    var hiBits = p.max.bitPattern.littleEndian
                    memcpy(base + offset, &loBits, 8)
                    memcpy(base + offset + 8, &hiBits, 8)
                    offset += 16
                }
            }
        }
    }

    private func decodeTier(from buf: UnsafeRawBufferPointer, at cursor: inout Int,
                            wallNow: Double, monotonicNow: Double, maxAge: Double, capacity: Int,
                            allowBounds: Bool) -> [MetricPoint]? {
        guard let countRaw: UInt32 = readLE(from: buf, at: &cursor), countRaw <= capacity else { return nil }
        let count = Int(countRaw)
        guard count > 0 else { return [] }
        guard cursor < buf.count else { return nil }
        let flags = buf[cursor]
        guard flags <= (allowBounds ? 3 : 1) else { return nil }
        let hasSegments = (flags & 1) != 0
        let hasBounds = allowBounds && (flags & 2) != 0
        cursor += 1

        let pairBytes = count * 16
        let segBytes = hasSegments ? count * 4 : 0
        let boundBytes = hasBounds ? count * 16 : 0
        guard cursor + pairBytes + segBytes + boundBytes <= buf.count else { return nil }

        let pairBase = cursor
        let segBase = cursor + pairBytes
        let boundBase = segBase + segBytes
        cursor += pairBytes + segBytes + boundBytes

        var result: [MetricPoint] = []
        guard maxAge.isFinite else { return [] }
        for i in 0..<count {
            let pOff = pairBase + i * 16
            let tBits = UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: pOff, as: UInt64.self))
            let vBits = UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: pOff + 8, as: UInt64.self))
            let wallTime = Double(bitPattern: tBits)
            let value = Double(bitPattern: vBits)
            guard wallTime.isFinite, value.isFinite else { continue }
            let age = wallNow - wallTime
            guard age >= -5, age <= maxAge else { continue }
            let seg = hasSegments
                ? Int(Int32(littleEndian: buf.loadUnaligned(fromByteOffset: segBase + i * 4, as: Int32.self)))
                : 0
            let time = monotonicNow - max(0, age)
            guard time >= (result.last?.timestamp ?? -.infinity) else { return nil }
            var lo = value
            var hi = value
            if hasBounds {
                let bOff = boundBase + i * 16
                let rawLo = Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: bOff, as: UInt64.self)))
                let rawHi = Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: bOff + 8, as: UInt64.self)))
                if rawLo.isFinite, rawHi.isFinite {
                    lo = Swift.min(rawLo, value)
                    hi = Swift.max(rawHi, value)
                }
            }
            result.append(MetricPoint(timestamp: time, value: value, min: lo, max: hi, segment: seg))
        }
        return result
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func readLE<T: FixedWidthInteger>(from buf: UnsafeRawBufferPointer, at cursor: inout Int) -> T? {
        let size = MemoryLayout<T>.size
        guard cursor + size <= buf.count else { return nil }
        let raw = buf.loadUnaligned(fromByteOffset: cursor, as: T.self)
        cursor += size
        return T(littleEndian: raw)
    }
}
