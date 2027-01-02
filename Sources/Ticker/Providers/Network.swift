import Darwin
import Foundation
import SystemConfiguration
import os

struct WiFiLinkInfo: Equatable, Sendable {
    let interface: String
    let rssi: Int?
    let noise: Int?
    let txRateMbps: Double?
    let channel: Int
    let bandCode: Int   // 1 = 2.4 GHz, 2 = 5 GHz, 3 = 6 GHz
    let widthCode: Int  // 1 = 20, 2 = 40, 3 = 80, 4 = 160, 5 = 320 (or CWChannelWidth enum)
    let phyCode: Int    // 4 = 11n, 5 = 11ac, 6 = 11ax, 7 = 11be

    var snr: Int? {
        guard let rssi, let noise, rssi >= noise else { return nil }
        return rssi - noise
    }

    var bandLabel: String {
        switch bandCode {
        case 1: return "2.4 GHz"
        case 2: return "5 GHz"
        case 3: return "6 GHz"
        default: return ""
        }
    }

    var widthMHz: Int {
        switch widthCode {
        case 1: return 20
        case 2: return 40
        case 3: return 80
        case 4: return 160
        case 5: return 320
        default: return 0
        }
    }

    var phyLabel: String {
        switch phyCode {
        case 7: return "Wi-Fi 7"
        case 6: return "Wi-Fi 6"
        case 5: return "Wi-Fi 5"
        case 4: return "Wi-Fi 4"
        default: return "Wi-Fi"
        }
    }

    var compactSummary: String {
        var parts = [phyLabel]
        if !bandLabel.isEmpty { parts.append(bandLabel) }
        if widthMHz > 0 { parts.append("\(widthMHz) MHz") }
        if let txRateMbps { parts.append("\(Int(txRateMbps.rounded())) Mbps") }
        if let rssi { parts.append("\(rssi) dBm") }
        return parts.joined(separator: " · ")
    }
}

