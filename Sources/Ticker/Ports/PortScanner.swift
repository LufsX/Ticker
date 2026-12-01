import Darwin
import Foundation
import TickerHardware

enum PortScanner {
    private static let states = ["CLOSED", "LISTEN", "SYN_SENT", "SYN_RECEIVED", "ESTABLISHED", "CLOSE_WAIT", "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT"]
    static func scan(pid: Int32 = 0) -> [PortRow] {
        var rows: [PortRow] = []
        let receive: TickerPortCallback = { pointer, context in
            guard let c = pointer?.pointee, let context else { return }
            let tcp = c.protocol == IPPROTO_TCP
            let state = tcp && PortScanner.states.indices.contains(Int(c.state)) ? PortScanner.states[Int(c.state)] : (c.remotePort == 0 ? "BOUND" : "CONNECTED")
            let row = PortRow(pid: c.pid, start: c.startTime, uid: c.uid, name: String(cString: c.name), path: String(cString: c.path), localAddress: String(cString: c.localAddress), localPort: Int(c.localPort), remoteAddress: String(cString: c.remoteAddress), remotePort: Int(c.remotePort), transport: tcp ? "TCP" : "UDP", state: state)
            context.assumingMemoryBound(to: [PortRow].self).pointee.append(row)
        }
        let result = withUnsafeMutablePointer(to: &rows) { ticker_ports_scan(pid, receive, $0) }
        if result != 0 { NSLog("Ticker port scan: %@", String(cString: strerror(result))) }
        var seen = Set<PortRow.ID>()
        return rows.filter { seen.insert($0.id).inserted }.sorted {
            ($0.localPort, $0.pid, $0.transport, $0.remoteAddress, $0.remotePort) < ($1.localPort, $1.pid, $1.transport, $1.remoteAddress, $1.remotePort)
        }
    }
}
