import Darwin
import Foundation

extension MetricsStore {
    // MARK: - Compact Binary Persistence

    private static let fileMagic: [UInt8] = [0x54, 0x4B, 0x48, 0x53] // "TKHS"
    private static let fileVersion: UInt16 = 3
    private static let persistenceTicksPerSecond = 64.0
    private static let invPersistenceTicksPerSecond = 1.0 / 64.0

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base + written, raw.count - written)
                if n > 0 { written += n }
                else if errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }

    private func buildRestoredSeries(
        key: String,
        recent: [MetricPoint],
        medium: [MetricPoint],
        long: [MetricPoint],
        extended: [MetricPoint],
        live: Series?,
        monotonicNow: Double
    ) -> Series {
        let samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
        let liveRecent = live?.recent.points(at: monotonicNow, since: clearedAt) ?? []
        let liveMedium = live?.history.points(at: monotonicNow, since: clearedAt) ?? []
        let liveLong = live?.longTerm.points(at: monotonicNow, since: clearedAt) ?? []
        let liveExt = live?.extended.points(at: monotonicNow, since: clearedAt) ?? []

        let recentCut = liveRecent.first?.timestamp ?? .infinity
        let mediumCut = liveMedium.first?.timestamp ?? .infinity
        let longCut = liveLong.first?.timestamp ?? .infinity
        let extCut = liveExt.first?.timestamp ?? .infinity

        samples.recent.reserveExact(recent.count + liveRecent.count)
        for p in recent where p.timestamp < recentCut { samples.recent.append(p) }

        let historySeed = long.isEmpty ? extended : long
        let historyBoundary = min(medium.first?.timestamp ?? .infinity, mediumCut)
        let historyStart = (floor(monotonicNow / 10) - Double(historyCapacity - 1)) * 10
        let seedHistoryCount = historyBoundary > historyStart + 10
            ? historySeed.lazy.filter { $0.timestamp >= historyStart && $0.timestamp < historyBoundary }.count
            : 0
        samples.history.reserveExact(medium.count + seedHistoryCount + liveMedium.count)
        let firstMediumPoint = medium.first ?? liveMedium.first
        samples.history.seed(from: historySeed, before: firstMediumPoint, now: monotonicNow)
        for p in medium where p.timestamp < mediumCut { samples.history.append(p) }

        if let coarse = samples.coarse {
            if longTermCapacity > 0 {
                let longSource = long.isEmpty ? medium : long
                coarse.longTerm.reserveExact(longSource.count + min(32, extended.count) + liveLong.count)
                if !extended.isEmpty {
                    coarse.longTerm.seed(from: extended, before: long.first ?? medium.first ?? liveLong.first, now: monotonicNow)
                }
                for p in longSource where p.timestamp < longCut { coarse.longTerm.append(p) }
            }
            if extendedCapacity > 0 {
                if !extended.isEmpty {
                    coarse.extended.reserveExact(extended.count + liveExt.count)
                    for (idx, p) in extended.enumerated() where p.timestamp < extCut {
                        let isLast = idx == extended.count - 1
                        let w: Int
                        if isLast {
                            let bucketStart = floor(p.timestamp / 3600) * 3600
                            w = max(1, Int(((p.timestamp - bucketStart) / 300).rounded(.up)))
                        } else {
                            w = 1
                        }
                        coarse.extended.append(p, weight: w)
                    }
                } else {
                    let fallback = long.isEmpty ? medium : long
                    coarse.extended.reserveExact(min(extendedCapacity, max(8, fallback.count / 12 + 1)) + liveExt.count)
                    for p in fallback where p.timestamp < extCut { coarse.extended.append(p) }
                }
            }
        }

        let diskMaxSeg = max(recent.last?.segment ?? 0, medium.last?.segment ?? 0, long.last?.segment ?? 0, extended.last?.segment ?? 0)
        let diskLastTime = max(recent.last?.timestamp ?? -.infinity, medium.last?.timestamp ?? -.infinity)
        let liveFirstTime = min(liveRecent.first?.timestamp ?? .infinity, liveMedium.first?.timestamp ?? .infinity)
        let liveBaseSeg = liveRecent.first?.segment ?? liveMedium.first?.segment ?? live?.lineSegment ?? 0
        let continuousWithDisk = diskLastTime.isFinite && liveFirstTime.isFinite
            && (liveFirstTime - diskLastTime) >= -15.0 && (liveFirstTime - diskLastTime) <= 65.0
        let segOffset = continuousWithDisk ? (diskMaxSeg - liveBaseSeg) : (diskMaxSeg + 1)
        if let live {
            for p in liveRecent {
                samples.recent.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: max(0, p.segment + segOffset)))
            }
            for p in liveMedium {
                samples.history.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: max(0, p.segment + segOffset)), averagingSince: clearedAt)
            }
            if let coarse = samples.coarse {
                if longTermCapacity > 0 {
                    for p in liveLong {
                        coarse.longTerm.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: max(0, p.segment + segOffset)), averagingSince: clearedAt)
                    }
                }
                if extendedCapacity > 0 {
                    for p in liveExt {
                        let bucketStart = floor(p.timestamp / 3600) * 3600
                        let liveSpanStart = max(bucketStart, liveFirstTime.isFinite ? liveFirstTime : bucketStart)
                        let w = max(1, Int(((p.timestamp - liveSpanStart) / 300).rounded(.up)))
                        coarse.extended.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: max(0, p.segment + segOffset)), averagingSince: clearedAt, weight: w)
                    }
                }
            }
            samples.lastFrame = live.lastFrame
            samples.lastSamplerSegment = live.lastSamplerSegment
            samples.lineSegment = max(0, live.lineSegment + segOffset)
        } else {
            samples.lineSegment = diskMaxSeg + 1
        }
        return samples
    }

    private func evictColdHistoryLocked() {
        for samples in series.values {
            samples.history = MetricRing(capacity: historyCapacity, seconds: 10, aggregation: samples.aggregation)
            if longTermCapacity > 0 || extendedCapacity > 0 {
                samples.coarse = CoarseTiers(agg: samples.aggregation, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
            } else {
                samples.coarse = nil
            }
        }
        diskHistoryDeferred = true
        invalidateKeyCaches()
    }

    func evictColdHistory() {
        lock.withLock {
            evictColdHistoryLocked()
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    // The sampler queue owns mutations. UI snapshots can read between series.
    @discardableResult
    func saveToDisk(monotonicNow: Double, evictCold: Bool = false) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let wallNow = Date().timeIntervalSince1970
        let (keys, deferred) = lock.withLock { (Array(series.keys), diskHistoryDeferred) }
        let url = Self.historyURL
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            NSLog("Ticker: failed to save history: %@", error.localizedDescription)
            return false
        }
        let tempPath = directory.appendingPathComponent("history.\(getpid()).\(UInt64.random(in: 0...UInt64.max)).tmp").path
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            NSLog("Ticker: failed to save history: open errno=%d", errno)
            return false
        }
        var closed = false
        var renamed = false
        defer {
            if !closed { Darwin.close(fd) }
            if !renamed { Darwin.unlink(tempPath) }
            malloc_zone_pressure_relief(nil, 0)
        }
        var header = Data(capacity: 20)
        header.append(contentsOf: Self.fileMagic)
        appendU16(Self.fileVersion, to: &header)
        appendU16(0, to: &header)
        appendU64(wallNow.bitPattern, to: &header)
        appendU32(0, to: &header)
        guard Self.writeAll(fd, header) else {
            NSLog("Ticker: failed to save history: write errno=%d", errno)
            return false
        }
        var count: UInt32 = 0
        var writeBuf = Data(capacity: 65_536)
        let timeDelta = wallNow - monotonicNow

        func flushWriteBuf() -> Bool {
            guard !writeBuf.isEmpty else { return true }
            let ok = Self.writeAll(fd, writeBuf)
            writeBuf.removeAll(keepingCapacity: true)
            if !ok { NSLog("Ticker: failed to save history: write errno=%d", errno) }
            return ok
        }

        func writeSeries(_ key: String, _ r0: MetricRing, _ r1: MetricRing, _ r2: MetricRing, _ r3: MetricRing) -> Bool {
            guard let length = UInt16(exactly: key.utf8.count), length > 0 else { return true }
            guard r0.containsPoints(at: monotonicNow) || r1.containsPoints(at: monotonicNow)
                || r2.containsPoints(at: monotonicNow) || r3.containsPoints(at: monotonicNow) else { return true }
            let i0 = r0.pointIndices(at: monotonicNow, since: clearedAt)
            let i1 = r1.pointIndices(at: monotonicNow, since: clearedAt)
            let i2 = r2.pointIndices(at: monotonicNow, since: clearedAt)
            let i3 = r3.pointIndices(at: monotonicNow, since: clearedAt)
            guard !i0.isEmpty || !i1.isEmpty || !i2.isEmpty || !i3.isEmpty else { return true }
            appendU16(length, to: &writeBuf)
            writeBuf.append(contentsOf: key.utf8)
            let s0 = r0.firstSegment(in: i0), s1 = r1.firstSegment(in: i1)
            let fineBase = s0.flatMap { a in s1.map { min(a, $0) } ?? a } ?? s1
            let s2 = r2.firstSegment(in: i2), s3 = r3.firstSegment(in: i3)
            let coarseBase = s2.flatMap { a in s3.map { min(a, $0) } ?? a } ?? s3
            encodeTier(r0, indices: i0, baseOverride: fineBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r1, indices: i1, baseOverride: fineBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r2, indices: i2, baseOverride: coarseBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r3, indices: i3, baseOverride: coarseBase, timeDelta: timeDelta, to: &writeBuf)
            count += 1
            if writeBuf.count >= 65_536 {
                return flushWriteBuf()
            }
            return true
        }

        var writtenKeys = Set<String>()
        if deferred, let existingData = try? Data(contentsOf: url, options: .mappedIfSafe), existingData.count >= 20 {
            let mergeOK: Bool = existingData.withUnsafeBytes { buf in
                var cursor = 4
                guard buf.prefix(4).elementsEqual(Self.fileMagic),
                      let version = readU16(from: buf, at: &cursor), version >= 1 && version <= Self.fileVersion,
                      let _ = readU16(from: buf, at: &cursor),
                      let saved = readU64(from: buf, at: &cursor), Double(bitPattern: saved).isFinite,
                      let diskCount = readU32(from: buf, at: &cursor), diskCount <= 2048 else { return true }
                let maxLongAge = Double(min(longestWindow, HistoryWindows.longMaximum))
                let maxLongCap = HistoryWindows.longMaximum / HistoryWindows.longTermBucketSeconds + 1
                let maxExtCap = HistoryWindows.maximum / HistoryWindows.extendedBucketSeconds + 1
                for _ in 0..<diskCount {
                    guard let length = readU16(from: buf, at: &cursor), length > 0,
                          cursor + Int(length) <= buf.count,
                          let key = String(bytes: buf[cursor..<cursor + Int(length)], encoding: .utf8) else { return true }
                    cursor += Int(length)
                    guard let recent = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: 60, capacity: 60, version: version),
                          let medium = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(historyCapacity * 10), capacity: HistoryWindows.mediumMaximum / 10 + 1, version: version),
                          let long = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: maxLongAge, capacity: maxLongCap, version: version)
                    else { return true }
                    let extended: [MetricPoint]
                    if version >= 2 {
                        guard let ext = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(longestWindow), capacity: maxExtCap, version: version)
                        else { return true }
                        extended = ext
                    } else {
                        extended = []
                    }
                    let live = lock.withLock { series[key] }
                    writtenKeys.insert(key)
                    if Self.isStaticMetadataKey(key) { continue }
                    let merged = buildRestoredSeries(
                        key: key, recent: recent, medium: medium, long: long, extended: extended,
                        live: live, monotonicNow: monotonicNow
                    )
                    if !writeSeries(key, merged.recent, merged.history, merged.longTerm, merged.extended) {
                        return false
                    }
                }
                return true
            }
            if !mergeOK { return false }
        }

        for key in keys where !writtenKeys.contains(key) {
            guard let pair = lock.withLock({ series[key].map { ($0.recent, $0.history, $0.longTerm, $0.extended) } }) else { continue }
            if !writeSeries(key, pair.0, pair.1, pair.2, pair.3) { return false }
        }
        guard flushWriteBuf() else { return false }
        var countLE = count.littleEndian
        let seekOK = Darwin.lseek(fd, off_t(header.count - 4), SEEK_SET) == off_t(header.count - 4)
        let patchOK = seekOK && withUnsafeBytes(of: &countLE) { raw in
            Darwin.write(fd, raw.baseAddress, 4) == 4
        }
        let closeOK = Darwin.close(fd) == 0
        closed = true
        guard patchOK && closeOK else {
            NSLog("Ticker: failed to save history: finalize errno=%d", errno)
            return false
        }
        if count == 0 && Darwin.access(url.path, F_OK) != 0 { return true }
        guard Darwin.rename(tempPath, url.path) == 0 else {
            NSLog("Ticker: failed to save history: rename errno=%d", errno)
            return false
        }
        renamed = true
        if evictCold {
            lock.withLock { evictColdHistoryLocked() }
        }
        return true
    }

    @discardableResult
    func hydrateFromDisk(monotonicNow: Double) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let (shouldLoad, snapLongest, snapHistCap) = lock.withLock {
            (diskHistoryDeferred, longestWindow, historyCapacity)
        }
        guard shouldLoad else { return true }

        let url = Self.historyURL
        let wallNow = Date().timeIntervalSince1970
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 20 else {
            lock.withLock { diskHistoryDeferred = false }
            return false
        }

        struct DecodedSeries {
            let key: String
            let recent: [MetricPoint]
            let medium: [MetricPoint]
            let long: [MetricPoint]
            let extended: [MetricPoint]
        }

        // Decode binary file outside store.lock so sampling and snapshots never block during I/O & parsing.
        let decoded: [DecodedSeries]? = data.withUnsafeBytes { buf in
            var cursor = 4
            guard buf.prefix(4).elementsEqual(Self.fileMagic),
                  let version = readU16(from: buf, at: &cursor), version >= 1 && version <= Self.fileVersion,
                  let _ = readU16(from: buf, at: &cursor),
                  let saved = readU64(from: buf, at: &cursor), Double(bitPattern: saved).isFinite,
                  let count = readU32(from: buf, at: &cursor), count <= 2048 else { return nil }
            let maxLongAge = Double(min(snapLongest, HistoryWindows.longMaximum))
            let maxLongCap = HistoryWindows.longMaximum / HistoryWindows.longTermBucketSeconds + 1
            let maxExtCap = HistoryWindows.maximum / HistoryWindows.extendedBucketSeconds + 1
            var items: [DecodedSeries] = []
            items.reserveCapacity(Int(count))
            var seen = Set<String>(minimumCapacity: Int(count))
            for _ in 0..<count {
                guard let length = readU16(from: buf, at: &cursor), length > 0,
                      cursor + Int(length) <= buf.count,
                      let key = String(bytes: buf[cursor..<cursor + Int(length)], encoding: .utf8),
                      seen.insert(key).inserted else { return nil }
                cursor += Int(length)
                guard let recent = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: 60, capacity: 60, version: version),
                      let medium = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(snapHistCap * 10), capacity: HistoryWindows.mediumMaximum / 10 + 1, version: version),
                      let long = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: maxLongAge, capacity: maxLongCap, version: version)
                else { return nil }
                let extended: [MetricPoint]
                if version >= 2 {
                    guard let ext = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: Double(snapLongest), capacity: maxExtCap, version: version)
                    else { return nil }
                    extended = ext
                } else {
                    extended = []
                }
                items.append(DecodedSeries(key: key, recent: recent, medium: medium, long: long, extended: extended))
            }
            guard cursor == buf.count else { return nil }
            return items
        }

        let ok: Bool = lock.withLock {
            guard diskHistoryDeferred else { return true }
            diskHistoryDeferred = false
            guard let decoded else { return false }
            var restored: [String: Series] = [:]
            restored.reserveCapacity(max(decoded.count, series.count))
            for item in decoded {
                if Self.isStaticMetadataKey(item.key) { continue }
                let live = series[item.key]
                guard live != nil || !item.recent.isEmpty || !item.medium.isEmpty || !item.long.isEmpty || !item.extended.isEmpty else { continue }
                restored[item.key] = buildRestoredSeries(
                    key: item.key, recent: item.recent, medium: item.medium, long: item.long, extended: item.extended,
                    live: live, monotonicNow: monotonicNow
                )
            }
            for (key, live) in series where restored[key] == nil {
                restored[key] = live
            }
            if !restored.isEmpty {
                series = restored
                invalidateKeyCaches()
                if !timestamp.isFinite { timestamp = monotonicNow }
            }
            return true
        }
        if ok { malloc_zone_pressure_relief(nil, 0) }
        return ok
    }

    @discardableResult
    func loadFromDisk(monotonicNow: Double) -> Bool {
        lock.withLock {
            if series.isEmpty { diskHistoryDeferred = true }
        }
        return hydrateFromDisk(monotonicNow: monotonicNow)
    }

    // Save, clear and record are ordered by the sampler queue.
    func clearDiskHistory(at now: Double) throws {
        do { try FileManager.default.removeItem(at: Self.historyURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        lock.withLock {
            clearedAt = now
            diskHistoryDeferred = false
            invalidateKeyCaches()
        }
    }

    static func diskHistorySizeBytes() -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: historyURL.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private func encodeTier(_ ring: MetricRing, indices: Range<Int>, baseOverride: Int?, timeDelta: Double, to data: inout Data) {
        appendU32(UInt32(indices.count), to: &data)
        guard !indices.isEmpty else { return }
        let (segmentBase, hasSegments, hasBounds) = ring.persistenceLayout(in: indices, baseOverride: baseOverride)
        let flags: UInt8 = (hasSegments ? 1 : 0) | (hasBounds ? 2 : 0)
        data.append(flags)

        // Format v3: 8-byte baseWallTime once per tier, then 8-byte (Int32 1/64s tick offset + Float32 value)
        // and optional 8-byte (Float32 low, Float32 high) bounds — matching MetricRing precision at ~50% disk size.
        let baseWall = ring.timestamp(at: indices.lowerBound) + timeDelta
        appendU64(baseWall.bitPattern, to: &data)

        let pairBytes = indices.count * 8
        let segBytes = hasSegments ? indices.count * 4 : 0
        let boundBytes = hasBounds ? indices.count * 8 : 0
        let baseOffset = data.count
        data.count += pairBytes + segBytes + boundBytes
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = baseOffset
            var segOffset = baseOffset + pairBytes
            var boundOffset = segOffset + segBytes
            ring.forEachPoint(in: indices) { p in
                let wall = p.timestamp + timeDelta
                let deltaTicks = Int32(clamping: Int64(((wall - baseWall) * Self.persistenceTicksPerSecond).rounded()))
                var tickBits = deltaTicks.littleEndian
                var valBits = Float(p.value).bitPattern.littleEndian
                memcpy(base + offset, &tickBits, 4)
                memcpy(base + offset + 4, &valBits, 4)
                offset += 8
                if hasSegments {
                    var segBits = Int32(clamping: p.segment - segmentBase).littleEndian
                    memcpy(base + segOffset, &segBits, 4)
                    segOffset += 4
                }
                if hasBounds {
                    var loBits = Float(p.min).bitPattern.littleEndian
                    var hiBits = Float(p.max).bitPattern.littleEndian
                    memcpy(base + boundOffset, &loBits, 4)
                    memcpy(base + boundOffset + 4, &hiBits, 4)
                    boundOffset += 8
                }
            }
        }
    }

    private func decodeTier(from buf: UnsafeRawBufferPointer, at cursor: inout Int,
                            wallNow: Double, monotonicNow: Double, maxAge: Double, capacity: Int,
                            version: UInt16) -> [MetricPoint]? {
        guard let countRaw = readU32(from: buf, at: &cursor), countRaw <= capacity else { return nil }
        let count = Int(countRaw)
        guard count > 0 else { return [] }
        guard cursor < buf.count else { return nil }
        let allowBounds = version >= 2
        let flags = buf[cursor]
        guard flags <= (allowBounds ? 3 : 1) else { return nil }
        let hasSegments = (flags & 1) != 0
        let hasBounds = allowBounds && (flags & 2) != 0
        cursor += 1

        let isV3 = version >= 3
        var baseWall = 0.0
        if isV3 {
            guard let baseBits = readU64(from: buf, at: &cursor) else { return nil }
            baseWall = Double(bitPattern: baseBits)
            guard baseWall.isFinite else { return nil }
        }

        let pairStride = isV3 ? 8 : 16
        let boundStride = isV3 ? 8 : 16
        let pairBytes = count * pairStride
        let segBytes = hasSegments ? count * 4 : 0
        let boundBytes = hasBounds ? count * boundStride : 0
        guard cursor + pairBytes + segBytes + boundBytes <= buf.count else { return nil }

        let pairBase = cursor
        let segBase = cursor + pairBytes
        let boundBase = segBase + segBytes
        cursor += pairBytes + segBytes + boundBytes

        guard maxAge.isFinite else { return [] }
        var result: [MetricPoint] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let pOff = pairBase + i * pairStride
            let wallTime: Double
            let value: Double
            if isV3 {
                let ticks = Int32(littleEndian: buf.loadUnaligned(fromByteOffset: pOff, as: Int32.self))
                let vBits = UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: pOff + 4, as: UInt32.self))
                wallTime = baseWall + Double(ticks) * Self.invPersistenceTicksPerSecond
                value = Double(Float(bitPattern: vBits))
            } else {
                let tBits = UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: pOff, as: UInt64.self))
                let vBits = UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: pOff + 8, as: UInt64.self))
                wallTime = Double(bitPattern: tBits)
                value = Double(bitPattern: vBits)
            }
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
                let bOff = boundBase + i * boundStride
                let rawLo: Double
                let rawHi: Double
                if isV3 {
                    rawLo = Double(Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: bOff, as: UInt32.self))))
                    rawHi = Double(Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: bOff + 4, as: UInt32.self))))
                } else {
                    rawLo = Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: bOff, as: UInt64.self)))
                    rawHi = Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: bOff + 8, as: UInt64.self)))
                }
                if rawLo.isFinite, rawHi.isFinite {
                    lo = Swift.min(rawLo, value)
                    hi = Swift.max(rawHi, value)
                }
            }
            result.append(MetricPoint(timestamp: time, value: value, min: lo, max: hi, segment: seg))
        }
        return result
    }

    private func appendU16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU64(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func readU16(from buf: UnsafeRawBufferPointer, at cursor: inout Int) -> UInt16? {
        guard cursor + 2 <= buf.count else { return nil }
        let raw = buf.loadUnaligned(fromByteOffset: cursor, as: UInt16.self)
        cursor += 2
        return UInt16(littleEndian: raw)
    }

    private func readU32(from buf: UnsafeRawBufferPointer, at cursor: inout Int) -> UInt32? {
        guard cursor + 4 <= buf.count else { return nil }
        let raw = buf.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
        cursor += 4
        return UInt32(littleEndian: raw)
    }

    private func readU64(from buf: UnsafeRawBufferPointer, at cursor: inout Int) -> UInt64? {
        guard cursor + 8 <= buf.count else { return nil }
        let raw = buf.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
        cursor += 8
        return UInt64(littleEndian: raw)
    }
}
