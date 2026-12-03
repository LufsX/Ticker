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

struct HistorySnapshot {
    let currentValue: Double?
    let requested: String
    let metric: String
    let window: Int
    let timestamp: Double
    let keys: [String]
    let points: [MetricPoint]
}

/// Aggregates observations in occupied time buckets. Gaps stay empty; `capacity == 0` allocates nothing.
private struct MetricRing {
    enum Aggregation { case latest, mean, maximum }
    private struct Reading {
        let timestamp: Double, value: Double
    }
    private var slots = ContiguousArray<Reading>()
    // Most rings contain one continuous series. Materialize per-slot IDs on the first gap.
    private var uniformSegment = 0
    private var segments = ContiguousArray<Int>()
    let capacity: Int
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
            slots.reserveCapacity(self.capacity)
        }
    }

    mutating func append(_ point: MetricPoint, averagingSince cutoff: Double = -.infinity) {
        guard capacity > 0 else { return }
        let last = (next + capacity - 1) % capacity
        let sameBucket = !slots.isEmpty && floor(slots[last].timestamp / seconds) == floor(point.timestamp / seconds)
        let index = sameBucket ? last : next

        let storedValue: Double
        if aggregation == .mean {
            if sameBucket && slots[last].timestamp >= cutoff && activeBucketCount > 0 && activeBucketSegment == point.segment {
                activeBucketSum += point.value
                activeBucketCount += 1
                storedValue = activeBucketSum / Double(activeBucketCount)
            } else {
                activeBucketSum = point.value
                activeBucketCount = 1
                activeBucketSegment = point.segment
                storedValue = point.value
            }
        } else if aggregation == .maximum, sameBucket, slots[last].timestamp >= cutoff,
                  activeBucketSegment == point.segment {
            storedValue = max(slots[last].value, point.value)
        } else {
            activeBucketSegment = point.segment
            storedValue = point.value
        }

        if slots.isEmpty { uniformSegment = point.segment }
        if segments.isEmpty && point.segment != uniformSegment {
            segments.reserveCapacity(capacity)
            segments.append(contentsOf: repeatElement(uniformSegment, count: slots.count))
        }
        let reading = Reading(timestamp: point.timestamp, value: storedValue)
        if index == slots.count {
            slots.append(reading)
            if !segments.isEmpty { segments.append(point.segment) }
        } else {
            slots[index] = reading
            if !segments.isEmpty { segments[index] = point.segment }
        }
        if !sameBucket { next = (next + 1) % capacity }
    }

    func containsPoints(at now: Double) -> Bool {
        guard capacity > 0, !slots.isEmpty else { return false }
        let last = slots[(next + capacity - 1) % capacity]
        return floor(now / seconds) - floor(last.timestamp / seconds) < Double(capacity)
    }

    func points(at now: Double, since start: Double? = nil) -> [MetricPoint] {
        guard capacity > 0, !slots.isEmpty else { return [] }
        let earliest = max(start ?? -.infinity, (floor(now / seconds) - Double(capacity - 1)) * seconds)
        let first = slots.count == capacity ? next : 0
        var low = 0, high = slots.count
        while low < high {
            let mid = (low + high) / 2
            if slots[(first + mid) % capacity].timestamp < earliest { low = mid + 1 }
            else { high = mid }
        }
        var result: [MetricPoint] = []
        result.reserveCapacity(slots.count - low)
        for offset in low..<slots.count {
            let index = (first + offset) % capacity
            let reading = slots[index]
            result.append(MetricPoint(timestamp: reading.timestamp, value: reading.value,
                                      segment: segments.isEmpty ? uniformSegment : segments[index]))
        }
        return result
    }

    func resized(to capacity: Int, at now: Double) -> MetricRing {
        var ring = MetricRing(capacity: capacity, seconds: seconds, aggregation: aggregation)
        if capacity > 0 {
            for point in points(at: now) { ring.append(point) }
            ring.activeBucketSum = activeBucketSum
            ring.activeBucketCount = activeBucketCount
            ring.activeBucketSegment = activeBucketSegment
        }
        return ring
    }
}

