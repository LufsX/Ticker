import Darwin
import Foundation

enum PortScanner {
    private static let states = ["CLOSED", "LISTEN", "SYN_SENT", "SYN_RECEIVED", "ESTABLISHED", "CLOSE_WAIT", "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT"]

    private struct ScanContext {
        var rows: [PortRow] = []
        var seen = Set<PortRow.ID>()
        var lastPID: Int32 = -1
        var lastStart: UInt64 = 0
        var lastName = ""
        var lastPath = ""
    }

    static func scan(pid: Int32 = 0) -> [PortRow] {
        var ctx = ScanContext()
        ctx.rows.reserveCapacity(64)
        ctx.seen.reserveCapacity(64)
        let receive: TickerPortCallback = { meta, ptrs, lens, context in
            guard let meta, let ptrs, let lens, let context else { return }
            let statePtr = context.assumingMemoryBound(to: ScanContext.self)
            func str(_ index: Int) -> String {
                guard let base = ptrs[index], lens[index] > 0 else { return "" }
                return String(decoding: UnsafeBufferPointer(start: base, count: lens[index]), as: UTF8.self)
            }
            let pid = Int32(truncatingIfNeeded: meta[0])
            let start = meta[1]
            // Reuse heap Strings across multiple sockets belonging to the same process.
            if statePtr.pointee.lastPID != pid || statePtr.pointee.lastStart != start {
                statePtr.pointee.lastPID = pid
                statePtr.pointee.lastStart = start
                statePtr.pointee.lastName = str(0)
                statePtr.pointee.lastPath = str(1)
            }
            let uid = UInt32(truncatingIfNeeded: meta[2])
            let proto = Int32(truncatingIfNeeded: meta[5])
            let stateCode = Int(Int64(bitPattern: meta[6]))
            let localPort = Int(meta[7])
            let remotePort = Int(meta[8])
            let tcp = proto == IPPROTO_TCP
            let state = tcp && PortScanner.states.indices.contains(stateCode) ? PortScanner.states[stateCode] : (remotePort == 0 ? "BOUND" : "CONNECTED")
            let row = PortRow(pid: pid, start: start, uid: uid, name: statePtr.pointee.lastName, path: statePtr.pointee.lastPath, localAddress: str(2), localPort: localPort, remoteAddress: str(3), remotePort: remotePort, transport: tcp ? "TCP" : "UDP", state: state)
            if statePtr.pointee.seen.insert(row.id).inserted {
                statePtr.pointee.rows.append(row)
            }
        }
        let result = withUnsafeMutablePointer(to: &ctx) { ticker_ports_scan(pid, receive, $0) }
        if result != 0 { NSLog("Ticker port scan: %@", String(cString: strerror(result))) }
        ctx.rows.sort {
            ($0.localPort, $0.pid, $0.transport, $0.remoteAddress, $0.remotePort) < ($1.localPort, $1.pid, $1.transport, $1.remoteAddress, $1.remotePort)
        }
        return ctx.rows
    }
}
