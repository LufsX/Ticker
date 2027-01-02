import Darwin
import Foundation

extension MetricsStore {
    // MARK: - Compact Binary Persistence

    private static let fileMagic: [UInt8] = [0x54, 0x4B, 0x48, 0x53] // "TKHS"
    private static let fileVersion: UInt16 = 4
    private static let walMagic: [UInt8] = [0x54, 0x4B, 0x57, 0x4C] // "TKWL"
    private static let walFrameMagic: [UInt8] = [0x54, 0x4B, 0x46, 0x52] // "TKFR"
    private static let walVersion: UInt16 = 2
    private static let walHeaderBytes = 8
    private static let walFrameHeaderBytes = 16
    private static let walCompactionThreshold: Int64 = 128 * 1024
    private static let persistenceTicksPerSecond = 64.0
    private static let invPersistenceTicksPerSecond = 1.0 / 64.0

    private struct TierData {
        var points: [MetricPoint] = []
        var firstWeight: Int = 1
        var lastWeight: Int = 1
        var hasExplicitWeights: Bool = false
        var isEmpty: Bool { points.isEmpty }
        var count: Int { points.count }
        var first: MetricPoint? { points.first }
        var last: MetricPoint? { points.last }
    }

    private struct TierPoints {
        var r = TierData(), m = TierData(), l = TierData(), e = TierData()
        var isEmpty: Bool { r.isEmpty && m.isEmpty && l.isEmpty && e.isEmpty }
        subscript(tier: Int) -> TierData {
            get { tier == 0 ? r : (tier == 1 ? m : (tier == 2 ? l : e)) }
            set {
                if tier == 0 { r = newValue } else if tier == 1 { m = newValue }
                else if tier == 2 { l = newValue } else { e = newValue }
            }
        }
    }

