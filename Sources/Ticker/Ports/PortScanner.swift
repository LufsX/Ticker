import Darwin
import Foundation

final class PortScanner {
    private static func tcpStateName(_ code: Int) -> String? {
        switch code {
        case 0: return "CLOSED"
        case 1: return "LISTEN"
        case 2: return "SYN_SENT"
        case 3: return "SYN_RECEIVED"
        case 4: return "ESTABLISHED"
        case 5: return "CLOSE_WAIT"
        case 6: return "FIN_WAIT_1"
        case 7: return "CLOSING"
        case 8: return "LAST_ACK"
        case 9: return "FIN_WAIT_2"
        case 10: return "TIME_WAIT"
        default: return nil
        }
    }

    private struct CachedProc {
        let name: String
        let path: String
    }

    private struct ScanContext {
        var rows: [PortRow] = []
        var lastPID: Int32 = -1
        var lastStart: UInt64 = 0
        var lastName = ""
        var lastPath = ""
        var previousProcs: [ProcessRow.ID: CachedProc]
        var seenProcs: [ProcessRow.ID: CachedProc] = [:]
    }

    private var procCache: [ProcessRow.ID: CachedProc] = [:]
    private var handle: UnsafeMutableRawPointer?

    deinit { ticker_port_scanner_destroy(handle) }

    func scan(pid: Int32 = 0) -> [PortRow] {
        scanResult(pid: pid, strict: false).rows
    }

    func scanResult(pid: Int32 = 0, strict: Bool = true) -> (rows: [PortRow], error: Int32) {
        var ctx = ScanContext(previousProcs: procCache)
        ctx.rows.reserveCapacity(64)
        ctx.seenProcs.reserveCapacity(min(procCache.count, 128))
        let receive: TickerPortCallback = { meta, ptrs, lens, context in
            guard let meta, let ptrs, let lens, let context else { return }
            let statePtr = context.assumingMemoryBound(to: ScanContext.self)
            func str(_ index: Int) -> String {
                guard let base = ptrs[index], lens[index] > 0 else { return "" }
                return String(decoding: UnsafeBufferPointer(start: base, count: lens[index]), as: UTF8.self)
            }
            let pid = Int32(truncatingIfNeeded: meta[0])
            let start = meta[1]
            // Reuse heap Strings across sockets of the same process and across scans.
            if statePtr.pointee.lastPID != pid || statePtr.pointee.lastStart != start {
                statePtr.pointee.lastPID = pid
                statePtr.pointee.lastStart = start
                let key = ProcessRow.ID(pid: pid, start: start)
                if let cached = statePtr.pointee.previousProcs[key] {
                    statePtr.pointee.lastName = cached.name
                    statePtr.pointee.lastPath = cached.path
                    statePtr.pointee.seenProcs[key] = cached
                } else {
                    let name = str(0)
                    let scannedPath = str(1)
                    let path = scannedPath.isEmpty ? ProcessScanner.resolvePath(pid: pid, start: start) : scannedPath
                    statePtr.pointee.lastName = name
                    statePtr.pointee.lastPath = path
                    statePtr.pointee.seenProcs[key] = CachedProc(name: name, path: path)
                }
            }
            let uid = UInt32(truncatingIfNeeded: meta[2])
            let proto = Int32(truncatingIfNeeded: meta[5])
            let stateCode = Int(Int64(bitPattern: meta[6]))
            let localPort = Int(meta[7])
            let remotePort = Int(meta[8])
            let tcp = proto == IPPROTO_TCP
            let state = (tcp ? PortScanner.tcpStateName(stateCode) : nil) ?? (remotePort == 0 ? "BOUND" : "CONNECTED")
            let row = PortRow(pid: pid, start: start, uid: uid, name: statePtr.pointee.lastName, path: statePtr.pointee.lastPath, localAddress: str(2), localPort: localPort, remoteAddress: str(3), remotePort: remotePort, transport: tcp ? "TCP" : "UDP", state: state)
            statePtr.pointee.rows.append(row)
        }
        if !strict && pid == 0 && handle == nil { handle = ticker_port_scanner_create() }
        let result: Int32 = withUnsafeMutablePointer(to: &ctx) { ctxPtr in
            if strict { return ticker_ports_scan_strict(pid, receive, ctxPtr) }
            if let handle {
                return ticker_port_scanner_scan(handle, pid, receive, ctxPtr)
            }
            return ticker_ports_scan(pid, receive, ctxPtr)
        }
        if !strict && result != 0 { NSLog("Ticker port scan: %@", String(cString: strerror(result))) }
        if pid == 0 { procCache = ctx.seenProcs }
        ctx.rows.sort { lhs, rhs in
            if lhs.localPort != rhs.localPort { return lhs.localPort < rhs.localPort }
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            if lhs.transport != rhs.transport { return lhs.transport == "TCP" }
            if lhs.remoteAddress != rhs.remoteAddress {
                return lhs.remoteAddress.utf8.lexicographicallyPrecedes(rhs.remoteAddress.utf8)
            }
            return lhs.remotePort < rhs.remotePort
        }
        return (ctx.rows, result)
    }
    static func listeningPorts(for id: ProcessRow.ID) -> [PortRow] {
        guard id.pid > 0 else { return [] }
        let rows = PortScanner().scan(pid: id.pid)
        var seen = Set<String>()
        return rows.filter { row in
            guard row.start == id.start, row.localPort > 0,
                  row.state == "LISTEN" || row.state == "BOUND" else { return false }
            let scope = Self.bindScope(for: row.localAddress)
            return seen.insert("\(row.transport):\(row.localPort):\(scope)").inserted
        }
    }
    static func bindScope(for address: String) -> String {
        switch address {
        case "127.0.0.1", "::1": return "localhost"
        case "", "*", "0.0.0.0", "::": return "*"
        default: return address
        }
    }
}
