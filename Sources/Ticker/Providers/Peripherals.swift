import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import os

struct ThermalSensorReading: Identifiable, Equatable {
    let name: String
    let celsius: Double
    var id: String { name }
}

/// Owned by the expanded disclosure and accessed on the overview query queue.
final class OverviewThermalScanner {
    private var handle: UnsafeMutableRawPointer?
    private var readings: [String: Double] = [:]
    private var nameCache: [UInt: String] = [:]

    deinit { ticker_thermal_scan_close(handle) }

    func scan() -> [ThermalSensorReading] {
        if handle == nil {
            handle = ticker_thermal_scan_open()
            nameCache.removeAll(keepingCapacity: true)
        }
        guard let handle else { return [] }
        readings.removeAll(keepingCapacity: true)
        let callback: TickerSensorCallback = { namePtr, len, value, ctx in
            guard let namePtr, let ctx, len > 0, value.isFinite else { return }
            let scanner = Unmanaged<OverviewThermalScanner>.fromOpaque(ctx).takeUnretainedValue()
            let key = UInt(bitPattern: namePtr)
            let name: String
            if let cached = scanner.nameCache[key] {
                name = cached
            } else {
                let decoded = String(decoding: UnsafeBufferPointer(start: namePtr, count: len), as: UTF8.self)
                scanner.nameCache[key] = decoded
                name = decoded
            }
            let previous = scanner.readings[name] ?? value
            scanner.readings[name] = max(previous, value)
        }
        let count = ticker_thermal_scan_all(handle, callback, Unmanaged.passUnretained(self).toOpaque())
        if count <= 0 {
            // Reconnect next time if HID services disappeared during sleep or reconfiguration.
            ticker_thermal_scan_close(handle)
            self.handle = nil
            nameCache.removeAll(keepingCapacity: true)
        }
        var result: [ThermalSensorReading] = []
        result.reserveCapacity(readings.count)
        for (name, celsius) in readings {
            result.append(ThermalSensorReading(name: name, celsius: celsius))
        }
        tickerInsertionSort(&result) { lhs, rhs in
            if abs(lhs.celsius - rhs.celsius) >= 0.05 { return lhs.celsius > rhs.celsius }
            return lhs.name < rhs.name
        }
        return result
    }
}

struct MountedVolumeInfo: Identifiable, Equatable {
    let path: String
    let name: String
    let total: Double
    let available: Double
    let isInternal: Bool
    var id: String { path }

    var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(max((total - available) / total, 0), 1)
    }
}

struct BluetoothBatteryPart: Equatable {
    let label: String?
    let percent: Int
}

struct BluetoothDeviceBattery: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
    let parts: [BluetoothBatteryPart]

    var minPercent: Int { parts.reduce(100) { min($0, $1.percent) } }
}

/// On-demand hardware queries used exclusively while the Overview panel is open.
/// Never runs on the background sampling timer so idle CPU and RSS stay untouched.
enum OverviewExtras {
    @MainActor
    static func displaySummary() -> String? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        var parts: [String] = []
        let fps = screen.maximumFramesPerSecond
        if fps > 0 { parts.append("\(fps)Hz") }
        let edr = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        if edr > 1.5 { parts.append("HDR") }
        if NSScreen.screens.count > 1 {
            parts.append(L("%d 屏", NSScreen.screens.count))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func systemUptimeSeconds() -> Int {
        var bt = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bt, &size, nil, 0) == 0, bt.tv_sec > 0 else {
            return max(0, Int(ProcessInfo.processInfo.systemUptime.rounded()))
        }
        let boot = Double(bt.tv_sec) + Double(bt.tv_usec) / 1_000_000
        return max(0, Int((Date().timeIntervalSince1970 - boot).rounded()))
    }

    private static let baseVolumeKeys: [URLResourceKey] = [
        .volumeNameKey,
        .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey,
        .volumeIsInternalKey,
        .volumeIsReadOnlyKey
    ]
    private static let baseVolumeKeySet = Set(baseVolumeKeys)
    private static let importantAvailKeySet: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
    private static let importantAvailCache = OSAllocatedUnfairLock(initialState: [String: (checkedAt: Double, value: Double)]())

