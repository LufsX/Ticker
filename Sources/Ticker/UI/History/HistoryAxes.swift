import CoreGraphics
import Darwin
import Foundation

struct AxisScale: Equatable {
    let min: Double
    let max: Double
    let ticks: [(value: Double, label: String)]

    static func == (lhs: AxisScale, rhs: AxisScale) -> Bool {
        guard lhs.min == rhs.min,
              lhs.max == rhs.max,
              lhs.ticks.count == rhs.ticks.count else { return false }
        for i in lhs.ticks.indices {
            if lhs.ticks[i].value != rhs.ticks[i].value
                || lhs.ticks[i].label != rhs.ticks[i].label {
                return false
            }
        }
        return true
    }

    static func isDiscreteMetric(_ key: String) -> Bool {
        key == "mem.pressure" || key == "battery.state" || key == "thermal.state"
    }

    enum UnitDimension: Equatable {
        case percent
        case temperature
        case powerMW
        case powerW
        case frequency
        case loadM
        case fan
        case netRate
        case diskRate
        case load
        case other(String)
    }

    static func unitDimension(for key: String) -> UnitDimension {
        switch MetricFormat.formatKind(for: key) {
        case .percent: return .percent
        case .temp, .batteryTemp: return .temperature
        case .powerMW: return .powerMW
        case .powerW: return key == "battery.watt" ? .other(key) : .powerW
        case .adapterW: return .powerW
        case .freq: return .frequency
        case .loadM: return .loadM
        case .fan: return .fan
        case .netRate: return .netRate
        case .byteRate: return .diskRate
        case .load: return .load
        default: return .other(key)
        }
    }

    static func sharesAxis(primary: String, overlay: String) -> Bool {
        unitDimension(for: primary) == unitDimension(for: overlay)
    }