enum HistoryWindows {
    static let defaults = [60, 300, 3600]
    static let mediumMaximum = 6 * 3600       // 6 hours at 10s resolution
    static let maximum = 7 * 86400            // 7 days at 5-minute resolution
    static let longTermBucketSeconds = 300    // 5-minute buckets for >6h windows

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
        var lastSamplerSegment: Int?
        var lineSegment = 0

        init(key: String, historyCapacity: Int, longTermCapacity: Int) {
            history = MetricRing(capacity: historyCapacity, seconds: 10)
            longTerm = MetricRing(capacity: longTermCapacity, seconds: Double(HistoryWindows.longTermBucketSeconds), aggregation: key == "mem.pressure" ? .maximum : .mean)
        }
    }

    static var historyURL: URL {
        ConfigFile.url.deletingLastPathComponent().appendingPathComponent("history.bin")
    }

    private let lock = NSLock()
    private var series: [String: Series] = [:]
    private var current: [String: Double] = [:]
    private var timestamp = -Double.infinity

    private var longestWindow = HistoryWindows.defaults.max()!
    private var historyCapacity = (HistoryWindows.defaults.max()! + 9) / 10 + 1
    private var longTermCapacity = 0

    func configureHistory(windows: [Int]) {
        let choices = HistoryWindows.bounded(windows)
        let longest = choices.last!
        let mediumSpan = choices.last { $0 <= HistoryWindows.mediumMaximum } ?? 60
        let nextHistoryCap = (mediumSpan + 9) / 10 + 1
        let bucket = HistoryWindows.longTermBucketSeconds
        let nextLongCap = longest > HistoryWindows.mediumMaximum ? (longest + bucket - 1) / bucket + 1 : 0

        lock.lock()
        defer { lock.unlock() }
        longestWindow = longest
        guard historyCapacity != nextHistoryCap || longTermCapacity != nextLongCap else { return }
        for samples in series.values {
            let previousLong = samples.longTerm
            if longTermCapacity != nextLongCap {
                samples.longTerm = samples.longTerm.resized(to: nextLongCap, at: timestamp)
                if longTermCapacity == 0 && nextLongCap > 0 {
                    for point in samples.history.points(at: timestamp) {
                        samples.longTerm.append(point, averagingSince: clearedAt)
                    }
                }
            }
            if historyCapacity != nextHistoryCap {
                let detail = samples.history.points(at: timestamp)
                var resized = MetricRing(capacity: nextHistoryCap, seconds: 10)
                if nextHistoryCap > historyCapacity {
                    Self.seedMedium(&resized, from: previousLong.points(at: timestamp, since: timestamp - Double(mediumSpan)), before: detail.first, now: timestamp)
                }
                for point in detail { resized.append(point) }
                samples.history = resized
            }
        }
        historyCapacity = nextHistoryCap
        longTermCapacity = nextLongCap
    }

    private static func seedMedium(_ ring: inout MetricRing, from coarse: [MetricPoint], before first: MetricPoint?, now: Double) {
        let boundary = first?.timestamp ?? .infinity
        let start = (floor(now / ring.seconds) - Double(ring.capacity - 1)) * ring.seconds
        guard boundary > start + ring.seconds else { return }
        for point in coarse.prefix(while: { $0.timestamp < boundary }) where point.timestamp >= start { ring.append(point) }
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
                samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity)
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
            if samples.longTerm.capacity > 0 {
                samples.longTerm.append(point, averagingSince: clearedAt)
            }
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

    func historySnapshot(for requested: String, window: Int) -> HistorySnapshot {
        lock.lock()
        defer { lock.unlock() }
        let now = timestamp.isFinite ? timestamp : 0
        let keys = series.compactMap { entry -> String? in
            let s = entry.value
            return (s.recent.containsPoints(at: now) || s.history.containsPoints(at: now) || s.longTerm.containsPoints(at: now)) ? entry.key : nil
        }.sorted()
        let key = keys.contains(requested) ? requested : keys.first ?? requested
        let points: [MetricPoint]
        if let samples = series[key], timestamp.isFinite {
            let start = now - Double(max(1, window))
            if window <= 60 {
                points = samples.recent.points(at: now, since: start)
            } else if window > HistoryWindows.mediumMaximum && samples.longTerm.capacity > 0 {
                let longPoints = samples.longTerm.points(at: now, since: start)
                if longPoints.count >= 24 {
                    points = longPoints
                } else {
                    let detail = mergeRecentAndMedium(samples: samples, now: now, start: start)
                    let boundary = detail.first?.timestamp ?? .infinity
                    points = longPoints.prefix { $0.timestamp < boundary } + detail
                }
            } else {
                points = mergeRecentAndMedium(samples: samples, now: now, start: start)
            }
        } else {
            points = []
        }
        return HistorySnapshot(currentValue: current[key], requested: requested, metric: key, window: window, timestamp: now, keys: keys, points: points)
    }

    private func mergeRecentAndMedium(samples: Series, now: Double, start: Double) -> [MetricPoint] {
        let recent = samples.recent.points(at: now, since: start)
        let boundary = recent.first?.timestamp ?? .infinity
        let medium = samples.history.points(at: now, since: start)
        var merged: [MetricPoint] = []
        merged.reserveCapacity(medium.count + recent.count)
        for p in medium where p.timestamp < boundary { merged.append(p) }
        merged.append(contentsOf: recent)
        return merged
    }

    // MARK: - Compact Binary Persistence

    private static let fileMagic: [UInt8] = [0x54, 0x4B, 0x48, 0x53] // "TKHS"
    private static let fileVersion: UInt16 = 1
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
                let rings = lock.withLock { series[key].map { [$0.recent, $0.history, $0.longTerm] } } ?? []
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
                  let version: UInt16 = readLE(from: buf, at: &cursor), version == Self.fileVersion,
                  let _: UInt16 = readLE(from: buf, at: &cursor),
                  let saved: UInt64 = readLE(from: buf, at: &cursor), Double(bitPattern: saved).isFinite,
                  let count: UInt32 = readLE(from: buf, at: &cursor), count <= 2048 else { return false }
            var restored: [String: Series] = [:]
            for _ in 0..<count {
                guard let length: UInt16 = readLE(from: buf, at: &cursor), length > 0,
                      cursor + Int(length) <= buf.count,
                      let key = String(bytes: buf[cursor..<cursor + Int(length)], encoding: .utf8),
                      restored[key] == nil else { return false }
                cursor += Int(length)
                guard let recent = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: 60, capacity: 60),
                      let medium = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(historyCapacity * 10), capacity: HistoryWindows.mediumMaximum / 10 + 1),
                      let long = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(longestWindow), capacity: HistoryWindows.maximum / HistoryWindows.longTermBucketSeconds + 1)
                else { return false }
                guard !recent.isEmpty || !medium.isEmpty || !long.isEmpty else { continue }
                let samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity)
                for p in recent { samples.recent.append(p) }
                Self.seedMedium(&samples.history, from: long, before: medium.first, now: monotonicNow)
                for p in medium { samples.history.append(p) }
                if longTermCapacity > 0 {
                    for p in long.isEmpty ? medium : long { samples.longTerm.append(p) }
                }
                samples.lineSegment = max(recent.last?.segment ?? 0, medium.last?.segment ?? 0, long.last?.segment ?? 0) + 1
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
        data.append(hasSegments ? 1 : 0)

        let pairBytes = points.count * 16
        let segBytes = hasSegments ? points.count * 4 : 0
        let baseOffset = data.count
        data.count += pairBytes + segBytes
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
        }
    }

    private func decodeTier(from buf: UnsafeRawBufferPointer, at cursor: inout Int,
                            wallNow: Double, monotonicNow: Double, maxAge: Double, capacity: Int) -> [MetricPoint]? {
        guard let countRaw: UInt32 = readLE(from: buf, at: &cursor), countRaw <= capacity else { return nil }
        let count = Int(countRaw)
        guard count > 0 else { return [] }
        guard cursor < buf.count else { return nil }
        guard buf[cursor] <= 1 else { return nil }
        let hasSegments = buf[cursor] != 0
        cursor += 1

        let pairBytes = count * 16
        let segBytes = hasSegments ? count * 4 : 0
        guard cursor + pairBytes + segBytes <= buf.count else { return nil }

        let pairBase = cursor
        let segBase = cursor + pairBytes
        cursor += pairBytes + segBytes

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
            result.append(MetricPoint(timestamp: time, value: value, segment: seg))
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