    /// Reads secondary mounted volumes (external SSDs, USB drives, extra partitions),
    /// skipping the root volume (shown in the main disk row) and read-only disk images.
    static func mountedSecondaryVolumes() -> [MountedVolumeInfo] {
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: baseVolumeKeys,
            options: [.skipHiddenVolumes]
        ) else { return [] }
        let now = ProcessInfo.processInfo.systemUptime
        var result: [MountedVolumeInfo] = []
        var activePaths = Set<String>()
        for url in urls where url.path != "/" {
            guard let rv = try? url.resourceValues(forKeys: baseVolumeKeySet),
                  rv.volumeIsReadOnly != true,
                  let total = rv.volumeTotalCapacity, total > 0 else { continue }
            let path = url.path
            activePaths.insert(path)
            // Only query CacheDelete (.volumeAvailableCapacityForImportantUsageKey) for writable
            // non-root volumes, cached for 60s per volume to avoid XPC churn.
            var importantAvail: Double? = importantAvailCache.withLock { cache in
                if let cached = cache[path], now - cached.checkedAt < 60.0 {
                    return cached.value
                }
                return nil
            }
            if importantAvail == nil {
                let fetched = (try? url.resourceValues(forKeys: importantAvailKeySet))?
                    .volumeAvailableCapacityForImportantUsage.map(Double.init) ?? 0
                importantAvail = fetched
                importantAvailCache.withLock { $0[path] = (now, fetched) }
            }
            // Non-APFS filesystems (ExFAT/FAT/NTFS) report 0 for ImportantUsage; fall back to standard capacity.
            let standardAvail = rv.volumeAvailableCapacity.map(Double.init) ?? 0
            let avail = (importantAvail ?? 0) > 0 ? (importantAvail ?? 0) : standardAvail
            let name = rv.volumeName ?? url.lastPathComponent
            result.append(MountedVolumeInfo(
                path: path,
                name: name,
                total: Double(total),
                available: min(Double(total), max(0, avail)),
                isInternal: rv.volumeIsInternal ?? false
            ))
        }
        let paths = activePaths
        importantAvailCache.withLock { cache in
            if cache.count > paths.count {
                cache = cache.filter { paths.contains($0.key) }
            }
        }
        tickerInsertionSort(&result) { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }

    enum BluetoothAuthState: Int {
        case notDetermined = 0
        case restricted = 1
        case denied = 2
        case allowed = 3
    }

