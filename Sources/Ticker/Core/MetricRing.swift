import Foundation

struct MetricPoint: Equatable {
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

/// Aggregates observations in occupied time buckets using 8-byte readings (`1/64s` tick offset + `Float` value),
/// cutting multi-tier history footprint by >50%. Gaps stay empty; `capacity == 0` allocates nothing.
struct MetricRing {
    enum Aggregation { case latest, mean, maximum }
    private static let ticksPerSecond = 64.0
    private static let invTicksPerSecond = 1.0 / 64.0

    private struct Reading {
        var ticks: Int32
        var value: Float
    }
    private struct Bounds {
        var low: Float
        var high: Float
    }
    private var baseTimestamp = 0.0
    private var slots = ContiguousArray<Reading>()
    // Materialize min/max envelope bounds only when a bucket actually observes spread.
    private var bounds = ContiguousArray<Bounds>()
    // Most rings contain one continuous series. Materialize per-slot IDs on the first gap.
    private var uniformSegment: UInt16 = 0
    private var coarseSegment: UInt16 = 0
    private var lastSourceSegment: Int = 0
    private var segments = ContiguousArray<UInt16>()
    let capacity: Int
    private var lastBucket = -Double.infinity
    private var next = 0
    let seconds: Double
    private let aggregation: Aggregation
    private var activeBucketSum = 0.0
    private var activeBucketMin = 0.0
    private var activeBucketMax = 0.0
    private var activeBucketCount = 0
    private var activeBucketSegment = 0
    private var headBucket = -Double.infinity
    private var headBucketCount = 0

    init(capacity: Int, seconds: Double, aggregation: Aggregation = .latest) {
        self.capacity = max(0, capacity)
        self.seconds = seconds
        self.aggregation = aggregation
    }

    mutating func reserveExact(_ count: Int) {
        guard capacity > 0, count > 0 else { return }
        let clamped = min(capacity, count)
        if clamped > slots.capacity { slots.reserveCapacity(clamped) }
    }

    @inline(__always)
    private func decodeTimestamp(_ r: Reading) -> Double {
        baseTimestamp + Double(r.ticks) * Self.invTicksPerSecond
    }

    private mutating func encodeTicks(_ timestamp: Double) -> Int32 {
        if slots.isEmpty {
            baseTimestamp = floor(timestamp)
        }
        var scaled = (timestamp - baseTimestamp) * Self.ticksPerSecond
        if abs(scaled) > 2_000_000_000 {
            let nextBase = floor(timestamp)
            for i in slots.indices {
                let ts = baseTimestamp + Double(slots[i].ticks) * Self.invTicksPerSecond
                slots[i].ticks = Int32(clamping: Int64(((ts - nextBase) * Self.ticksPerSecond).rounded()))
            }
            baseTimestamp = nextBase
            scaled = (timestamp - baseTimestamp) * Self.ticksPerSecond
        }
        return Int32(clamping: Int64(scaled.rounded()))
    }