struct ActiveNetworkInfo: Equatable {
    let interface: String
    let ip: String
    let vpnActive: Bool
    var wifi: WiFiLinkInfo? = nil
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
            } else if count >= 4 && b0 == 0x61 && ptr[1] == 0x6e && ptr[2] == 0x70 && ptr[3] == 0x69 {
                return nil // "anpi"
            } else if count >= 3 && b0 == 0x61 && ptr[1] == 0x70 && ptr[2] == 0x31 {
                return nil // "ap1"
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
    private var lastWiFiCheck = -Double.infinity
    private var cachedWiFi: WiFiLinkInfo?

    // Lazily load CoreWLAN at runtime (no extra linked framework, zero Location permission prompt).
    private static let wifiClientClass: NSObject.Type? = {
        guard dlopen("/System/Library/Frameworks/CoreWLAN.framework/CoreWLAN", RTLD_LAZY) != nil else { return nil }
        return NSClassFromString("CWWiFiClient") as? NSObject.Type
    }()
    private static let selSharedWiFiClient = NSSelectorFromString("sharedWiFiClient")
    private static let selInterface = NSSelectorFromString("interface")
    private static let selWlanChannel = NSSelectorFromString("wlanChannel")

    private static let radio = OSAllocatedUnfairLock(initialState: (at: -Double.infinity, info: Optional<WiFiLinkInfo>.none))

    static func currentWiFiInfo() -> WiFiLinkInfo? {
        radio.withLock { cache in
            let now = MetricsStore.monotonicNow()
            if now - cache.at >= 4.9 {
                cache = (now, autoreleasepool { readWiFiInfo() })
            }
            return cache.info
        }
    }

    @inline(never)
    private static func readWiFiInfo() -> WiFiLinkInfo? {
        guard let cls = wifiClientClass,
              cls.responds(to: selSharedWiFiClient),
              let client = cls.perform(selSharedWiFiClient)?.takeUnretainedValue() as? NSObject,
              client.responds(to: selInterface),
              let iface = client.perform(selInterface)?.takeUnretainedValue() as? NSObject else {
            return nil
        }
        let rssi = (iface.value(forKey: "rssiValue") as? NSNumber)?.intValue ?? 0
        let noise = (iface.value(forKey: "noiseMeasurement") as? NSNumber)?.intValue ?? 0
        let tx = (iface.value(forKey: "transmitRate") as? NSNumber)?.doubleValue ?? 0
        let signal = (-127 ... -1).contains(rssi) ? rssi : nil
        let floor = (-127 ... -1).contains(noise) ? noise : nil
        let rate = tx.isFinite && tx > 0 && tx <= 1_000_000 ? tx : nil
        guard signal != nil || rate != nil else { return nil }
        let name = (iface.value(forKey: "interfaceName") as? String) ?? "en0"
        let phy = (iface.value(forKey: "activePHYMode") as? NSNumber)?.intValue ?? 0
        var chNum = 0, band = 0, width = 0
        if iface.responds(to: selWlanChannel),
           let ch = iface.perform(selWlanChannel)?.takeUnretainedValue() as? NSObject {
            chNum = (ch.value(forKey: "channelNumber") as? NSNumber)?.intValue ?? 0
            band = (ch.value(forKey: "channelBand") as? NSNumber)?.intValue ?? 0
            width = (ch.value(forKey: "channelWidth") as? NSNumber)?.intValue ?? 0
        }
        return WiFiLinkInfo(
            interface: name,
            rssi: signal,
            noise: floor,
            txRateMbps: rate,
            channel: chNum,
            bandCode: band,
            widthCode: width,
            phyCode: phy
        )
    }

    private mutating func sampleWiFi(into values: inout [String: Double], at now: Double, cadence: Double, fast: Bool) {
        let interval = (fast ? 5.0 : 15.0) * max(1, cadence)
        if lastWiFiCheck == -.infinity || now - lastWiFiCheck >= interval - 0.1 {
            lastWiFiCheck = now
            cachedWiFi = Self.currentWiFiInfo()
        }
        guard let wifi = cachedWiFi else { return }
        if let rssi = wifi.rssi { values["wifi.rssi"] = Double(rssi) }
        if let noise = wifi.noise { values["wifi.noise"] = Double(noise) }
        if let snr = wifi.snr { values["wifi.snr"] = Double(snr) }
        if let tx = wifi.txRateMbps { values["wifi.rate"] = tx }
        if wifi.channel > 0 { values["wifi.channel"] = Double(wifi.channel) }
        if wifi.widthMHz > 0 { values["wifi.width"] = Double(wifi.widthMHz) }
        if (1...3).contains(wifi.bandCode) { values["wifi.band"] = wifi.bandCode == 1 ? 2.4 : (wifi.bandCode == 2 ? 5.0 : 6.0) }
        if wifi.phyCode > 0 { values["wifi.phy"] = Double(wifi.phyCode) }
    }

    mutating func resetDelta() {
        previous.removeAll(keepingCapacity: true)
        lastTime = nil
        cachedDown = nil
        cachedUp = nil
        lastWiFiCheck = -.infinity
    }

    mutating func sample(into values: inout [String: Double], at now: Double, cadence: Double = 1, fastNetwork: Bool = true, queryWiFi: Bool = true) {
        if queryWiFi {
            sampleWiFi(into: &values, at: now, cadence: cadence, fast: fastNetwork)
        }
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
                let hdr = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msglen = Int(hdr.ifm_msglen)
                guard msglen > 0, offset + msglen <= len else { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, offset + msgStride + dlNameOffset <= len {
                    let msg2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if (msg2.ifm_flags & IFF_UP) != 0 {
                        let sdlOffset = offset + msgStride
                        let sdl = raw.loadUnaligned(fromByteOffset: sdlOffset, as: sockaddr_dl.self)
                        let nlen = Int(sdl.sdl_nlen)
                        if sdl.sdl_family == UInt8(AF_LINK), nlen > 0,
                           sdlOffset + dlNameOffset + nlen <= len {
                            let namePtr = base.advanced(by: sdlOffset + dlNameOffset).assumingMemoryBound(to: UInt8.self)
                            if let key = InterfaceKey(namePtr, count: nlen) {
                                let counters = Counters(received: msg2.ifm_data.ifi_ibytes, sent: msg2.ifm_data.ifi_obytes)
                                current[key] = counters
                                if let old = previous[key] {
                                    if counters.received >= old.received {
                                        received &+= counters.received - old.received
                                    }
                                    if counters.sent >= old.sent {
                                        sent &+= counters.sent - old.sent
                                    }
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

    private static func primaryRoutedInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "com.ticker.net" as CFString, nil, nil) else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let iface = dict["PrimaryInterface"] as? String, !iface.isEmpty {
                return iface
            }
        }
        return nil
    }

    /// On-demand lookup called only while the Network card is expanded in the panel.
    static func activeInterfaceInfo() -> ActiveNetworkInfo? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }

        let primaryName = primaryRoutedInterface()
        var best: (priority: Int, name: String, ip: String)?
        var vpnActive = false
        var ipBuf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        var cursor = head
        while let pointer = cursor {
            let entry = pointer.pointee
            cursor = entry.ifa_next
            guard let addr = entry.ifa_addr, let rawName = entry.ifa_name else { continue }
            let flags = Int32(entry.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }

            let isVPN = cStringHasPrefix(rawName, "utun") || cStringHasPrefix(rawName, "ipsec") || cStringHasPrefix(rawName, "ppp")
            if !isVPN && (cStringHasPrefix(rawName, "awdl") || cStringHasPrefix(rawName, "llw")
                || cStringHasPrefix(rawName, "bridge") || cStringHasPrefix(rawName, "anpi")
                || cStringHasPrefix(rawName, "ap1")) {
                continue
            }

            let ipText: String?
            if family == AF_INET {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                // Skip 0.0.0.0 and link-local 169.254.0.0/16 (little-endian: 0xFEA9) before string formatting.
                if sin.s_addr == 0 || (sin.s_addr & 0xFFFF) == 0xFEA9 { continue }
                ipText = inet_ntop(AF_INET, &sin, &ipBuf, socklen_t(ipBuf.count)) != nil ? String(cString: ipBuf) : nil
            } else {
                var sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                // Skip link-local fe80::/10 and unspecified ::
                let b0 = sin6.__u6_addr.__u6_addr8.0
                let b1 = sin6.__u6_addr.__u6_addr8.1
                let isLinkLocal = b0 == 0xFE && (b1 & 0xC0) == 0x80
                if isLinkLocal { continue }
                let formatted = inet_ntop(AF_INET6, &sin6, &ipBuf, socklen_t(ipBuf.count)) != nil ? String(cString: ipBuf) : nil
                ipText = (formatted == "::") ? nil : formatted
            }
            guard let ip = ipText else { continue }
            if isVPN {
                vpnActive = true
                continue
            }
            let name = String(cString: rawName)
            let familyPenalty = family == AF_INET ? 0 : 10
            let basePriority: Int
            if let primaryName, name == primaryName {
                basePriority = 0
            } else if rawName[0] == 101 && rawName[1] == 110 { // "en"
                basePriority = (rawName[2] == 48 && rawName[3] == 0) ? 1 : 2
            } else {
                basePriority = 3
            }
            let priority = basePriority + familyPenalty
            if let existing = best, priority >= existing.priority { continue }
            best = (priority, name, ip)
        }
        guard let best else { return nil }
        let wifi = currentWiFiInfo()
        let attachedWiFi = (wifi?.interface == best.name) ? wifi : nil
        return ActiveNetworkInfo(interface: best.name, ip: best.ip, vpnActive: vpnActive, wifi: attachedWiFi)
    }
}
