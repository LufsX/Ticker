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
        case fan
        case netRate
        case diskRate
        case load
        case other(String)
    }

    static func unitDimension(for key: String) -> UnitDimension {
        if key == "cpu.usage" || key.hasPrefix("cpu.usage.") || key == "cpu.user" || key == "cpu.system"
            || key == "gpu.usage" || key == "gpu.renderer" || key == "gpu.tiler"
            || key == "mem.pct" || key == "battery.pct" || key.hasPrefix("cpu.core.") {
            return .percent
        }
        if key.hasPrefix("temp.") || key == "battery.temp" { return .temperature }
        if key == "cpu.power" || key == "gpu.power" || key == "ane.power" || key == "dram.power" { return .powerMW }
        if key == "power.total" || key == "battery.inputPower" || key == "battery.systemLoad" || key == "battery.adapter" { return .powerW }
        if key.hasPrefix("cpu.freq") || key == "gpu.freq" { return .frequency }
        if key.hasPrefix("fan.") { return .fan }
        if key == "net.up" || key == "net.down" { return .netRate }
        if key == "disk.io" || key == "disk.read" || key == "disk.write" { return .diskRate }
        if key == "cpu.load1" || key == "cpu.load5" || key == "cpu.load15" { return .load }
        return .other(key)
    }

    static func sharesAxis(primary: String, overlay: String) -> Bool {
        unitDimension(for: primary) == unitDimension(for: overlay)
    }

    static func make(key: String, low: Double, high: Double) -> AxisScale {
        if key == "mem.pressure" {
            return AxisScale(min: 1, max: 4, ticks: L10n.pressureAxisTicks())
        }
        if key == "battery.state" {
            return AxisScale(min: 0, max: 2, ticks: L10n.batteryStateAxisTicks())
        }
        if key == "thermal.state" {
            let ticks: [(Double, String)]
            switch L10n.resolved {
            case .en: ticks = [(0, "Norm"), (1, "Fair"), (2, "Serious"), (3, "Crit")]
            case .zhHant: ticks = [(0, "正常"), (1, "輕度"), (2, "嚴重"), (3, "臨界")]
            case .zhHans: ticks = [(0, "正常"), (1, "轻度"), (2, "严重"), (3, "临界")]
            }
            return AxisScale(min: 0, max: 3, ticks: ticks)
        }

        // Load average (dimensionless)
        if key == "cpu.load1" || key == "cpu.load5" || key == "cpu.load15" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "", minTop: 2, hardMax: nil)
        }

        // Signed battery wattage: anchor to 0 when single-sided, keep 0 on an exact gridline when crossing.
        if key == "battery.watt" {
            if low >= 0 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
            }
            if high <= 0 {
                let mirrored = zeroAnchored(low: 0, high: -low, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
                let ticks = mirrored.ticks.reversed().map { tick in
                    let v = tick.value == 0 ? 0.0 : -tick.value
                    return (value: v, label: formatTick(v, step: mirrored.max / Double(Swift.max(1, mirrored.ticks.count - 1)), unit: "W"))
                }
                return AxisScale(min: -mirrored.max, max: 0, ticks: ticks)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "W", minSpan: 2, hardMin: nil, hardMax: nil)
        }

        // Percentage metrics (0% .. 100%)
        if key == "cpu.usage" || key.hasPrefix("cpu.usage.") || key == "cpu.user" || key == "cpu.system"
            || key == "gpu.usage" || key == "gpu.renderer" || key == "gpu.tiler"
            || key == "mem.pct" || key == "battery.pct" || key == "battery.health" || key.hasPrefix("cpu.core.") {
            if key == "battery.health" {
                return banded(low: low, high: high, unitScale: 1, unit: "%", minSpan: 4, hardMin: 0, hardMax: 105)
            }
            if high > 75 {
                let values = [0.0, 25.0, 50.0, 75.0, 100.0]
                return AxisScale(min: 0, max: 100, ticks: values.map { ($0, "\(Int($0))%") })
            }
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "%", minTop: 20, hardMax: 100)
        }

        if key == "battery.cycles" {
            return banded(low: low, high: high, unitScale: 1, unit: "", minSpan: 4, hardMin: 0, hardMax: nil)
        }
        if key == "battery.time" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "m", minTop: 60, hardMax: nil)
        }
        if key == "battery.adapter" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 20, hardMax: nil)
        }
        if key == "battery.inputPower" || key == "battery.systemLoad" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 2, hardMax: nil)
        }
        if key == "battery.inputVoltage" {
            if low <= high * 0.25 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "V", minTop: 5, hardMax: nil)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "V", minSpan: 2, hardMin: 0, hardMax: nil)
        }
        if key == "battery.inputCurrent" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "A", minTop: 0.5, hardMax: nil)
        }
        if key == "battery.maxCap" || key == "battery.designCap" {
            return banded(low: low, high: high, unitScale: 1, unit: "mAh", minSpan: 100, hardMin: 0, hardMax: nil)
        }

        // Non-negative compute power metrics
        if key == "power.total" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.2, hardMax: nil)
        }
        if key == "cpu.power" || key == "gpu.power" || key == "ane.power" || key == "dram.power" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "mW", minTop: 100, hardMax: nil)
        }

        // Network throughput (base-1000 starting at K/s)
        if key == "net.up" || key == "net.down" {
            let (scale, unit) = networkUnit(for: Swift.max(high * 1.06, 1000))
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Disk throughput (base-1000 starting at B/s)
        if key == "disk.io" || key == "disk.read" || key == "disk.write" {
            let (scale, unit) = byteUnit(for: Swift.max(high * 1.06, 1000), suffix: "/s")
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Fan speed (RPM)
        if key.hasPrefix("fan.") {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "RPM", minTop: 1000, hardMax: nil)
        }

        // Temperature (°C): narrow band around observed readings
        if key.hasPrefix("temp.") || key == "battery.temp" {
            return banded(low: low, high: high, unitScale: 1, unit: "°C", minSpan: 4, hardMin: 0, hardMax: nil)
        }

        // CPU / GPU frequency (MHz)
        if key.hasPrefix("cpu.freq") || key == "gpu.freq" {
            if low <= high * 0.25 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "MHz", minTop: 500, hardMax: nil)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "MHz", minSpan: 200, hardMin: 0, hardMax: nil)
        }

        // Byte capacities (memory, swap, gpu.mem.inUse, gpu.mem.alloc, disk.free, disk.physicalFree, disk.purgeable, disk.total)
        let peak = Swift.max(abs(low), abs(high))
        let (scale, unit) = byteUnit(for: Swift.max(peak, 1000), suffix: "")
        if (key == "swap.used" || key == "disk.purgeable" || key == "gpu.mem.inUse" || key == "gpu.mem.alloc") && low <= high * 0.2 {
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }
        let minSpan = Swift.max(0.4, (peak / scale) * 0.002)
        return banded(low: low, high: high, unitScale: scale, unit: unit, minSpan: minSpan, hardMin: 0, hardMax: nil)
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

    private static func zeroAnchored(low: Double, high: Double, unitScale: Double, unit: String,
                                     minTop: Double, hardMax: Double?) -> AxisScale {
        let scaledHigh = Swift.max(0, high / unitScale)
        var rawTop = Swift.max(scaledHigh * 1.06, minTop)
        if let hardMax { rawTop = Swift.min(rawTop, hardMax / unitScale) }

        let candidates = candidateNiceSteps(around: rawTop / 4)
        var chosenStep = candidates.first { $0 >= rawTop / 4 } ?? 1
        var chosenCount = Swift.max(2, Int(ceil((rawTop - 1e-12) / chosenStep)))
        for step in candidates {
            let count = Swift.max(2, Int(ceil((rawTop - 1e-12) / step)))
            let top = step * Double(count)
            if let hardMax, top > (hardMax / unitScale) + 1e-9 { continue }
            if (3...5).contains(count) {
                chosenStep = step
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: 0, max: Double(chosenCount) * chosenStep * unitScale, ticks: ticks)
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

        let rawSpan = Swift.max(sHigh - sLow, minSpan)
        let candidates = candidateNiceSteps(around: rawSpan / 4)
        var chosenStep = candidates.first { $0 >= rawSpan / 4 } ?? 1
        var axisLow = floor((sLow + 1e-12) / chosenStep) * chosenStep
        var axisHigh = ceil((sHigh - 1e-12) / chosenStep) * chosenStep
        if let hardMin { axisLow = Swift.max(hardMin / unitScale, axisLow) }
        if let hardMax { axisHigh = Swift.min(hardMax / unitScale, axisHigh) }
        var chosenCount = Swift.max(2, Int(((axisHigh - axisLow) / chosenStep).rounded()))

        for step in candidates {
            var lo = floor((sLow + 1e-12) / step) * step
            var hi = ceil((sHigh - 1e-12) / step) * step
            if let hardMin { lo = Swift.max(hardMin / unitScale, lo) }
            if let hardMax { hi = Swift.min(hardMax / unitScale, hi) }
            let count = Int(((hi - lo) / step).rounded())
            if (3...5).contains(count) {
                chosenStep = step
                axisLow = lo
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

        // Multi-day windows (> 36h .. 90d): align to local calendar midnight (00:00).
        let days = span / 86400
        let daySteps = [1, 2, 3, 5, 7, 10, 15, 30]
        let dayStep = daySteps.first { days / Double($0) <= Double(maxTicks) } ?? 30
        let startDay = calendar.startOfDay(for: Date(timeIntervalSince1970: wallStart))
        var cursor = startDay
        if cursor.timeIntervalSince1970 < wallStart {
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor.addingTimeInterval(86400)
        }
        // Align multi-day steps backward from today's midnight so "today" and recent days stay crisp.
        if dayStep > 1 {
            let todayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: wallEnd))
            var anchors: [Date] = []
            var d = todayStart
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
            if let last = result.last, (end - last.timestamp) / span > 0.14 {
                result.append(Tick(timestamp: end, label: L("现在"), emphasized: false))
            }
            return result
        }

        var result: [Tick] = []
        while cursor.timeIntervalSince1970 <= wallEnd {
            let wt = cursor.timeIntervalSince1970
            let mono = end - (wallEnd - wt)
            result.append(Tick(timestamp: mono, label: formatMD(localTM(wt)), emphasized: true))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        if let last = result.last, (end - last.timestamp) / span > 0.16 {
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

    static func resolutionBadge(bucketSeconds: Double) -> String {
        L10n.resolutionBadge(bucketSeconds: bucketSeconds)
    }
}