    mutating func append(_ point: MetricPoint, averagingSince cutoff: Double = -.infinity, precomputedBucket: Double? = nil, weight: Int = 1) {
        guard capacity > 0 else { return }
        let w = max(1, weight)
        let last = next > 0 ? next - 1 : slots.count - 1
        let bucket = precomputedBucket ?? floor(point.timestamp / seconds)
        let sameBucket = bucket == lastBucket && last >= 0
        let index = sameBucket ? last : next
        let effectiveSegment: Int
        if seconds >= 300 {
            if slots.isEmpty {
                coarseSegment = 0
                lastSourceSegment = point.segment
            } else if !sameBucket && ((bucket - lastBucket) > 2 || ((bucket - lastBucket) > 1 && point.segment != lastSourceSegment)) {
                coarseSegment &+= 1
            }
            lastSourceSegment = point.segment
            effectiveSegment = Int(coarseSegment)
        } else {
            effectiveSegment = point.segment
        }
        let wasEmpty = slots.isEmpty
        var storedValue = point.value
        var lo = point.min, hi = point.max
        if aggregation != .latest {
            if sameBucket && decodeTimestamp(slots[last]) >= cutoff && activeBucketSegment == effectiveSegment {
                let prevVal = Double(slots[last].value)
                let prevLo = bounds.isEmpty ? prevVal : Double(bounds[last].low)
                let prevHi = bounds.isEmpty ? prevVal : Double(bounds[last].high)
                lo = min(lo, prevLo)
                hi = max(hi, prevHi)
                activeBucketMin = min(activeBucketMin, point.value)
                activeBucketMax = max(activeBucketMax, point.value)
                if aggregation == .mean {
                    activeBucketSum += point.value * Double(w)
                    activeBucketCount += w
                    // Avoid 1-ULP IEEE-754 division drift on constant metrics so bounds stay unallocated.
                    storedValue = activeBucketMin == activeBucketMax
                        ? activeBucketMin
                        : activeBucketSum / Double(activeBucketCount)
                } else {
                    storedValue = max(prevVal, point.value)
                }
            } else {
                activeBucketSum = point.value * Double(w)
                activeBucketMin = point.value
                activeBucketMax = point.value
                activeBucketCount = w
                activeBucketSegment = effectiveSegment
            }
            if wasEmpty {
                headBucket = bucket
                headBucketCount = activeBucketCount
            } else if sameBucket && bucket == headBucket {
                headBucketCount = activeBucketCount
            }
            lo = min(lo, storedValue)
            hi = max(hi, storedValue)
        }
        let fVal = Float(storedValue)
        guard fVal.isFinite else { return }
        var fLo = fVal, fHi = fVal
        if aggregation != .latest {
            let low = Float(lo), high = Float(hi)
            if low.isFinite { fLo = min(low, fVal) }
            if high.isFinite { fHi = max(high, fVal) }
        }
        let needsBounds = fLo < fVal || fHi > fVal
        if needsBounds && bounds.isEmpty {
            bounds.reserveCapacity(max(slots.capacity, min(capacity, 8)))
            for existing in slots { bounds.append(Bounds(low: existing.value, high: existing.value)) }
        }
        let seg16 = UInt16(truncatingIfNeeded: effectiveSegment)
        if slots.isEmpty { uniformSegment = seg16 }
        if segments.isEmpty && seg16 != uniformSegment {
            segments.reserveCapacity(max(slots.capacity, min(capacity, 8)))
            segments.append(contentsOf: repeatElement(uniformSegment, count: slots.count))
        }
        let reading = Reading(ticks: encodeTicks(point.timestamp), value: fVal)
        if index == slots.count {
            // Grow long windows gradually as they fill. Cap the last growth at the configured ring size.
            if index == slots.capacity {
                let initial = seconds <= 1 ? 16 : 8
                let size = min(capacity, max(initial, index * 2))
                slots.reserveCapacity(size)
                if needsBounds || !bounds.isEmpty { bounds.reserveCapacity(size) }
                if !segments.isEmpty { segments.reserveCapacity(size) }
            }
            slots.append(reading)
            if needsBounds || !bounds.isEmpty { bounds.append(Bounds(low: fLo, high: fHi)) }
            if !segments.isEmpty { segments.append(seg16) }
        } else {
            slots[index] = reading
            if !bounds.isEmpty { bounds[index] = Bounds(low: fLo, high: fHi) }
            if !segments.isEmpty {
                segments[index] = seg16
                // Once older pause segments rotate out of the full ring, collapse back to uniformSegment.
                if !sameBucket && index == 0 && slots.count == capacity {
                    var uniform = true
                    for s in segments where s != seg16 {
                        uniform = false
                        break
                    }
                    if uniform {
                        uniformSegment = seg16
                        segments = ContiguousArray()
                    }
                }
            }
        }
        if !sameBucket {
            if index == 0 && slots.count == capacity && !wasEmpty {
                headBucket = -Double.infinity
                headBucketCount = 0
            }
            lastBucket = bucket
            next = next + 1 == capacity ? 0 : next + 1
        }
    }

    func containsPoints(at now: Double) -> Bool {
        guard capacity > 0, !slots.isEmpty else { return false }
        return floor(now / seconds) - lastBucket < Double(capacity)
    }

    func pointIndices(at now: Double, since start: Double? = nil) -> Range<Int> {
        guard capacity > 0, !slots.isEmpty else { return 0..<0 }
        let earliest = max(start ?? -.infinity, (floor(now / seconds) - Double(capacity - 1)) * seconds)
        if timestamp(at: 0) >= earliest { return 0..<slots.count }
        return lowerBound(for: earliest, in: 0..<slots.count)..<slots.count
    }

    func timestamp(at pointIndex: Int) -> Double {
        decodeTimestamp(slots[slotIndex(for: pointIndex)])
    }

