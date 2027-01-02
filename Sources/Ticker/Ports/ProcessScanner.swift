import Darwin
import Foundation

enum ActivitySubPage: String, CaseIterable, Identifiable {
    case ports
    case processes

    var id: Self { self }

    var title: String {
        switch self {
        case .ports: return L("端口")
        case .processes: return L("进程")
        }
    }
}

struct ProcessRow: Identifiable, Equatable {
    struct ID: Hashable {
        let pid: Int32
        let start: UInt64
    }

    let pid: Int32
    let ppid: Int32
    let start: UInt64
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
    let threads: Int
    let diskReadPerSec: Double
    let diskWritePerSec: Double
    let wakeupsPerSec: Double
    let powerWatts: Double
    let peakMemoryBytes: UInt64
    let neuralMemoryBytes: UInt64
    let isStopped: Bool
    let nice: Int32

    init(
        pid: Int32,
        start: UInt64,
        name: String,
        cpuPercent: Double,
        memoryBytes: UInt64,
        threads: Int,
        ppid: Int32 = 0,
        diskReadPerSec: Double = 0,
        diskWritePerSec: Double = 0,
        wakeupsPerSec: Double = 0,
        powerWatts: Double = 0,
        peakMemoryBytes: UInt64 = 0,
        neuralMemoryBytes: UInt64 = 0,
        isStopped: Bool = false,
        nice: Int32 = 0
    ) {
        self.pid = pid
        self.start = start
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.threads = threads
        self.ppid = ppid
        self.diskReadPerSec = diskReadPerSec
        self.diskWritePerSec = diskWritePerSec
        self.wakeupsPerSec = wakeupsPerSec
        self.powerWatts = powerWatts
        self.peakMemoryBytes = peakMemoryBytes
        self.neuralMemoryBytes = neuralMemoryBytes
        self.isStopped = isStopped
        self.nice = nice
    }

    var id: ID { ID(pid: pid, start: start) }
}

final class ProcessScanner {
    private struct Sample {
        let cpuNs: UInt64
        let rusageTime: Double?
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
        let wakeups: UInt64
        let energyNj: UInt64
        let name: String
    }

    private static let maxCPU = Double(ProcessInfo.processInfo.processorCount) * 100
    private var handle: UnsafeMutableRawPointer?
    private var previous: [ProcessRow.ID: Sample] = [:]
    private var current: [ProcessRow.ID: Sample] = [:]
    private var rows: [ProcessRow] = []
    private var lastTime: Double?
    private var sampleTime = 0.0
    private var elapsedNs = 0.0

    deinit {
        ticker_process_scanner_destroy(handle)
    }

    var hasBaseline: Bool { lastTime != nil }

    func reset() {
        ticker_process_scanner_destroy(handle)
        handle = nil
        previous = [:]
        current = [:]
        lastTime = nil
    }

