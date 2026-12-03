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
    private static let maxCPU = Double(ProcessInfo.processInfo.processorCount) * 100
    private var previous: [ProcessRow.ID: UInt64] = [:]
    private var current: [ProcessRow.ID: UInt64] = [:]
    private var rows: [ProcessRow] = []
    private var lastTime: Double?
    private var elapsedNs = 0.0

    var hasBaseline: Bool { lastTime != nil }

    func reset() {
        previous = [:]
        current = [:]
        lastTime = nil
    }

    func scan(now: Double) -> [ProcessRow]? {
        elapsedNs = lastTime.map { (now - $0) * 1_000_000_000 } ?? 0
        current.removeAll(keepingCapacity: true)
        rows.reserveCapacity(max(64, previous.count))
        let receive: TickerProcessCallback = { meta, namePtr, nameLen, context in
            guard let meta, let namePtr, nameLen > 0, let context else { return }
            let scanner = Unmanaged<ProcessScanner>.fromOpaque(context).takeUnretainedValue()
            scanner.append(meta, name: UnsafeBufferPointer(start: namePtr, count: nameLen))
        }
        let rc = ticker_processes_scan(receive, Unmanaged.passUnretained(self).toOpaque())
        let result = rows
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
        let pid = Int32(truncatingIfNeeded: meta[0]), start = meta[1], cpuNs = meta[2]
        let id = ProcessRow.ID(pid: pid, start: start)
        current[id] = cpuNs
        let cpu: Double
        if elapsedNs > 0, let prev = previous[id], cpuNs >= prev {
            cpu = min(Self.maxCPU, 100 * Double(cpuNs - prev) / elapsedNs)
        } else {
            cpu = 0
        }
        rows.append(ProcessRow(pid: pid, start: start, name: String(decoding: name, as: UTF8.self),
                               cpuPercent: cpu, memoryBytes: meta[3], threads: Int(truncatingIfNeeded: meta[4])))
    }

    static func resolvePath(pid: Int32, start: UInt64) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard ticker_process_path(pid, start, &buffer, buffer.count) == 0, buffer[0] != 0 else { return "" }
        return String(cString: buffer)
    }
}