    static let hasBluetoothUsageDescription: Bool = {
        Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }()
    private static let coreBluetoothHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/CoreBluetooth.framework/CoreBluetooth", RTLD_LAZY)
    }()
    private static let selAuthorization = NSSelectorFromString("authorization")

    /// Queries CoreBluetooth TCC authorization without instantiating a manager or triggering a system prompt.
    static var bluetoothAuthState: BluetoothAuthState {
        guard hasBluetoothUsageDescription,
              coreBluetoothHandle != nil,
              let cls = NSClassFromString("CBManager") as? NSObject.Type,
              cls.responds(to: selAuthorization),
              let imp = cls.method(for: selAuthorization) else {
            return .restricted
        }
        typealias AuthFn = @convention(c) (AnyObject, Selector) -> Int
        let fn = unsafeBitCast(imp, to: AuthFn.self)
        return BluetoothAuthState(rawValue: fn(cls, selAuthorization)) ?? .restricted
    }

    static var canRequestBluetoothAudioPermission: Bool {
        hasBluetoothUsageDescription && bluetoothAuthState == .notDetermined
    }

    static var needsBluetoothAuthorization: Bool {
        needsBluetoothAuthorization(for: bluetoothAuthState)
    }

    static func needsBluetoothAuthorization(for state: BluetoothAuthState) -> Bool {
        hasBluetoothUsageDescription && state != .allowed
    }

    @MainActor
    static func openBluetoothPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    // Lazily load IOBluetooth only once authorized or explicitly requested by the user.
    private static let bluetoothDeviceClass: NSObject.Type? = {
        guard hasBluetoothUsageDescription,
              dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY) != nil else {
            return nil
        }
        return NSClassFromString("IOBluetoothDevice") as? NSObject.Type
    }()
    private static let selPairedDevices = NSSelectorFromString("pairedDevices")
    private static let selIsConnected = NSSelectorFromString("isConnected")
    private static let selBatteryLeft = NSSelectorFromString("batteryPercentLeft")
    private static let selBatteryRight = NSSelectorFromString("batteryPercentRight")
    private static let selBatteryCase = NSSelectorFromString("batteryPercentCase")
    private static let selBatterySingle = NSSelectorFromString("batteryPercentSingle")
    private static let selBatteryCombined = NSSelectorFromString("batteryPercentCombined")

    /// Reads connected wireless / Bluetooth accessory batteries from IOKit HID and IOKit Power Sources
    /// (zero permission prompt), plus runtime-loaded IOBluetoothDevice ONLY when already authorized
    /// or explicitly requested by the user.
    static func scanBluetoothBatteries(requestPermission: Bool = false) -> [BluetoothDeviceBattery] {
        var byKey: [String: BluetoothDeviceBattery] = [:]
        var keyByLowerName: [String: String] = [:]

        func normalizeKey(address: String?, name: String) -> String {
            if let address, !address.isEmpty {
                return address.lowercased().replacingOccurrences(of: "-", with: ":")
            }
            return "name:\(name.lowercased())"
        }

        func upsert(address: String?, name: String, icon: String, parts: [BluetoothBatteryPart], overwrite: Bool) {
            let lowerName = name.lowercased()
            let key = normalizeKey(address: address, name: name)
            let targetKey: String
            if byKey[key] != nil {
                targetKey = key
            } else if let existingKey = keyByLowerName[lowerName] {
                if address != nil && existingKey.hasPrefix("name:") {
                    let prev = byKey.removeValue(forKey: existingKey)
                    if let prev { byKey[key] = prev }
                    keyByLowerName[lowerName] = key
                    targetKey = key
                } else {
                    targetKey = existingKey
                }
            } else {
                targetKey = key
            }
            if overwrite || byKey[targetKey] == nil || parts.count > (byKey[targetKey]?.parts.count ?? 0) {
                byKey[targetKey] = BluetoothDeviceBattery(id: targetKey, name: name, icon: icon, parts: parts)
            }
            keyByLowerName[lowerName] = targetKey
        }

        func inferIcon(name: String, major: Int = 0, minor: Int = 0) -> String {
            let low = name.lowercased()
            if low.contains("airpods pro") { return "airpodspro" }
            if low.contains("airpods max") { return "airpodsmax" }
            if low.contains("airpods") { return "airpods" }
            if tickerContainsAnyToken(low, "keyboard 键盘 keychron") { return "keyboard" }
            if tickerContainsAnyToken(low, "trackpad 触控板") { return "trackpad" }
            if tickerContainsAnyToken(low, "mouse 鼠标") { return "computermouse" }
            if tickerContainsAnyToken(low, "xbox dualsense controller gamepad") { return "gamecontroller" }
            if tickerContainsAnyToken(low, "buds headphone headset beats") || low.contains("sony wh") || low.contains("sony wf") { return "headphones" }
            if major == 4 { return "headphones" }
            if major == 5 {
                if (minor & 0x10) != 0 { return "keyboard" }
                if (minor & 0x20) != 0 { return "computermouse" }
                if minor == 1 || minor == 2 { return "gamecontroller" }
            }
            return "dot.radiowaves.left.and.right"
        }

        func regProp(_ svc: io_object_t, _ key: CFString) -> AnyObject? {
            IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }

        // 1. IOKit HID services (Magic accessories, BLE keyboards/mice/gamepads; zero permission prompt).
        for cls in ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver"] {
            var it: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(it) }
            while true {
                let svc = IOIteratorNext(it)
                guard svc != 0 else { break }
                defer { IOObjectRelease(svc) }
                guard let pct = (regProp(svc, "BatteryPercent" as CFString) as? NSNumber)?.intValue,
                      (0...100).contains(pct) else { continue }
                let transport = (regProp(svc, "Transport" as CFString) as? String) ?? ""
                if transport == "SPI" || transport == "Internal" { continue }
                let name = (regProp(svc, "Product" as CFString) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !name.isEmpty else { continue }
                let addr = regProp(svc, "DeviceAddress" as CFString) as? String
                upsert(address: addr, name: name, icon: inferIcon(name: name),
                       parts: [BluetoothBatteryPart(label: nil, percent: pct)], overwrite: true)
            }
        }

        // 2. IOKit Power Sources (external accessories & UPS; zero permission prompt).
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
                let type = desc[kIOPSTypeKey] as? String ?? ""
                if type == kIOPSInternalBatteryType { continue }
                guard let name = (desc[kIOPSNameKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                      let cur = (desc[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
                      let maxVal = (desc[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue, maxVal > 0 else { continue }
                let pct = min(100, max(0, Int((100 * cur / maxVal).rounded())))
                upsert(address: nil, name: name, icon: inferIcon(name: name),
                       parts: [BluetoothBatteryPart(label: nil, percent: pct)], overwrite: false)
            }
        }

        // 3. Runtime-loaded IOBluetooth (AirPods Left/Right/Case & Bluetooth audio headsets).
        // Never triggers a TCC prompt automatically: runs only when already authorized or explicitly requested.
        if (requestPermission || bluetoothAuthState == .allowed),
           let deviceClass = bluetoothDeviceClass,
           deviceClass.responds(to: selPairedDevices),
           let paired = deviceClass.perform(selPairedDevices)?.takeUnretainedValue() as? [NSObject] {
            for device in paired {
                guard device.responds(to: selIsConnected),
                      (device.value(forKey: "connected") as? Bool) == true else { continue }
                guard let name = (device.value(forKey: "name") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { continue }
                let addr = device.value(forKey: "addressString") as? String
                let major = (device.value(forKey: "deviceClassMajor") as? NSNumber)?.intValue ?? 0
                let minor = (device.value(forKey: "deviceClassMinor") as? NSNumber)?.intValue ?? 0

                func safeBattery(_ key: String, _ sel: Selector) -> Int? {
                    guard device.responds(to: sel),
                          let n = device.value(forKey: key) as? NSNumber else { return nil }
                    let v = n.intValue
                    return (1...100).contains(v) ? v : nil
                }

                var parts: [BluetoothBatteryPart] = []
                if let left = safeBattery("batteryPercentLeft", selBatteryLeft) {
                    parts.append(BluetoothBatteryPart(label: L("左"), percent: left))
                }
                if let right = safeBattery("batteryPercentRight", selBatteryRight) {
                    parts.append(BluetoothBatteryPart(label: L("右"), percent: right))
                }
                if let casePct = safeBattery("batteryPercentCase", selBatteryCase) {
                    parts.append(BluetoothBatteryPart(label: L("盒"), percent: casePct))
                }
                if parts.isEmpty,
                   let single = safeBattery("batteryPercentSingle", selBatterySingle) ?? safeBattery("batteryPercentCombined", selBatteryCombined) {
                    parts.append(BluetoothBatteryPart(label: nil, percent: single))
                }
                guard !parts.isEmpty else { continue }
                // Prefer multi-part IOBluetooth reading (e.g. AirPods L/R/Case) over single IOKit fallback.
                upsert(address: addr, name: name, icon: inferIcon(name: name, major: major, minor: minor),
                       parts: parts, overwrite: false)
            }
        }

        var result = Array(byKey.values)
        tickerInsertionSort(&result) { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }
}