    func scan(now: Double) -> [ProcessRow]? {
        sampleTime = now
        let elapsedSec = lastTime.map { now - $0 } ?? 0
        elapsedNs = elapsedSec * 1_000_000_000
        current.removeAll(keepingCapacity: true)
        rows.reserveCapacity(max(64, previous.count))
        let receive: TickerProcessCallback = { meta, namePtr, nameLen, context in
            guard let meta, let namePtr, nameLen > 0, let context else { return }
            let scanner = Unmanaged<ProcessScanner>.fromOpaque(context).takeUnretainedValue()
            scanner.append(meta, name: UnsafeBufferPointer(start: namePtr, count: nameLen))
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if handle == nil { handle = ticker_process_scanner_create() }
        let rc = if let handle {
            ticker_process_scanner_scan(handle, receive, context)
        } else {
            ticker_processes_scan(receive, context)
        }
        let result = rows
        // The snapshot owns this buffer until the UI releases it.
        rows = []
        guard rc == 0 else {
            NSLog("Ticker process scan: %@", String(cString: strerror(rc)))
            return nil
        }
        swap(&previous, &current)
        lastTime = now
        return result
    }

    private func append(_ meta: UnsafePointer<UInt64>, name: UnsafeBufferPointer<UInt8>) {
        let pid = Int32(truncatingIfNeeded: meta[0])
        let start = meta[1]
        let cpuNs = meta[2]
        let resident = meta[3]
        let threads = Int(truncatingIfNeeded: meta[4])
        let ppid = Int32(truncatingIfNeeded: meta[5])
        let physFootprint = meta[6]
        let diskReadBytes = meta[7]
        let diskWriteBytes = meta[8]
        let wakeups = meta[9]
        let id = ProcessRow.ID(pid: pid, start: start)
        let prior = previous[id]
        let cpu: Double
        if elapsedNs > 0, let prior, cpuNs >= prior.cpuNs {
            cpu = min(Self.maxCPU, 100 * Double(cpuNs - prior.cpuNs) / elapsedNs)
        } else {
            cpu = 0
        }
        let diskReadPerSec: Double
        let diskWritePerSec: Double
        let wakeupsPerSec: Double
        let powerWatts: Double
        let valid = meta[10] != 0
        let energyNj = meta[12]
        let peakFootprint = meta[13]
        let neuralFootprint = meta[14]
        if valid, let prior, let priorTime = prior.rusageTime, sampleTime > priorTime {
            let elapsedSec = sampleTime - priorTime
            diskReadPerSec = diskReadBytes >= prior.diskReadBytes
                ? Double(diskReadBytes - prior.diskReadBytes) / elapsedSec
                : 0
            diskWritePerSec = diskWriteBytes >= prior.diskWriteBytes
                ? Double(diskWriteBytes - prior.diskWriteBytes) / elapsedSec
                : 0
            wakeupsPerSec = wakeups >= prior.wakeups
                ? Double(wakeups - prior.wakeups) / elapsedSec
                : 0
            powerWatts = energyNj >= prior.energyNj
                ? Double(energyNj - prior.energyNj) / (elapsedSec * 1_000_000_000.0)
                : 0
        } else {
            diskReadPerSec = 0
            diskWritePerSec = 0
            wakeupsPerSec = 0
            powerWatts = 0
        }
        let memoryBytes = physFootprint > 0 ? physFootprint : resident
        let peakMemoryBytes = valid ? peakFootprint : 0
        let internedName: String
        if let cached = prior?.name, cached.utf8.elementsEqual(name) {
            internedName = cached
        } else {
            internedName = String(decoding: name, as: UTF8.self)
        }
        current[id] = Sample(
            cpuNs: cpuNs,
            rusageTime: valid ? sampleTime : prior?.rusageTime,
            diskReadBytes: valid ? diskReadBytes : prior?.diskReadBytes ?? 0,
            diskWriteBytes: valid ? diskWriteBytes : prior?.diskWriteBytes ?? 0,
            wakeups: valid ? wakeups : prior?.wakeups ?? 0,
            energyNj: valid ? energyNj : prior?.energyNj ?? 0,
            name: internedName
        )
        let stateFlags = meta[11]
        let isStopped = (stateFlags & 1) != 0
        let nice = Int32(Int8(bitPattern: UInt8(truncatingIfNeeded: stateFlags >> 8)))
        rows.append(ProcessRow(
            pid: pid,
            start: start,
            name: internedName,
            cpuPercent: cpu,
            memoryBytes: memoryBytes,
            threads: threads,
            ppid: ppid,
            diskReadPerSec: diskReadPerSec,
            diskWritePerSec: diskWritePerSec,
            wakeupsPerSec: wakeupsPerSec,
            powerWatts: powerWatts,
            peakMemoryBytes: peakMemoryBytes,
            neuralMemoryBytes: valid ? neuralFootprint : 0,
            isStopped: isStopped,
            nice: nice
        ))
    }

    static func resolvePath(pid: Int32, start: UInt64) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buf in
            guard let base = buf.baseAddress else { return "" }
            guard ticker_process_path(pid, start, base, buf.count) == 0, base[0] != 0 else { return "" }
            return String(cString: base)
        }
    }

    static func inspectDetails(pid: Int32, start: UInt64) -> (cwd: String, cmd: String, rss: UInt64) {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buf in
            guard let base = buf.baseAddress else { return ("", "", 0) }
            base[0] = 0
            let cwd = ticker_process_cwd(pid, start, base, Int(MAXPATHLEN)) == 0 && base[0] != 0 ? String(cString: base) : ""
            base[0] = 0
            var rss: UInt64 = 0
            let cmd = ticker_process_details(pid, start, base, 2048, &rss) == 0 && base[0] != 0 ? String(cString: base) : ""
            return (cwd, cmd, rss)
        }
    }
}
