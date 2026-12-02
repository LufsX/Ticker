import Darwin
import Foundation

struct NetworkProvider {
    private struct Counters { let received: UInt32, sent: UInt32 }
    private var previous: [String: Counters] = [:]
    private var lastTime: Double?
    mutating func sample(into values: inout [String: Double]) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }
        let now = ProcessInfo.processInfo.systemUptime
        var current: [String: Counters] = [:]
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
        previous = current
        defer { lastTime = now }
        guard let lastTime, now > lastTime else { return }
        values["net.down"] = Double(received) / (now - lastTime)
        values["net.up"] = Double(sent) / (now - lastTime)
    }
}
