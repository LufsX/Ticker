import Darwin
import Foundation

extension MetricsStore {
    // MARK: - Compact Binary Persistence

    private static let fileMagic: [UInt8] = [0x54, 0x4B, 0x48, 0x53] // "TKHS"
    private static let fileVersion: UInt16 = 2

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
                samples.recent.reserveExact(recent.count)
                for p in recent { samples.recent.append(p) }
                let historySeed = long.isEmpty ? extended : long
                samples.history.reserveExact(medium.count + min(64, historySeed.count))
                samples.history.seed(from: historySeed, before: medium.first, now: monotonicNow)
                for p in medium { samples.history.append(p) }
                if longTermCapacity > 0 {
                    let longSource = long.isEmpty ? medium : long
                    samples.longTerm.reserveExact(longSource.count + min(32, extended.count))
                    if !extended.isEmpty {
                        samples.longTerm.seed(from: extended, before: long.first ?? medium.first, now: monotonicNow)
                    }
                    for p in longSource { samples.longTerm.append(p) }
                }
                if extendedCapacity > 0 {
                    if !extended.isEmpty {
                        samples.extended.reserveExact(extended.count)
                        for p in extended { samples.extended.append(p) }
                    } else {
                        let fallback = long.isEmpty ? medium : long
                        samples.extended.reserveExact(min(extendedCapacity, max(8, fallback.count / 12 + 1)))
                        for p in fallback { samples.extended.append(p) }
                    }
                }
                samples.lineSegment = max(recent.last?.segment ?? 0, medium.last?.segment ?? 0, long.last?.segment ?? 0, extended.last?.segment ?? 0) + 1
                restored[key] = samples
            }
            guard cursor == buf.count, !restored.isEmpty else { return false }
            series = restored
            cachedSortedKeys = nil
            timestamp = monotonicNow
            malloc_zone_pressure_relief(nil, 0)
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