    private static func readHeaderEpoch(at url: URL, magic: [UInt8], maxVersion: UInt16) -> UInt16? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var hdr = [UInt8](repeating: 0, count: 8)
        let n = hdr.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 8) }
        guard n == 8, hdr.prefix(4).elementsEqual(magic) else { return nil }
        let ver = UInt16(hdr[4]) | (UInt16(hdr[5]) << 8)
        guard ver >= 1 && ver <= maxVersion else { return nil }
        return UInt16(hdr[6]) | (UInt16(hdr[7]) << 8)
    }

    private static func fileSizeBytes(at path: String) -> Int64? {
        var st = stat()
        return stat(path, &st) == 0 ? Int64(st.st_size) : nil
    }

    private static func fnv1a32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for b in bytes { h = (h ^ UInt32(b)) &* 0x01000193 }
        return h
    }

    private static func minSeg(_ a: Int?, _ b: Int?) -> Int? {
        a.flatMap { x in b.map { min(x, $0) } ?? x } ?? b
    }

    private static func tierBounds(_ tier: Int, snapLongest: Int, snapHistCap: Int) -> (Double, Int) {
        switch tier {
        case 0: return (60, 60)
        case 1: return (Double(snapHistCap * 10), HistoryWindows.mediumMaximum / 10 + 1)
        case 2: return (Double(min(snapLongest, HistoryWindows.longMaximum)), HistoryWindows.longMaximum / HistoryWindows.longTermBucketSeconds + 1)
        default: return (Double(snapLongest), HistoryWindows.maximum / HistoryWindows.extendedBucketSeconds + 1)
        }
    }

    private enum ReadState {
        case missing, complete, truncatedTail, corrupt, ioFailure

        var canMerge: Bool { self == .complete || self == .missing || self == .truncatedTail }
    }

    // Check the directory entry on a failed read. Permission errors and dangling
    // symlinks must never authorize replacing a history file as a first save.
    private static func failedRead(at url: URL) -> ReadState {
        var info = stat()
        return lstat(url.path, &info) == -1 && errno == ENOENT ? .missing : .ioFailure
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base + written, raw.count - written)
                if n > 0 { written += n }
                else if n == 0 { errno = EIO; return false }
                else if errno != EINTR { return false }
            }
            return true
        }
    }

    @inline(never)
    private static func walkWAL(at url: URL, expectedEpoch: UInt16? = nil, body: (UnsafeRawBufferPointer, UInt32, UInt16) -> Bool) -> (state: ReadState, staleEpoch: Bool) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return (failedRead(at: url), false) }
        guard data.count >= walHeaderBytes else { return (.corrupt, false) }
        return data.withUnsafeBytes { buf in
            guard buf.prefix(4).elementsEqual(walMagic) else { return (.corrupt, false) }
            let ver = UInt16(littleEndian: buf.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
            guard ver >= 1 && ver <= walVersion else { return (.corrupt, false) }
            let walEpoch = UInt16(littleEndian: buf.loadUnaligned(fromByteOffset: 6, as: UInt16.self))
            if let expectedEpoch, expectedEpoch != 0, walEpoch != 0, walEpoch != expectedEpoch {
                return (.complete, true)
            }
            var cursor = walHeaderBytes
            while cursor < buf.count {
                let remaining = buf.count - cursor
                if remaining < walFrameHeaderBytes {
                    let prefixLen = min(walFrameMagic.count, remaining)
                    let matchesPrefix = buf[cursor..<(cursor + prefixLen)].elementsEqual(walFrameMagic.prefix(prefixLen))
                    return (matchesPrefix ? .truncatedTail : .corrupt, false)
                }
                guard buf[cursor..<(cursor + 4)].elementsEqual(walFrameMagic) else { return (.corrupt, false) }
                let length = UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))
                let checksum = UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: cursor + 8, as: UInt32.self))
                let count = UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: cursor + 12, as: UInt32.self))
                guard length <= 8 * 1024 * 1024, count <= 16_384 else { return (.corrupt, false) }
                let start = cursor + walFrameHeaderBytes, end = start + Int(length)
                if end > buf.count { return (.truncatedTail, false) }
                let payload = UnsafeRawBufferPointer(rebasing: buf[start..<end])
                guard fnv1a32(payload) == checksum else { return (.corrupt, false) }
                cursor = end
                if !body(payload, count, ver) { return (.corrupt, false) }
            }
            return (.complete, false)
        }
    }

    @inline(never)
    private static func points(in pts: [MetricPoint], after start: Double, before end: Double) -> ArraySlice<MetricPoint> {
        func upperBound(_ t: Double, from i: Int) -> Int {
            var lo = i, hi = pts.count
            while lo < hi { let m = (lo + hi) >> 1; if pts[m].timestamp <= t { lo = m + 1 } else { hi = m } }
            return lo
        }
        func lowerBound(_ t: Double, from i: Int) -> Int {
            var lo = i, hi = pts.count
            while lo < hi { let m = (lo + hi) >> 1; if pts[m].timestamp < t { lo = m + 1 } else { hi = m } }
            return lo
        }
        let first = start.isFinite ? upperBound(start, from: 0) : 0
        let last = end.isFinite ? lowerBound(end, from: first) : pts.count
        return pts[first..<last]
    }

    private static func extendedWeight(_ ts: Double, spanStart: Double) -> Int {
        let b = floor(ts / 3600) * 3600
        let eff = max(b, spanStart.isFinite ? spanStart : b)
        return max(1, Int(((ts - eff) / 300).rounded(.up)))
    }

    private static func segmentOffset(hasPrev: Bool, prevTime: Double, prevMaxSeg: Int, firstTime: Double, baseSeg: Int, resetOnEmpty: Bool) -> Int {
        guard hasPrev else { return resetOnEmpty ? -baseSeg : 0 }
        let continuous = prevTime.isFinite && firstTime.isFinite && (firstTime - prevTime) >= -15.0 && (firstTime - prevTime) <= 65.0
        return continuous ? (prevMaxSeg - baseSeg) : (prevMaxSeg + 1 - baseSeg)
    }

    @inline(never)
    private static func appendPoints(
        _ pts: ArraySlice<MetricPoint>,
        totalCount: Int,
        firstWeight: Int = 1,
        lastWeight: Int = 1,
        hasExplicitWeights: Bool = true,
        to ring: inout MetricRing,
        segOffset: Int,
        averagingSince cutoff: Double = -.infinity,
        spanStart: Double? = nil,
        maxSeg: inout Int,
        lastTime: inout Double
    ) {
        let lastIdx = totalCount - 1
        for i in pts.indices {
            let p = pts[i]
            let seg = max(0, p.segment + segOffset)
            let w: Int
            if hasExplicitWeights {
                if i == 0 && i == lastIdx { w = max(firstWeight, lastWeight) }
                else if i == 0 { w = firstWeight }
                else if i == lastIdx { w = lastWeight }
                else { w = 1 }
            } else if let spanStart {
                w = extendedWeight(p.timestamp, spanStart: spanStart)
            } else {
                w = 1
            }
            ring.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: seg),
                        averagingSince: cutoff, weight: w)
            lastTime = p.timestamp
            if seg > maxSeg { maxSeg = seg }
        }
    }

    @inline(never)
    private func buildRestoredSeries(key: String, disk: TierPoints, walBatches: [TierPoints] = [], live: Series?, monotonicNow: Double) -> Series {
        let samples = Series(key: key, historyCapacity: historyCapacity, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity)
        let liveRIdx = live?.recent.pointIndices(at: monotonicNow, since: clearedAt) ?? 0..<0
        let liveMIdx = live?.history.pointIndices(at: monotonicNow, since: clearedAt) ?? 0..<0
        let liveLIdx = live?.longTerm.pointIndices(at: monotonicNow, since: clearedAt) ?? 0..<0
        let liveEIdx = live?.extended.pointIndices(at: monotonicNow, since: clearedAt) ?? 0..<0
        let liveR = live?.recent.points(in: liveRIdx) ?? []
        let liveM = live?.history.points(in: liveMIdx) ?? []
        let liveL = live?.longTerm.points(in: liveLIdx) ?? []
        let liveE = live?.extended.points(in: liveEIdx) ?? []
        let liveMW: (first: Int, last: Int) = live?.history.bucketWeights(in: liveMIdx) ?? (1, 1)
        let liveLW: (first: Int, last: Int) = live?.longTerm.bucketWeights(in: liveLIdx) ?? (1, 1)
        let liveEW: (first: Int, last: Int) = live?.extended.bucketWeights(in: liveEIdx) ?? (1, 1)
        let rCut = liveR.first?.timestamp ?? .infinity, mCut = liveM.first?.timestamp ?? .infinity
        let lCut = liveL.first?.timestamp ?? .infinity, eCut = liveE.first?.timestamp ?? .infinity

        var walM = 0, walL = 0, walE = 0
        var walFirstM: MetricPoint?, walFirstL: MetricPoint?
        for b in walBatches {
            walM += b.m.count; walL += b.l.count; walE += b.e.count
            if walFirstM == nil { walFirstM = b.m.first }
            if walFirstL == nil { walFirstL = b.l.first }
        }

        // Seed fine 10s history from coarse disk data only when older than the earliest fine point,
        // normalizing coarse segment numbers into the fine coordinate space so coarse IDs never leak.
        let historySeed = disk.l.isEmpty ? disk.e.points : disk.l.points
        let historyBoundary = min(disk.m.first?.timestamp ?? .infinity, walFirstM?.timestamp ?? .infinity, mCut)
        let historyStart = (floor(monotonicNow / 10) - Double(historyCapacity - 1)) * 10
        var seedPoints: [MetricPoint] = []
        if historyBoundary > historyStart + 10 {
            for p in historySeed where p.timestamp >= historyStart && p.timestamp < historyBoundary {
                seedPoints.append(p)
            }
        }

        var hasPrevFine = false
        var prevMaxFineSeg = 0
        var prevLastFineTime = -Double.infinity
        var prevLastM = -Double.infinity, prevLastL = -Double.infinity, prevLastE = -Double.infinity

        samples.history.reserveExact(disk.m.count + walM + seedPoints.count + liveM.count)
        if let firstSeed = seedPoints.first {
            let seedBase = firstSeed.segment
            for p in seedPoints {
                let seg = max(0, p.segment - seedBase)
                samples.history.append(MetricPoint(timestamp: p.timestamp, value: p.value, min: p.min, max: p.max, segment: seg))
                hasPrevFine = true
                if seg > prevMaxFineSeg { prevMaxFineSeg = seg }
                prevLastFineTime = p.timestamp
                prevLastM = p.timestamp
            }
        }

        let diskRSlice = Self.points(in: disk.r.points, after: -.infinity, before: rCut)
        let diskMSlice = Self.points(in: disk.m.points, after: -.infinity, before: mCut)
        let diskFineShift: Int
        if hasPrevFine {
            let firstFine = diskMSlice.first ?? diskRSlice.first
            if let firstFine {
                diskFineShift = Self.segmentOffset(hasPrev: true, prevTime: prevLastFineTime, prevMaxSeg: prevMaxFineSeg, firstTime: firstFine.timestamp, baseSeg: firstFine.segment, resetOnEmpty: false)
            } else {
                diskFineShift = 0
            }
        } else {
            diskFineShift = 0
        }

        samples.recent.reserveExact(diskRSlice.count + liveR.count)
        if !diskRSlice.isEmpty {
            var rMax = prevMaxFineSeg, rLast = prevLastFineTime
            Self.appendPoints(diskRSlice, totalCount: disk.r.count, to: &samples.recent, segOffset: diskFineShift, maxSeg: &rMax, lastTime: &rLast)
            hasPrevFine = true
            if rMax > prevMaxFineSeg { prevMaxFineSeg = rMax }
            if rLast > prevLastFineTime { prevLastFineTime = rLast }
        }
        if !diskMSlice.isEmpty {
            var mMax = prevMaxFineSeg
            Self.appendPoints(diskMSlice, totalCount: disk.m.count, firstWeight: disk.m.firstWeight, lastWeight: disk.m.lastWeight, hasExplicitWeights: disk.m.hasExplicitWeights, to: &samples.history, segOffset: diskFineShift, maxSeg: &mMax, lastTime: &prevLastM)
            hasPrevFine = true
            if mMax > prevMaxFineSeg { prevMaxFineSeg = mMax }
            if prevLastM > prevLastFineTime { prevLastFineTime = prevLastM }
        }

        if let coarse = samples.coarse {
            if longTermCapacity > 0 {
                let longSrc = disk.l.isEmpty ? disk.m : disk.l
                let longSlice = Self.points(in: longSrc.points, after: -.infinity, before: lCut)
                coarse.longTerm.reserveExact(longSlice.count + walL + min(32, disk.e.count) + liveL.count)
                if !disk.e.isEmpty {
                    coarse.longTerm.seed(from: disk.e.points, before: disk.l.first ?? disk.m.first ?? walFirstL ?? walFirstM ?? liveL.first, now: monotonicNow)
                }
                var igS = 0
                Self.appendPoints(longSlice, totalCount: longSrc.count, firstWeight: longSrc.firstWeight, lastWeight: longSrc.lastWeight, hasExplicitWeights: longSrc.hasExplicitWeights, to: &coarse.longTerm, segOffset: 0, maxSeg: &igS, lastTime: &prevLastL)
            }
            if extendedCapacity > 0 {
                if !disk.e.isEmpty {
                    let extSlice = Self.points(in: disk.e.points, after: -.infinity, before: eCut)
                    coarse.extended.reserveExact(extSlice.count + walE + liveE.count)
                    var igS = 0
                    if disk.e.hasExplicitWeights {
                        Self.appendPoints(extSlice, totalCount: disk.e.count, firstWeight: disk.e.firstWeight, lastWeight: disk.e.lastWeight, hasExplicitWeights: true, to: &coarse.extended, segOffset: 0, maxSeg: &igS, lastTime: &prevLastE)
                    } else {
                        for (idx, p) in extSlice.enumerated() {
                            let w = (extSlice.startIndex + idx) == disk.e.count - 1 ? Self.extendedWeight(p.timestamp, spanStart: -.infinity) : 1
                            coarse.extended.append(p, weight: w)
                            prevLastE = p.timestamp
                        }
                    }
                } else {
                    let fb = disk.l.isEmpty ? disk.m : disk.l
                    let fbSlice = Self.points(in: fb.points, after: -.infinity, before: eCut)
                    coarse.extended.reserveExact(min(extendedCapacity, max(8, fbSlice.count / 12 + 1)) + walE + liveE.count)
                    var igS = 0
                    Self.appendPoints(fbSlice, totalCount: fb.count, firstWeight: fb.firstWeight, lastWeight: fb.lastWeight, hasExplicitWeights: fb.hasExplicitWeights, to: &coarse.extended, segOffset: 0, maxSeg: &igS, lastTime: &prevLastE)
                }
            }
        }

        for batch in walBatches {
            let bm = Self.points(in: batch.m.points, after: prevLastM, before: mCut)
            let bl = Self.points(in: batch.l.points, after: prevLastL, before: lCut)
            let be = Self.points(in: batch.e.points, after: prevLastE, before: eCut)
            guard !bm.isEmpty || !bl.isEmpty || !be.isEmpty else { continue }
            let off: Int
            if let firstM = bm.first {
                if !hasPrevFine {
                    off = -firstM.segment
                } else if firstM.segment > 0 {
                    // WAL encoded a positive delta relative to evictedFineSegment; preserve the pause.
                    off = prevMaxFineSeg
                } else {
                    off = Self.segmentOffset(hasPrev: true, prevTime: prevLastFineTime, prevMaxSeg: prevMaxFineSeg, firstTime: firstM.timestamp, baseSeg: 0, resetOnEmpty: true)
                }
            } else {
                off = 0
            }
            var bMax = prevMaxFineSeg
            var coarseMax = prevMaxFineSeg
            Self.appendPoints(bm, totalCount: batch.m.count, firstWeight: batch.m.firstWeight, lastWeight: batch.m.lastWeight, hasExplicitWeights: batch.m.hasExplicitWeights, to: &samples.history, segOffset: off, averagingSince: clearedAt, maxSeg: &bMax, lastTime: &prevLastM)
            if let coarse = samples.coarse {
                if longTermCapacity > 0 {
                    Self.appendPoints(bl, totalCount: batch.l.count, firstWeight: batch.l.firstWeight, lastWeight: batch.l.lastWeight, hasExplicitWeights: batch.l.hasExplicitWeights, to: &coarse.longTerm, segOffset: off, averagingSince: clearedAt, maxSeg: &coarseMax, lastTime: &prevLastL)
                }
                if extendedCapacity > 0 {
                    let spanStart = min(bm.first?.timestamp ?? .infinity, bl.first?.timestamp ?? .infinity, be.first?.timestamp ?? .infinity)
                    Self.appendPoints(be, totalCount: batch.e.count, firstWeight: batch.e.firstWeight, lastWeight: batch.e.lastWeight, hasExplicitWeights: batch.e.hasExplicitWeights, to: &coarse.extended, segOffset: off, averagingSince: clearedAt, spanStart: spanStart, maxSeg: &coarseMax, lastTime: &prevLastE)
                }
            }
            if !bm.isEmpty {
                hasPrevFine = true
                prevMaxFineSeg = bMax
                if let t = bm.last?.timestamp, t > prevLastFineTime { prevLastFineTime = t }
            }
        }

        let liveSpanStart = min(liveR.first?.timestamp ?? .infinity, liveM.first?.timestamp ?? .infinity)
        let off: Int
        if !hasPrevFine {
            off = 0
        } else if let evictedSeg = live?.evictedFineSegment {
            // Same process session after eviction: align live's coordinate space directly to prevMaxFineSeg
            // so real post-eviction pauses (< 65s) remain intact while continuous ticks join seamlessly.
            off = prevMaxFineSeg - evictedSeg
        } else {
            let liveContinuityTime: Double
            let liveBase: Int
            if let firstM = liveM.first {
                liveContinuityTime = firstM.timestamp
                liveBase = firstM.segment
            } else if let firstR = liveR.first, let lastR = liveR.last {
                let spansBoundary = prevLastFineTime.isFinite && firstR.timestamp <= prevLastFineTime && lastR.timestamp >= prevLastFineTime - 15.0
                liveContinuityTime = spansBoundary ? prevLastFineTime : firstR.timestamp
                liveBase = spansBoundary ? lastR.segment : firstR.segment
            } else {
                liveContinuityTime = .infinity
                liveBase = live?.lineSegment ?? 0
            }
            off = Self.segmentOffset(hasPrev: true, prevTime: prevLastFineTime, prevMaxSeg: prevMaxFineSeg, firstTime: liveContinuityTime, baseSeg: liveBase, resetOnEmpty: false)
        }
        if let live {
            var igS = 0, igT = 0.0
            Self.appendPoints(liveR[...], totalCount: liveR.count, to: &samples.recent, segOffset: off, maxSeg: &igS, lastTime: &igT)
            Self.appendPoints(liveM[...], totalCount: liveM.count, firstWeight: liveMW.first, lastWeight: liveMW.last, hasExplicitWeights: true, to: &samples.history, segOffset: off, averagingSince: clearedAt, maxSeg: &igS, lastTime: &igT)
            if let coarse = samples.coarse {
                if longTermCapacity > 0 {
                    Self.appendPoints(liveL[...], totalCount: liveL.count, firstWeight: liveLW.first, lastWeight: liveLW.last, hasExplicitWeights: true, to: &coarse.longTerm, segOffset: off, averagingSince: clearedAt, maxSeg: &igS, lastTime: &igT)
                }
                if extendedCapacity > 0 {
                    Self.appendPoints(liveE[...], totalCount: liveE.count, firstWeight: liveEW.first, lastWeight: liveEW.last, hasExplicitWeights: true, to: &coarse.extended, segOffset: off, averagingSince: clearedAt, spanStart: liveSpanStart, maxSeg: &igS, lastTime: &igT)
                }
            }
            samples.lastFrame = live.lastFrame
            samples.lastSamplerSegment = live.lastSamplerSegment
            samples.lineSegment = max(0, live.lineSegment + off)
            samples.evictedFineSegment = nil
        } else {
            samples.lineSegment = hasPrevFine ? prevMaxFineSeg + 1 : 0
        }
        return samples
    }

    @inline(never)
    private func appendToWAL(keys: [String], monotonicNow: Double, wallNow: Double, since clearedCutoff: Double) -> Bool {
        let walURL = Self.historyWalURL
        guard let binEpoch = Self.readHeaderEpoch(at: Self.historyURL, magic: Self.fileMagic, maxVersion: Self.fileVersion) else { return false }
        let existingSize: Int64
        var info = stat()
        if lstat(walURL.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            existingSize = info.st_size
        } else {
            guard errno == ENOENT else { return false }
            existingSize = 0
        }
        if existingSize > 0 {
            let check = Self.walkWAL(at: walURL, expectedEpoch: binEpoch, body: { _, _, _ in true })
            // Retire a stale WAL only after a successful full checkpoint.
            guard check.state == .complete, !check.staleEpoch else { return false }
        }

        let timeDelta = wallNow - monotonicNow
        var frame = Data(capacity: 16_384)
        if existingSize == 0 {
            frame.append(contentsOf: Self.walMagic)
            appendLE(Self.walVersion, to: &frame)
            appendLE(binEpoch, to: &frame)
        }
        frame.append(contentsOf: Self.walFrameMagic)
        let fieldsOffset = frame.count
        appendLE(UInt64(0), to: &frame)
        appendLE(UInt32(0), to: &frame)
        let payloadOffset = frame.count
        var recordCount: UInt32 = 0

        for key in keys {
            guard !Self.isStaticMetadataKey(key),
                  let keyLen = UInt16(exactly: key.utf8.count), keyLen > 0,
                  let rings = lock.withLock({ series[key].map { ($0.history, $0.longTerm, $0.extended, $0.evictedFineSegment) } }) else { continue }
            let i1 = rings.0.pointIndices(at: monotonicNow, since: clearedCutoff)
            let i2 = rings.1.pointIndices(at: monotonicNow, since: clearedCutoff)
            let i3 = rings.2.pointIndices(at: monotonicNow, since: clearedCutoff)
            guard !i1.isEmpty || !i2.isEmpty || !i3.isEmpty else { continue }

            let s1 = rings.0.firstSegment(in: i1)
            let fineBase: Int?
            if let evicted = rings.3, let firstSeg = s1, evicted <= firstSeg {
                fineBase = evicted
            } else {
                fineBase = s1
            }
            let coarseBase = Self.minSeg(rings.1.firstSegment(in: i2), rings.2.firstSegment(in: i3))
            for (tier, ring, indices, base) in [(UInt8(1), rings.0, i1, fineBase), (2, rings.1, i2, coarseBase), (3, rings.2, i3, coarseBase)] where !indices.isEmpty {
                appendLE(keyLen, to: &frame)
                Self.appendUTF8(key, to: &frame)
                frame.append(tier)
                encodeTier(ring, indices: indices, baseOverride: base, timeDelta: timeDelta, to: &frame)
                recordCount += 1
            }
        }
        guard recordCount > 0 else { return true }

        let length = UInt32(frame.count - payloadOffset)
        frame.withUnsafeMutableBytes { raw in
            let checksum = Self.fnv1a32(UnsafeRawBufferPointer(rebasing: raw[payloadOffset...]))
            raw.storeBytes(of: length.littleEndian, toByteOffset: fieldsOffset, as: UInt32.self)
            raw.storeBytes(of: checksum.littleEndian, toByteOffset: fieldsOffset + 4, as: UInt32.self)
            raw.storeBytes(of: recordCount.littleEndian, toByteOffset: fieldsOffset + 8, as: UInt32.self)
        }

        let fd = Darwin.open(walURL.path, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { NSLog("Ticker: failed to open history.wal: errno=%d", errno); return false }
        let start = Darwin.lseek(fd, 0, SEEK_END)
        var failure: Int32 = 0
        if start < 0 {
            failure = errno
        } else if start != existingSize {
            failure = EIO
        } else if !Self.writeAll(fd, frame) {
            failure = errno
            if Darwin.ftruncate(fd, start) != 0 {
                NSLog("Ticker: failed to roll back history.wal: errno=%d", errno)
            } else if start == 0 {
                Darwin.unlink(walURL.path)
            }
        }
        if Darwin.close(fd) != 0, failure == 0 { failure = errno }
        if failure != 0 { NSLog("Ticker: failed to append history.wal: errno=%d", failure) }
        return failure == 0
    }

    @inline(never)
    private func readMainFile(at url: URL, wallNow: Double, monotonicNow: Double, snapLongest: Int, snapHistCap: Int, onEpoch: (UInt16) -> Bool = { _ in true }, onSeries: (String, TierPoints) -> Bool) -> ReadState {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return Self.failedRead(at: url) }
        guard data.count >= 20 else { return .corrupt }
        return data.withUnsafeBytes { buf in
            var cursor = 4
            guard buf.prefix(4).elementsEqual(Self.fileMagic),
                  let version = readLE(from: buf, at: &cursor, as: UInt16.self), version >= 1 && version <= Self.fileVersion,
                  let epoch = readLE(from: buf, at: &cursor, as: UInt16.self),
                  let saved = readLE(from: buf, at: &cursor, as: UInt64.self), Double(bitPattern: saved).isFinite,
                  let count = readLE(from: buf, at: &cursor, as: UInt32.self), count <= 2048 else { return .corrupt }
            guard onEpoch(epoch) else { return .ioFailure }
            var seen = Set<String>(minimumCapacity: Int(count))
            let tierCount = version >= 2 ? 4 : 3
            for _ in 0..<count {
                guard let key = readKey(from: buf, at: &cursor), seen.insert(key).inserted else { return .corrupt }
                var pts = TierPoints()
                for t in 0..<tierCount {
                    let (maxAge, cap) = Self.tierBounds(t, snapLongest: snapLongest, snapHistCap: snapHistCap)
                    guard let decoded = decodeTier(from: buf, at: &cursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: maxAge, capacity: cap, version: version) else { return .corrupt }
                    pts[t] = decoded
                }
                if !onSeries(key, pts) { return .ioFailure }
            }
            return cursor == buf.count ? .complete : .corrupt
        }
    }

    @inline(never)
    private func decodeWAL(wallNow: Double, monotonicNow: Double, snapLongest: Int, snapHistCap: Int, expectedEpoch: UInt16? = nil) -> (batches: [String: [TierPoints]], state: ReadState) {
        var result: [String: [TierPoints]] = [:]
        let outcome = Self.walkWAL(at: Self.historyWalURL, expectedEpoch: expectedEpoch) { slice, recordCount, walVer in
            let tierVersion: UInt16 = walVer >= 2 ? 4 : 3
            var frameCursor = 0
            var frameBatches: [String: TierPoints] = [:]
            for _ in 0..<recordCount {
                guard let key = readKey(from: slice, at: &frameCursor), frameCursor < slice.count else { return false }
                let tier = Int(slice[frameCursor]); frameCursor += 1
                guard tier >= 1 && tier <= 3 else { return false }
                let (maxAge, cap) = Self.tierBounds(tier, snapLongest: snapLongest, snapHistCap: snapHistCap)
                guard let pts = decodeTier(from: slice, at: &frameCursor, wallNow: wallNow, monotonicNow: monotonicNow, maxAge: maxAge, capacity: cap, version: tierVersion) else { return false }
                if !pts.isEmpty { frameBatches[key, default: TierPoints()][tier] = pts }
            }
            guard frameCursor == slice.count else { return false }
            for (key, batch) in frameBatches { result[key, default: []].append(batch) }
            return true
        }
        return (result, outcome.state)
    }

    private func evictColdHistoryLocked() {
        for s in series.values {
            if let lastFine = s.history.lastSegment ?? s.recent.lastSegment {
                s.evictedFineSegment = lastFine
            }
            s.history = MetricRing(capacity: historyCapacity, seconds: 10, aggregation: s.aggregation)
            s.coarse = (longTermCapacity > 0 || extendedCapacity > 0)
                ? CoarseTiers(agg: s.aggregation, longTermCapacity: longTermCapacity, extendedCapacity: extendedCapacity) : nil
        }
        diskHistoryDeferred = true
        invalidateKeyCaches()
    }

    func evictColdHistory() {
        lock.withLock { evictColdHistoryLocked() }
        malloc_zone_pressure_relief(nil, 0)
    }

    // The sampler queue owns mutations. UI snapshots can read between series.
    @discardableResult
    func saveToDisk(monotonicNow: Double, evictCold: Bool = false, fullCheckpoint: Bool = false) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let wallNow = Date().timeIntervalSince1970
        let (keys, deferred, snapLongest, snapHistCap, snapClearedAt, cachedEpoch) = lock.withLock {
            (Array(series.keys), diskHistoryDeferred, longestWindow, historyCapacity, clearedAt, historyEpoch)
        }
        let url = Self.historyURL
        let directory = url.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { NSLog("Ticker: failed to save history: %@", error.localizedDescription); return false }

        // Fast path: while cold history stays deferred on disk and history.wal is under 128 KB,
        // append only this cycle's new cold points to history.wal instead of rewriting history.bin.
        if !fullCheckpoint && deferred && evictCold,
           Darwin.access(url.path, R_OK) == 0,
           (Self.fileSizeBytes(at: Self.historyWalURL.path) ?? 0) < Self.walCompactionThreshold,
           appendToWAL(keys: keys, monotonicNow: monotonicNow, wallNow: wallNow, since: snapClearedAt) {
            lock.withLock { evictColdHistoryLocked() }
            malloc_zone_pressure_relief(nil, 0)
            return true
        }

        let prevEpoch: UInt16
        if deferred {
            if let epoch = Self.readHeaderEpoch(at: url, magic: Self.fileMagic, maxVersion: Self.fileVersion) {
                prevEpoch = epoch
            } else {
                guard Self.failedRead(at: url) == .missing else { return false }
                prevEpoch = 0
            }
        } else {
            prevEpoch = cachedEpoch
        }
        let nextEpoch: UInt16 = prevEpoch == UInt16.max ? 1 : prevEpoch &+ 1

        let tempPath = directory.appendingPathComponent("history.\(getpid()).\(UInt64.random(in: 0...UInt64.max)).tmp").path
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { NSLog("Ticker: failed to save history: open errno=%d", errno); return false }
        var closed = false, renamed = false
        defer {
            if !closed { Darwin.close(fd) }
            if !renamed { Darwin.unlink(tempPath) }
            malloc_zone_pressure_relief(nil, 0)
        }

        var header = Data(capacity: 20)
        header.append(contentsOf: Self.fileMagic)
        appendLE(Self.fileVersion, to: &header)
        appendLE(nextEpoch, to: &header)
        appendLE(wallNow.bitPattern, to: &header)
        appendLE(UInt32(0), to: &header)
        guard Self.writeAll(fd, header) else { NSLog("Ticker: failed to save history: write errno=%d", errno); return false }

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
            guard let length = UInt16(exactly: key.utf8.count), length > 0,
                  r0.containsPoints(at: monotonicNow) || r1.containsPoints(at: monotonicNow) || r2.containsPoints(at: monotonicNow) || r3.containsPoints(at: monotonicNow) else { return true }
            let i0 = r0.pointIndices(at: monotonicNow, since: snapClearedAt), i1 = r1.pointIndices(at: monotonicNow, since: snapClearedAt)
            let i2 = r2.pointIndices(at: monotonicNow, since: snapClearedAt), i3 = r3.pointIndices(at: monotonicNow, since: snapClearedAt)
            guard !i0.isEmpty || !i1.isEmpty || !i2.isEmpty || !i3.isEmpty else { return true }
            appendLE(length, to: &writeBuf)
            Self.appendUTF8(key, to: &writeBuf)
            let fineBase = Self.minSeg(r0.firstSegment(in: i0), r1.firstSegment(in: i1))
            let coarseBase = Self.minSeg(r2.firstSegment(in: i2), r3.firstSegment(in: i3))
            encodeTier(r0, indices: i0, baseOverride: fineBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r1, indices: i1, baseOverride: fineBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r2, indices: i2, baseOverride: coarseBase, timeDelta: timeDelta, to: &writeBuf)
            encodeTier(r3, indices: i3, baseOverride: coarseBase, timeDelta: timeDelta, to: &writeBuf)
            count += 1
            return writeBuf.count >= 65_536 ? flushWriteBuf() : true
        }

        var writtenKeys = Set<String>()
        if deferred {
            let wal = decodeWAL(wallNow: wallNow, monotonicNow: monotonicNow, snapLongest: snapLongest, snapHistCap: snapHistCap, expectedEpoch: prevEpoch)
            guard wal.state.canMerge else { return false }
            var walByKey = wal.batches
            let mergeOK = readMainFile(at: url, wallNow: wallNow, monotonicNow: monotonicNow, snapLongest: snapLongest, snapHistCap: snapHistCap) { key, disk in
                let walBatches = walByKey.removeValue(forKey: key) ?? []
                writtenKeys.insert(key)
                if Self.isStaticMetadataKey(key) { return true }
                let m = buildRestoredSeries(key: key, disk: disk, walBatches: walBatches, live: lock.withLock { series[key] }, monotonicNow: monotonicNow)
                return writeSeries(key, m.recent, m.history, m.longTerm, m.extended)
            }
            guard mergeOK.canMerge else { return false }
            for (key, walBatches) in walByKey {
                writtenKeys.insert(key)
                if Self.isStaticMetadataKey(key) { continue }
                let m = buildRestoredSeries(key: key, disk: TierPoints(), walBatches: walBatches, live: lock.withLock { series[key] }, monotonicNow: monotonicNow)
                if !writeSeries(key, m.recent, m.history, m.longTerm, m.extended) { return false }
            }
        }

        for key in keys where !writtenKeys.contains(key) {
            guard let p = lock.withLock({ series[key].map { ($0.recent, $0.history, $0.longTerm, $0.extended) } }) else { continue }
            if !writeSeries(key, p.0, p.1, p.2, p.3) { return false }
        }
        guard flushWriteBuf() else { return false }

        var countLE = count.littleEndian
        let seekOK = Darwin.lseek(fd, off_t(header.count - 4), SEEK_SET) == off_t(header.count - 4)
        let patchOK = seekOK && withUnsafeBytes(of: &countLE) { Darwin.write(fd, $0.baseAddress, 4) == 4 }
        let closeOK = Darwin.close(fd) == 0
        closed = true
        guard patchOK && closeOK else { NSLog("Ticker: failed to save history: finalize errno=%d", errno); return false }
        if count == 0 && Self.failedRead(at: url) == .missing && Self.failedRead(at: Self.historyWalURL) == .missing { return true }
        guard Darwin.rename(tempPath, url.path) == 0 else { NSLog("Ticker: failed to save history: rename errno=%d", errno); return false }
        renamed = true
        lock.withLock {
            checkpointPending = false
            historyEpoch = nextEpoch
            if evictCold { evictColdHistoryLocked() }
        }
        Darwin.unlink(Self.historyWalURL.path)
        return true
    }

    @discardableResult
    func hydrateFromDisk(monotonicNow: Double) -> Bool {
        guard monotonicNow.isFinite else { return false }
        let (shouldLoad, snapLongest, snapHistCap) = lock.withLock { (diskHistoryDeferred, longestWindow, historyCapacity) }
        guard shouldLoad else { return true }

        let wallNow = Date().timeIntervalSince1970
        var restored: [String: Series] = [:]
        var mainEpoch: UInt16 = 0
        var walByKey: [String: [TierPoints]] = [:]
        var needsCheckpoint = false
        func loadWAL(_ epoch: UInt16) -> Bool {
            mainEpoch = epoch
            let wal = decodeWAL(wallNow: wallNow, monotonicNow: monotonicNow, snapLongest: snapLongest, snapHistCap: snapHistCap, expectedEpoch: epoch)
            walByKey = wal.batches
            needsCheckpoint = wal.state == .complete || wal.state == .truncatedTail
            return wal.state.canMerge
        }
        let main = readMainFile(at: Self.historyURL, wallNow: wallNow, monotonicNow: monotonicNow, snapLongest: snapLongest, snapHistCap: snapHistCap, onEpoch: loadWAL) { key, disk in
            let batches = walByKey.removeValue(forKey: key) ?? []
            guard !Self.isStaticMetadataKey(key) else { return true }
            lock.withLock {
                let live = series[key]
                guard live != nil || !batches.isEmpty || !disk.isEmpty else { return }
                restored[key] = buildRestoredSeries(key: key, disk: disk, walBatches: batches, live: live, monotonicNow: monotonicNow)
            }
            return true
        }
        guard main.canMerge, main != .missing || loadWAL(0) else { return false }
        return lock.withLock {
            guard diskHistoryDeferred else { return true }
            diskHistoryDeferred = false
            historyEpoch = mainEpoch
            checkpointPending = needsCheckpoint
            for (key, walBatches) in walByKey where !Self.isStaticMetadataKey(key) {
                restored[key] = buildRestoredSeries(key: key, disk: TierPoints(), walBatches: walBatches, live: series[key], monotonicNow: monotonicNow)
            }
            for (key, live) in series where restored[key] == nil {
                live.evictedFineSegment = nil
                restored[key] = live
            }
            if !restored.isEmpty {
                series = restored
                invalidateKeyCaches()
                if !timestamp.isFinite { timestamp = monotonicNow }
            }
            return true
        }
    }

    // Save, clear and record are ordered by the sampler queue.
    func clearDiskHistory(at now: Double) throws {
        for url in [Self.historyURL, Self.historyWalURL] {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
        }
        lock.withLock {
            clearedAt = now
            diskHistoryDeferred = false
            checkpointPending = false
            historyEpoch = 0
            for s in series.values { s.evictedFineSegment = nil }
            invalidateKeyCaches()
        }
    }

    static func diskHistorySizeBytes() -> Int64? {
        let a = fileSizeBytes(at: historyURL.path), b = fileSizeBytes(at: historyWalURL.path)
        let events = TimelineTracker.diskSize()
        return (a == nil && b == nil && events == nil) ? nil : (a ?? 0) + (b ?? 0) + (events ?? 0)
    }

    @inline(never)
    private func encodeTier(_ ring: MetricRing, indices: Range<Int>, baseOverride: Int?, timeDelta: Double, to data: inout Data) {
        appendLE(UInt32(indices.count), to: &data)
        guard !indices.isEmpty else { return }
        let (segmentBase, hasSegments, hasBounds) = ring.persistenceLayout(in: indices, baseOverride: baseOverride)
        let weights = ring.bucketWeights(in: indices)
        let firstW = UInt16(min(Int(UInt16.max), max(1, weights.first)))
        let lastW = UInt16(min(Int(UInt16.max), max(1, weights.last)))
        let hasWeights = firstW > 1 || lastW > 1
        data.append((hasSegments ? 1 : 0) | (hasBounds ? 2 : 0) | (hasWeights ? 4 : 0))

        // Format v3/v4: 8-byte baseWallTime once per tier, optional 4-byte (firstWeight, lastWeight)
        // in v4 when split-bucket weights > 1, then 8-byte (Int32 1/64s tick offset + Float32 value)
        // and optional 8-byte (Float32 low, Float32 high) bounds.
        let baseWall = ring.timestamp(at: indices.lowerBound) + timeDelta
        appendLE(baseWall.bitPattern, to: &data)
        if hasWeights {
            appendLE(firstW, to: &data)
            appendLE(lastW, to: &data)
        }

        let pairBytes = indices.count * 8, segBytes = hasSegments ? indices.count * 4 : 0, boundBytes = hasBounds ? indices.count * 8 : 0
        let baseOffset = data.count
        data.count += pairBytes + segBytes + boundBytes
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var off = baseOffset, segOff = baseOffset + pairBytes, boundOff = segOff + segBytes
            ring.forEachPoint(in: indices) { p in
                var ticks = Int32(clamping: Int64(((p.timestamp + timeDelta - baseWall) * Self.persistenceTicksPerSecond).rounded())).littleEndian
                var valBits = Float(p.value).bitPattern.littleEndian
                memcpy(base + off, &ticks, 4); memcpy(base + off + 4, &valBits, 4); off += 8
                if hasSegments {
                    var segBits = Int32(clamping: p.segment - segmentBase).littleEndian
                    memcpy(base + segOff, &segBits, 4); segOff += 4
                }
                if hasBounds {
                    var lo = Float(p.min).bitPattern.littleEndian, hi = Float(p.max).bitPattern.littleEndian
                    memcpy(base + boundOff, &lo, 4); memcpy(base + boundOff + 4, &hi, 4); boundOff += 8
                }
            }
        }
    }

    @inline(never)
    private func decodeTier(from buf: UnsafeRawBufferPointer, at cursor: inout Int, wallNow: Double, monotonicNow: Double, maxAge: Double, capacity: Int, version: UInt16) -> TierData? {
        guard let countRaw = readLE(from: buf, at: &cursor, as: UInt32.self), countRaw <= capacity else { return nil }
        let count = Int(countRaw)
        guard count > 0 else { return TierData(hasExplicitWeights: version >= 4) }
        guard cursor < buf.count else { return nil }
        let allowBounds = version >= 2, allowWeights = version >= 4, flags = buf[cursor]
        guard flags <= (allowWeights ? 7 : (allowBounds ? 3 : 1)) else { return nil }
        let hasSegments = (flags & 1) != 0, hasBounds = allowBounds && (flags & 2) != 0, hasWeights = allowWeights && (flags & 4) != 0
        cursor += 1

        let isV3 = version >= 3
        var baseWall = 0.0
        if isV3 {
            guard let baseBits = readLE(from: buf, at: &cursor, as: UInt64.self) else { return nil }
            baseWall = Double(bitPattern: baseBits)
            guard baseWall.isFinite else { return nil }
        }
        var rawFirstWeight = 1, rawLastWeight = 1
        if hasWeights {
            guard let fw = readLE(from: buf, at: &cursor, as: UInt16.self),
                  let lw = readLE(from: buf, at: &cursor, as: UInt16.self) else { return nil }
            rawFirstWeight = max(1, Int(fw))
            rawLastWeight = max(1, Int(lw))
        }

        let stride = isV3 ? 8 : 16, pairBytes = count * stride
        let segBytes = hasSegments ? count * 4 : 0, boundBytes = hasBounds ? count * stride : 0
        guard cursor + pairBytes + segBytes + boundBytes <= buf.count else { return nil }
        let pairBase = cursor, segBase = cursor + pairBytes, boundBase = segBase + segBytes
        cursor += pairBytes + segBytes + boundBytes

        guard maxAge.isFinite else { return TierData(hasExplicitWeights: allowWeights) }
        var result: [MetricPoint] = []
        result.reserveCapacity(count)
        let half = isV3 ? 4 : 8
        func readScalar(_ offset: Int) -> Double {
            isV3
                ? Double(Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: offset, as: UInt32.self))))
                : Double(bitPattern: UInt64(littleEndian: buf.loadUnaligned(fromByteOffset: offset, as: UInt64.self)))
        }

        var keptFirst = false, keptLast = false
        for i in 0..<count {
            let pOff = pairBase + i * stride
            let wallTime = isV3 ? baseWall + Double(Int32(littleEndian: buf.loadUnaligned(fromByteOffset: pOff, as: Int32.self))) * Self.invPersistenceTicksPerSecond : readScalar(pOff)
            let value = readScalar(pOff + half)
            guard wallTime.isFinite, value.isFinite else { continue }
            let age = wallNow - wallTime
            guard age >= -5, age <= maxAge else { continue }
            let seg = hasSegments ? Int(Int32(littleEndian: buf.loadUnaligned(fromByteOffset: segBase + i * 4, as: Int32.self))) : 0
            let time = monotonicNow - max(0, age)
            guard time >= (result.last?.timestamp ?? -.infinity) else { return nil }
            var lo = value, hi = value
            if hasBounds {
                let bOff = boundBase + i * stride
                let rawLo = readScalar(bOff), rawHi = readScalar(bOff + half)
                if rawLo.isFinite, rawHi.isFinite { lo = Swift.min(rawLo, value); hi = Swift.max(rawHi, value) }
            }
            if i == 0 { keptFirst = true }
            if i == count - 1 { keptLast = true }
            result.append(MetricPoint(timestamp: time, value: value, min: lo, max: hi, segment: seg))
        }
        return TierData(
            points: result,
            firstWeight: keptFirst ? rawFirstWeight : 1,
            lastWeight: keptLast ? rawLastWeight : 1,
            hasExplicitWeights: allowWeights
        )
    }

    private func readKey(from buf: UnsafeRawBufferPointer, at cursor: inout Int) -> String? {
        guard let len = readLE(from: buf, at: &cursor, as: UInt16.self), len > 0,
              cursor + Int(len) <= buf.count,
              let key = String(bytes: buf[cursor..<(cursor + Int(len))], encoding: .utf8) else { return nil }
        cursor += Int(len)
        return key
    }

    private static func appendUTF8(_ string: String, to data: inout Data) {
        var copy = string
        copy.withUTF8 { buf in
            if let base = buf.baseAddress { data.append(base, count: buf.count) }
        }
    }

    private func appendLE<T: FixedWidthInteger>(_ v: T, to d: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private func readLE<T: FixedWidthInteger>(from b: UnsafeRawBufferPointer, at c: inout Int, as _: T.Type) -> T? {
        let n = MemoryLayout<T>.size
        guard c + n <= b.count else { return nil }
        defer { c += n }
        return T(littleEndian: b.loadUnaligned(fromByteOffset: c, as: T.self))
    }
}