    static func make(key: String, low: Double, high: Double) -> AxisScale {
        switch MetricFormat.formatKind(for: key) {
        case .memPressure:
            return AxisScale(min: 1, max: 4, ticks: L10n.pressureAxisTicks())
        case .batteryState:
            return AxisScale(min: 0, max: 2, ticks: L10n.batteryStateAxisTicks())
        case .thermalState:
            let ticks: [(Double, String)]
            switch L10n.resolved {
            case .en: ticks = [(0, "Norm"), (1, "Fair"), (2, "Serious"), (3, "Crit")]
            case .zhHant: ticks = [(0, "正常"), (1, "輕度"), (2, "嚴重"), (3, "臨界")]
            case .zhHans: ticks = [(0, "正常"), (1, "轻度"), (2, "严重"), (3, "临界")]
            }
            return AxisScale(min: 0, max: 3, ticks: ticks)
        case .load:
            return zeroAnchored(high: high, unitScale: 1, unit: "", minTop: 2, hardMax: nil)
        case .powerW:
            if key == "battery.watt" {
                if low >= 0 {
                    return zeroAnchored(high: high, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
                }
                if high <= 0 {
                    let mirrored = zeroAnchored(high: -low, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
                    let step = mirrored.max / Double(Swift.max(1, mirrored.ticks.count - 1))
                    let ticks = mirrored.ticks.reversed().map { tick in
                        let v = tick.value == 0 ? 0.0 : -tick.value
                        return (value: v, label: formatTick(v, step: step, unit: "W"))
                    }
                    return AxisScale(min: -mirrored.max, max: 0, ticks: ticks)
                }
                return banded(low: low, high: high, unitScale: 1, unit: "W", minSpan: 2, hardMin: nil, hardMax: nil)
            }
            return zeroAnchored(high: high, unitScale: 1, unit: "W", minTop: key == "power.total" ? 0.2 : 2, hardMax: nil)
        case .adapterW:
            return zeroAnchored(high: high, unitScale: 1, unit: "W", minTop: 20, hardMax: nil)
        case .powerMW:
            return zeroAnchored(high: high, unitScale: 1000, unit: "W", minTop: 0.2, hardMax: nil)
        case .percent:
            if high > 75 {
                let values = [0.0, 25.0, 50.0, 75.0, 100.0]
                return AxisScale(min: 0, max: 100, ticks: values.map { ($0, "\(Int($0))%") })
            }
            return zeroAnchored(high: high, unitScale: 1, unit: "%", minTop: 20, hardMax: 100)
        case .batteryHealth:
            return banded(low: low, high: high, unitScale: 1, unit: "%", minSpan: 4, hardMin: 0, hardMax: 105)
        case .batteryCycles:
            return banded(low: low, high: high, unitScale: 1, unit: "", minSpan: 4, hardMin: 0, hardMax: nil)
        case .batteryTime:
            return zeroAnchored(high: high, unitScale: 1, unit: "m", minTop: 60, hardMax: nil)
        case .voltage:
            return low <= high * 0.25
                ? zeroAnchored(high: high, unitScale: 1, unit: "V", minTop: 5, hardMax: nil)
                : banded(low: low, high: high, unitScale: 1, unit: "V", minSpan: 2, hardMin: 0, hardMax: nil)
        case .current:
            return zeroAnchored(high: high, unitScale: 1, unit: "A", minTop: 0.5, hardMax: nil)
        case .mAh:
            return banded(low: low, high: high, unitScale: 1, unit: "mAh", minSpan: 100, hardMin: 0, hardMax: nil)
        case .netRate:
            let (scale, unit) = networkUnit(for: Swift.max(high * 1.06, 1000))
            return zeroAnchored(high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        case .byteRate:
            let (scale, unit) = byteUnit(for: Swift.max(high * 1.06, 1000), suffix: "/s")
            return zeroAnchored(high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        case .fan:
            return zeroAnchored(high: high, unitScale: 1, unit: "RPM", minTop: 1000, hardMax: nil)
        case .dBm:
            return banded(low: low, high: high, unitScale: 1, unit: "dBm", minSpan: 12, hardMin: -120, hardMax: 0)
        case .dB:
            return zeroAnchored(high: high, unitScale: 1, unit: "dB", minTop: 20, hardMax: nil)
        case .mbps:
            return zeroAnchored(high: high, unitScale: 1, unit: "Mbps", minTop: 100, hardMax: nil)
        case .gbps:
            return zeroAnchored(high: high, unitScale: 1, unit: "GB/s", minTop: 16, hardMax: nil)
        case .temp, .batteryTemp:
            return banded(low: low, high: high, unitScale: 1, unit: "°C", minSpan: 4, hardMin: 0, hardMax: nil)
        case .loadM:
            return zeroAnchored(high: high, unitScale: 1, unit: "M", minTop: 100, hardMax: nil)
        case .freq:
            return low <= high * 0.25
                ? zeroAnchored(high: high, unitScale: 1, unit: "MHz", minTop: 500, hardMax: nil)
                : banded(low: low, high: high, unitScale: 1, unit: "MHz", minSpan: 200, hardMin: 0, hardMax: nil)
        case .bytes:
            let peak = Swift.max(abs(low), abs(high))
            let (scale, unit) = byteUnit(for: Swift.max(peak, 1000), suffix: "")
            if (key == "swap.used" || key == "disk.purgeable" || key == "gpu.mem.inUse" || key == "gpu.mem.alloc") && low <= high * 0.2 {
                return zeroAnchored(high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
            }
            let minSpan = Swift.max(0.4, (peak / scale) * 0.002)
            return banded(low: low, high: high, unitScale: scale, unit: unit, minSpan: minSpan, hardMin: 0, hardMax: nil)
        }
    }

    private static func networkUnit(for bytesPerSec: Double) -> (Double, String) {
        let units = ["K/s", "M/s", "G/s", "T/s", "P/s", "E/s"]
        var divisor = 1000.0
        var index = 0
        while bytesPerSec >= 999.5 * divisor, index < units.count - 1 {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index])
    }

    private static func byteUnit(for bytes: Double, suffix: String) -> (Double, String) {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var divisor = 1.0
        var index = 0
        while bytes >= 1000 * divisor, index + 1 < units.count {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index] + suffix)
    }

    private static func candidateNiceSteps(around target: Double) -> [Double] {
        guard target > 0, target.isFinite else { return [1] }
        let baseExp = floor(log10(target))
        let bases = [1.0, 2.0, 2.5, 5.0]
        var result: [Double] = []
        result.reserveCapacity(12)
        for offset in -1...1 {
            let mag = pow(10.0, baseExp + Double(offset))
            for b in bases { result.append(b * mag) }
        }
        return result
    }

    private static func zeroAnchored(high: Double, unitScale: Double, unit: String,
                                     minTop: Double, hardMax: Double?) -> AxisScale {
        var rawTop = Swift.max(Swift.max(0, high / unitScale) * 1.06, minTop)
        if let hardMax { rawTop = Swift.min(rawTop, hardMax / unitScale) }
        return makeScale(low: 0, high: rawTop, rawSpan: rawTop, unitScale: unitScale,
                         unit: unit, hardMin: 0, hardMax: hardMax, clampHigh: false)
    }

    private static func banded(low: Double, high: Double, unitScale: Double, unit: String,
                               minSpan: Double, hardMin: Double?, hardMax: Double?) -> AxisScale {
        var sLow = low / unitScale
        var sHigh = high / unitScale
        let span = sHigh - sLow
        if span < minSpan {
            let mid = (sLow + sHigh) * 0.5
            sLow = mid - minSpan * 0.5
            sHigh = mid + minSpan * 0.5
        } else {
            sLow -= span * 0.08
            sHigh += span * 0.08
        }
        if let hardMin { sLow = Swift.max(hardMin / unitScale, sLow) }
        if let hardMax { sHigh = Swift.min(hardMax / unitScale, sHigh) }
        return makeScale(low: sLow, high: sHigh, rawSpan: Swift.max(sHigh - sLow, minSpan),
                         unitScale: unitScale, unit: unit, hardMin: hardMin, hardMax: hardMax, clampHigh: true)
    }

    private static func makeScale(low sLow: Double, high sHigh: Double, rawSpan: Double,
                                  unitScale: Double, unit: String,
                                  hardMin: Double?, hardMax: Double?, clampHigh: Bool) -> AxisScale {
        let minBound = hardMin.map { $0 / unitScale }
        let maxBound = hardMax.map { $0 / unitScale }
        let candidates = candidateNiceSteps(around: rawSpan / 4)

        func bounds(for step: Double) -> (lo: Double, hi: Double, count: Int) {
            var lo = floor((sLow + 1e-12) / step) * step
            var hi = ceil((sHigh - 1e-12) / step) * step
            if let minBound { lo = Swift.max(minBound, lo) }
            if clampHigh, let maxBound { hi = Swift.min(maxBound, hi) }
            return (lo, hi, Int(((hi - lo) / step).rounded()))
        }

        var chosenStep = candidates.first { $0 >= rawSpan / 4 } ?? 1
        let fallback = bounds(for: chosenStep)
        var axisLow = fallback.lo
        var chosenCount = Swift.max(2, fallback.count)
        var axisHigh = clampHigh ? fallback.hi : (axisLow + Double(chosenCount) * chosenStep)

        for step in candidates {
            let b = bounds(for: step)
            let count = clampHigh ? b.count : Swift.max(2, b.count)
            let hi = clampHigh ? b.hi : (b.lo + Double(count) * step)
            if !clampHigh, let maxBound, hi > maxBound + 1e-9 { continue }
            if (3...5).contains(count) {
                chosenStep = step
                axisLow = b.lo
                axisHigh = hi
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = axisLow + Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: axisLow * unitScale, max: axisHigh * unitScale, ticks: ticks)
    }

    private static func formatTick(_ value: Double, step: Double, unit: String) -> String {
        if unit == "W", abs(value) >= 999.5 { return MetricFormat.compactWatts(value) }
        let cleaned = abs(value) < 1e-9 ? 0.0 : value
        let digits: Int
        let s = abs(step)
        if abs(s - s.rounded()) < 1e-6 { digits = 0 }
        else if abs(s * 10 - (s * 10).rounded()) < 1e-6 { digits = 1 }
        else { digits = 2 }

        let factor = digits == 0 ? 1 : digits == 1 ? 10 : 100
        let magnitude = (abs(cleaned) * Double(factor)).rounded()
        guard magnitude < Double(Int.max) else {
            return unit.isEmpty ? String(cleaned) : "\(cleaned) \(unit)"
        }
        let scaled = Int(magnitude)
        var text = (cleaned < 0 && scaled != 0 ? "−" : "") + String(scaled / factor)
        if digits > 0 {
            let rem = scaled % factor
            text += (digits == 2 && rem < 10 ? ".0" : ".") + String(rem)
        }
        if unit == "%" || unit == "°C" { return text + unit }
        return unit.isEmpty ? text : text + " " + unit
    }
}

enum TimeAxisFormat {
    private static func localTM(_ unixTime: Double) -> tm {
        var sec = time_t(clamping: Int64(unixTime.rounded(.down)))
        var out = tm()
        localtime_r(&sec, &out)
        return out
    }

    private static func twoDigits(_ v: Int32) -> String {
        let n = max(0, min(99, Int(v)))
        return n < 10 ? "0\(n)" : String(n)
    }

    private static func formatHMS(_ t: tm) -> String {
        "\(twoDigits(t.tm_hour)):\(twoDigits(t.tm_min)):\(twoDigits(t.tm_sec))"
    }

    private static func formatHM(_ t: tm) -> String {
        "\(twoDigits(t.tm_hour)):\(twoDigits(t.tm_min))"
    }

    private static func formatMD(_ t: tm) -> String {
        "\(t.tm_mon + 1)/\(t.tm_mday)"
    }

    private static func formatMDHM(_ t: tm) -> String {
        "\(t.tm_mon + 1)/\(t.tm_mday) \(twoDigits(t.tm_hour)):\(twoDigits(t.tm_min))"
    }

    struct Tick {
        let timestamp: Double
        let label: String
        let emphasized: Bool
    }

    static func ticks(end: Double, wallEnd: Double, span: Double, plotWidth: CGFloat) -> [Tick] {
        guard span > 0, plotWidth > 20 else { return [] }
        let start = end - span
        let wallStart = wallEnd - span
        let maxTicks = max(2, min(6, Int(plotWidth / 56)))

        // Short live windows (<= 90s): use stable relative offsets so labels don't jitter every second.
        if span <= 90 {
            let candidates = [10.0, 15.0, 20.0, 30.0, 60.0]
            let step = candidates.first { span / $0 <= Double(maxTicks) } ?? 30.0
            var result: [Tick] = []
            var offset = floor(span / step) * step
            while offset > step * 0.35 {
                let ts = end - offset
                if ts >= start - 1e-6 {
                    result.append(Tick(timestamp: ts, label: L10n.relativeOffset(Int(offset.rounded())), emphasized: false))
                }
                offset -= step
            }
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            return result
        }

        let calendar = Calendar.current
        // Medium windows (> 90s .. <= 36h): align to local clock minute/hour boundaries.
        if span <= 36 * 3600 {
            let candidates: [Double] = [60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200]
            let step = candidates.first { span / $0 <= Double(maxTicks) } ?? 43200
            let startDate = Date(timeIntervalSince1970: wallStart)
            let dayStart = calendar.startOfDay(for: startDate).timeIntervalSince1970
            let firstIdx = ceil((wallStart - dayStart) / step)
            var wallTick = dayStart + firstIdx * step
            let showDayBoundary = span > 12 * 3600
            var result: [Tick] = []
            while wallTick <= wallEnd - step * 0.25 {
                let mono = end - (wallEnd - wallTick)
                let t = localTM(wallTick)
                let isMidnight = (t.tm_hour == 0 && t.tm_min == 0)
                let label = (showDayBoundary && isMidnight) ? formatMD(t) : formatHM(t)
                result.append(Tick(timestamp: mono, label: label, emphasized: showDayBoundary && isMidnight))
                wallTick += step
            }
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            return result
        }

        // Multi-day windows (> 36h .. 90d): align backward from today's local midnight (00:00).
        let days = span / 86400
        let daySteps = [1, 2, 3, 5, 7, 10, 15, 30]
        let dayStep = daySteps.first { days / Double($0) <= Double(maxTicks) } ?? 30
        var anchors: [Date] = []
        var d = calendar.startOfDay(for: Date(timeIntervalSince1970: wallEnd))
        while d.timeIntervalSince1970 >= wallStart {
            anchors.append(d)
            guard let prev = calendar.date(byAdding: .day, value: -dayStep, to: d) else { break }
            d = prev
        }
        var result = anchors.reversed().map { date -> Tick in
            let wt = date.timeIntervalSince1970
            let mono = end - (wallEnd - wt)
            return Tick(timestamp: mono, label: formatMD(localTM(wt)), emphasized: true)
        }
        if let last = result.last, (end - last.timestamp) / span > (dayStep > 1 ? 0.14 : 0.16) {
            result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
        }
        return result
    }

    static func hoverTime(pointTimestamp: Double, snapshot: HistorySnapshot, effectiveSpan: Double) -> String {
        let wallTime = snapshot.wallTimestamp - (snapshot.timestamp - pointTimestamp)
        let nowTM = localTM(snapshot.wallTimestamp)

        if snapshot.bucketSeconds >= 300 {
            let bucket = snapshot.bucketSeconds
            let bucketStart = floor(wallTime / bucket) * bucket
            let bucketEnd = min(snapshot.wallTimestamp, bucketStart + bucket)
            let startTM = localTM(bucketStart)
            let endTM = localTM(bucketEnd)
            let sameDay = startTM.tm_year == nowTM.tm_year && startTM.tm_yday == nowTM.tm_yday
            let range = "\(formatHM(startTM))–\(formatHM(endTM))"
            if sameDay {
                return effectiveSpan > 86400 ? L10n.todayPrefix(range) : range
            }
            return "\(formatMD(startTM)) \(range)"
        }

        let pointTM = localTM(wallTime)
        if effectiveSpan <= 3600 {
            return formatHMS(pointTM)
        }
        if pointTM.tm_year == nowTM.tm_year && pointTM.tm_yday == nowTM.tm_yday {
            return L10n.todayPrefix(formatHM(pointTM))
        }
        return formatMDHM(pointTM)
    }
}
