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
    let start: UInt64
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
    let threads: Int

    var id: ID { ID(pid: pid, start: start) }
}

final class ProcessScanner {
    private struct Sample {
        let cpuNs: UInt64
        let residentBytes: UInt64
        let memoryBytes: UInt64
        let name: String
    }

    private static let maxCPU = Double(ProcessInfo.processInfo.processorCount) * 100
    private var previous: [ProcessRow.ID: Sample] = [:]
    private var current: [ProcessRow.ID: Sample] = [:]
    private var rows: [ProcessRow] = []
    private var lastTime: Double?
    private var elapsedNs = 0.0
    private var scanGeneration: UInt8 = 0

    var hasBaseline: Bool { lastTime != nil }

    func reset() {
        previous = [:]
        current = [:]
        lastTime = nil
        scanGeneration = 0
    }

    func scan(now: Double) -> [ProcessRow]? {
        elapsedNs = lastTime.map { (now - $0) * 1_000_000_000 } ?? 0
        scanGeneration &+= 1
        current.removeAll(keepingCapacity: true)
        rows.reserveCapacity(max(64, previous.count))
        let receive: TickerProcessCallback = { meta, namePtr, nameLen, context in
            guard let meta, let namePtr, nameLen > 0, let context else { return }
            let scanner = Unmanaged<ProcessScanner>.fromOpaque(context).takeUnretainedValue()
            scanner.append(meta, name: UnsafeBufferPointer(start: namePtr, count: nameLen))
        }
        let rc = ticker_processes_scan(receive, Unmanaged.passUnretained(self).toOpaque())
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
        let pid = Int32(truncatingIfNeeded: meta[0]), start = meta[1], cpuNs = meta[2], resident = meta[3]
        let id = ProcessRow.ID(pid: pid, start: start)
        let prior = previous[id]
        let cpu: Double
        if elapsedNs > 0, let prior, cpuNs >= prior.cpuNs {
            cpu = min(Self.maxCPU, 100 * Double(cpuNs - prior.cpuNs) / elapsedNs)
        } else {
            cpu = 0
        }
        let memoryBytes: UInt64
        if let prior,
           cpuNs == prior.cpuNs,
           resident == prior.residentBytes,
           (UInt8(truncatingIfNeeded: pid) & 7) != (scanGeneration & 7) {
            memoryBytes = prior.memoryBytes
        } else {
            let footprint = ticker_process_footprint(pid)
            memoryBytes = footprint > 0 ? footprint : resident
        }
        let internedName: String
        if let cached = prior?.name, cached.utf8.elementsEqual(name) {
            internedName = cached
        } else {
            internedName = String(decoding: name, as: UTF8.self)
        }
        current[id] = Sample(cpuNs: cpuNs, residentBytes: resident, memoryBytes: memoryBytes, name: internedName)
        rows.append(ProcessRow(pid: pid, start: start, name: internedName,
                               cpuPercent: cpu, memoryBytes: memoryBytes, threads: Int(truncatingIfNeeded: meta[4])))
    }

    static func resolvePath(pid: Int32, start: UInt64) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buf in
            guard let base = buf.baseAddress else { return "" }
            base[0] = 0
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
