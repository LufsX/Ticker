import Darwin
import Foundation

struct ActiveNetworkInfo: Equatable {
    let interface: String
    let ip: String
    let vpnActive: Bool
}

struct NetworkProvider {
    private struct Counters { let received: UInt32, sent: UInt32 }
    private var previous: [String: Counters] = [:]
    private var current: [String: Counters] = [:]
    private var lastTime: Double?
    private var sessionReceived: UInt64 = 0
    private var sessionSent: UInt64 = 0

    mutating func resetDelta() {
        previous.removeAll(keepingCapacity: true)
        lastTime = nil
    }

    mutating func sample(into values: inout [String: Double]) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }
        let now = ProcessInfo.processInfo.systemUptime
        current.removeAll(keepingCapacity: true)
        var received: UInt64 = 0, sent: UInt64 = 0
        var cursor = head
        while let pointer = cursor {
            let entry = pointer.pointee
            cursor = entry.ifa_next
            guard entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let raw = entry.ifa_data else { continue }
            let name = String(cString: entry.ifa_name)
            guard !["lo", "utun", "awdl", "bridge", "llw"].contains(where: name.hasPrefix) else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            let counters = Counters(received: data.ifi_ibytes, sent: data.ifi_obytes)
            current[name] = counters
            if let old = previous[name] {
                received += UInt64(counters.received &- old.received)
                sent += UInt64(counters.sent &- old.sent)
            }
        }
        swap(&previous, &current)
        defer { lastTime = now }
        guard let lastTime, now > lastTime else {
            values["net.sessionDown"] = Double(sessionReceived)
            values["net.sessionUp"] = Double(sessionSent)
            return
        }
        sessionReceived &+= received
        sessionSent &+= sent
        values["net.down"] = Double(received) / (now - lastTime)
        values["net.up"] = Double(sent) / (now - lastTime)
        values["net.sessionDown"] = Double(sessionReceived)
        values["net.sessionUp"] = Double(sessionSent)
    }

    /// On-demand lookup called only while the Network card is expanded in the panel.
    static func activeInterfaceInfo() -> ActiveNetworkInfo? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }

        var best: (priority: Int, name: String, ip: String)?
        var vpnActive = false
        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var cursor = head
        while let pointer = cursor {
            let entry = pointer.pointee
            cursor = entry.ifa_next
            guard let addr = entry.ifa_addr else { continue }
            let flags = Int32(entry.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard inet_ntop(AF_INET, &sin, &ipBuf, socklen_t(ipBuf.count)) != nil else { continue }
            let ip = String(cString: ipBuf)
            if ip.hasPrefix("169.254.") || ip == "0.0.0.0" { continue }
            if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                vpnActive = true
                continue
            }
            if ["awdl", "llw", "bridge", "anpi"].contains(where: name.hasPrefix) { continue }
            let priority = name == "en0" ? 0 : (name.hasPrefix("en") ? 1 : 2)
            if best == nil || priority < best!.priority {
                best = (priority, name, ip)
            }
        }
        guard let best else { return nil }
        return ActiveNetworkInfo(interface: best.name, ip: best.ip, vpnActive: vpnActive)
    }
}