    func lowerBound(for boundary: Double, in indices: Range<Int>) -> Int {
        var low = indices.lowerBound, high = indices.upperBound
        while low < high {
            let mid = (low + high) / 2
            if timestamp(at: mid) < boundary { low = mid + 1 }
            else { high = mid }
        }
        return low
    }

    private func slotIndex(for pointIndex: Int) -> Int {
        let position = pointIndex + (slots.count == capacity ? next : 0)
        return position < capacity ? position : position - capacity
    }

    @inline(__always)
    private func point(at pointIndex: Int) -> MetricPoint {
        let index = slotIndex(for: pointIndex)
        let reading = slots[index]
        let ts = decodeTimestamp(reading)
        let val = Double(reading.value)
        let seg = Int(segments.isEmpty ? uniformSegment : segments[index])
        if bounds.isEmpty { return MetricPoint(timestamp: ts, value: val, segment: seg) }
        let b = bounds[index]
        return MetricPoint(timestamp: ts, value: val, min: Double(b.low), max: Double(b.high), segment: seg)
    }

    static let emptyLongTerm = MetricRing(capacity: 0, seconds: Double(HistoryWindows.longTermBucketSeconds))
    static let emptyExtended = MetricRing(capacity: 0, seconds: Double(HistoryWindows.extendedBucketSeconds))

    func firstSegment(in indices: Range<Int>) -> Int? {
        guard !indices.isEmpty else { return nil }
        let first = slotIndex(for: indices.lowerBound)
        return Int(segments.isEmpty ? uniformSegment : segments[first])
    }

    var lastSegment: Int? {
        guard !slots.isEmpty else { return nil }
        let last = next > 0 ? next - 1 : slots.count - 1
        return Int(segments.isEmpty ? uniformSegment : segments[last])
    }

    func bucketWeights(in indices: Range<Int>) -> (first: Int, last: Int) {
        guard !indices.isEmpty, aggregation != .latest else { return (1, 1) }
        let firstW = floor(timestamp(at: indices.lowerBound) / seconds) == headBucket ? max(1, headBucketCount) : 1
        let lastW = indices.upperBound == slots.count ? max(1, activeBucketCount) : 1
        return (firstW, lastW)
    }

    func persistenceLayout(in indices: Range<Int>, baseOverride: Int? = nil) -> (segmentBase: Int, segments: Bool, bounds: Bool) {
        let first = slotIndex(for: indices.lowerBound)
        let ownFirst = Int(segments.isEmpty ? uniformSegment : segments[first])
        let segmentBase = baseOverride ?? ownFirst
        let hasSegments: Bool
        if segments.isEmpty {
            hasSegments = ownFirst != segmentBase
        } else {
            hasSegments = indices.contains { Int(segments[slotIndex(for: $0)]) != segmentBase }
        }
        let hasBounds = !bounds.isEmpty && indices.contains {
            let index = slotIndex(for: $0)
            let value = slots[index].value
            return bounds[index].low != value || bounds[index].high != value
        }
        return (segmentBase, hasSegments, hasBounds)
    }

    @inline(__always)
    func forEachPoint(in indices: Range<Int>, _ visit: (MetricPoint) -> Void) {
        for index in indices { visit(point(at: index)) }
    }

    func points(at now: Double, since start: Double? = nil) -> [MetricPoint] {
        points(in: pointIndices(at: now, since: start))
    }

    func points(in indices: Range<Int>) -> [MetricPoint] {
        guard !indices.isEmpty else { return [] }
        return Array(unsafeUninitializedCapacity: indices.count) { buffer, initialized in
            for index in indices {
                buffer.initializeElement(at: initialized, to: point(at: index))
                initialized += 1
            }
        }
    }

    @inline(never)
    func appendPoints(in indices: Range<Int>, to result: inout [MetricPoint]) {
        forEachPoint(in: indices) { result.append($0) }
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
            ring.reserveExact(existing.count + older.count)
            ring.seed(from: older, before: existing.first, now: now, cutoff: cutoff)
            for point in existing { ring.append(point, averagingSince: cutoff) }
            if !existing.isEmpty {
                ring.activeBucketSum = activeBucketSum
                ring.activeBucketMin = activeBucketMin
                ring.activeBucketMax = activeBucketMax
                ring.activeBucketCount = activeBucketCount
                ring.activeBucketSegment = activeBucketSegment
                ring.lastSourceSegment = lastSourceSegment
                if older.isEmpty {
                    ring.headBucket = headBucket
                    ring.headBucketCount = headBucketCount
                }
            }
        }
        return ring
    }
}
