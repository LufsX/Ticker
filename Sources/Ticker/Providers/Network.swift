import Darwin
import Foundation

struct ActiveNetworkInfo: Equatable {
    let interface: String
    let ip: String
    let vpnActive: Bool
}

struct NetworkProvider {
    private struct InterfaceKey: Hashable {
        let lo: UInt64
        let hi: UInt64

        init?(_ ptr: UnsafePointer<UInt8>, count: Int) {
            guard count > 0 else { return nil }
            let b0 = ptr[0]
            if b0 == 0x6c { // 'l'
                if count >= 2 && ptr[1] == 0x6f { return nil } // "lo"
                if count >= 3 && ptr[1] == 0x6c && ptr[2] == 0x77 { return nil } // "llw"
            } else if count >= 4 && b0 == 0x75 && ptr[1] == 0x74 && ptr[2] == 0x75 && ptr[3] == 0x6e {
                return nil // "utun"
            } else if count >= 4 && b0 == 0x61 && ptr[1] == 0x77 && ptr[2] == 0x64 && ptr[3] == 0x6c {
                return nil // "awdl"
            } else if count >= 6 && b0 == 0x62 && ptr[1] == 0x72 && ptr[2] == 0x69 && ptr[3] == 0x64 && ptr[4] == 0x67 && ptr[5] == 0x65 {
                return nil // "bridge"
            }
            var raw: (UInt64, UInt64) = (0, 0)
            let n = min(16, count)
            withUnsafeMutableBytes(of: &raw) { dst in
                for i in 0..<n { dst[i] = ptr[i] }
            }
            self.lo = raw.0
            self.hi = raw.1
        }
    }

    private struct Counters { let received: UInt64, sent: UInt64 }
    private var previous: [InterfaceKey: Counters] = [:]
    private var current: [InterfaceKey: Counters] = [:]
    private var routeBuffer: ContiguousArray<UInt8> = []
    private var lastTime: Double?
    private var sessionReceived: UInt64 = 0
    private var sessionSent: UInt64 = 0
    private var cachedDown: Double?
    private var cachedUp: Double?

    mutating func resetDelta() {
        previous.removeAll(keepingCapacity: true)
        lastTime = nil
        cachedDown = nil
        cachedUp = nil
    }

    mutating func sample(into values: inout [String: Double], at now: Double, cadence: Double = 1, fastNetwork: Bool = true) {
        let slowInterval = 10.0 * max(1, cadence)
        if !fastNetwork, let lastTime, now - lastTime < slowInterval - 0.1 {
            if let down = cachedDown { values["net.down"] = down }
            if let up = cachedUp { values["net.up"] = up }
            values["net.sessionDown"] = Double(sessionReceived)
            values["net.sessionUp"] = Double(sessionSent)
            return
        }
        var mib: (Int32, Int32, Int32, Int32, Int32, Int32) = (CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)
        if routeBuffer.isEmpty { routeBuffer = ContiguousArray(repeating: 0, count: 16384) }
        var len = routeBuffer.count
        let rc: Int32 = withUnsafeMutablePointer(to: &mib) { mibPtr in
            mibPtr.withMemoryRebound(to: Int32.self, capacity: 6) { mibArr in
                var status = routeBuffer.withUnsafeMutableBytes { buf in
                    sysctl(mibArr, 6, buf.baseAddress, &len, nil, 0)
                }
                if status != 0 && errno == ENOMEM {
                    var needed = 0
                    if sysctl(mibArr, 6, nil, &needed, nil, 0) == 0 && needed > 0 {
                        routeBuffer = ContiguousArray(repeating: 0, count: needed + 2048)
                        len = routeBuffer.count
                        status = routeBuffer.withUnsafeMutableBytes { buf in
                            sysctl(mibArr, 6, buf.baseAddress, &len, nil, 0)
                        }
                    }
                }
                return status
            }
        }
        guard rc == 0, len > 0 else { return }
        current.removeAll(keepingCapacity: true)
        var received: UInt64 = 0, sent: UInt64 = 0
        let msgStride = MemoryLayout<if_msghdr2>.stride
        let dlNameOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8
        routeBuffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= len {
                let hdr = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr.self).pointee
                let msglen = Int(hdr.ifm_msglen)
                guard msglen > 0, offset + msglen <= len else { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, offset + msgStride + dlNameOffset <= len {
                    let msg2 = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr2.self).pointee
                    if (msg2.ifm_flags & IFF_UP) != 0 {
                        let sdlPtr = base.advanced(by: offset + msgStride)
                        let sdl = sdlPtr.assumingMemoryBound(to: sockaddr_dl.self).pointee
                        let nlen = Int(sdl.sdl_nlen)
                        if sdl.sdl_family == UInt8(AF_LINK), nlen > 0,
                           offset + msgStride + dlNameOffset + nlen <= len {
                            let namePtr = sdlPtr.advanced(by: dlNameOffset).assumingMemoryBound(to: UInt8.self)
                            if let key = InterfaceKey(namePtr, count: nlen) {
                                let counters = Counters(received: msg2.ifm_data.ifi_ibytes, sent: msg2.ifm_data.ifi_obytes)
                                current[key] = counters
                                if let old = previous[key],
                                   counters.received >= old.received, counters.sent >= old.sent {
                                    received &+= counters.received - old.received
                                    sent &+= counters.sent - old.sent
                                }
                            }
                        }
                    }
                }
                offset += msglen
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
        let down = Double(received) / (now - lastTime)
        let up = Double(sent) / (now - lastTime)
        cachedDown = down
        cachedUp = up
        values["net.down"] = down
        values["net.up"] = up
        values["net.sessionDown"] = Double(sessionReceived)
        values["net.sessionUp"] = Double(sessionSent)
    }

    @inline(__always)
    private static func cStringHasPrefix(_ ptr: UnsafePointer<CChar>, _ prefix: StaticString) -> Bool {
        prefix.withUTF8Buffer { buf in
            for i in 0..<buf.count {
                if UInt8(bitPattern: ptr[i]) != buf[i] { return false }
            }
            return true
        }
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
            guard let addr = entry.ifa_addr, let rawName = entry.ifa_name else { continue }
            let flags = Int32(entry.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            // Skip 0.0.0.0 and link-local 169.254.0.0/16 (little-endian: 0xFEA9) before string formatting.
            if sin.s_addr == 0 || (sin.s_addr & 0xFFFF) == 0xFEA9 { continue }
            if cStringHasPrefix(rawName, "utun") || cStringHasPrefix(rawName, "ipsec") || cStringHasPrefix(rawName, "ppp") {
                vpnActive = true
                continue
            }
            if cStringHasPrefix(rawName, "awdl") || cStringHasPrefix(rawName, "llw")
                || cStringHasPrefix(rawName, "bridge") || cStringHasPrefix(rawName, "anpi") {
                continue
            }
            let priority: Int
            if rawName[0] == 101 && rawName[1] == 110 { // "en"
                priority = (rawName[2] == 48 && rawName[3] == 0) ? 0 : 1 // "en0" vs "en*"
            } else {
                priority = 2
            }
            if let existing = best, priority >= existing.priority { continue }
            guard inet_ntop(AF_INET, &sin, &ipBuf, socklen_t(ipBuf.count)) != nil else { continue }
            best = (priority, String(cString: rawName), String(cString: ipBuf))
        }
        guard let best else { return nil }
        return ActiveNetworkInfo(interface: best.name, ip: best.ip, vpnActive: vpnActive)
    }
}
