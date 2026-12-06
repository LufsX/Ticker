import Darwin
import Foundation
import IOKit
import IOKit.ps

struct ThermalSensorReading: Identifiable, Equatable {
    let name: String
    let celsius: Double
    var id: String { name }
}

/// Owned by the expanded disclosure and accessed on the overview query queue.
final class OverviewThermalScanner {
    private var handle: UnsafeMutableRawPointer?
    private var readings: [String: Double] = [:]

    deinit { ticker_thermal_scan_close(handle) }

    func scan() -> [ThermalSensorReading] {
        if handle == nil { handle = ticker_thermal_scan_open() }
        guard let handle else { return [] }
        readings.removeAll(keepingCapacity: true)
        let callback: TickerSensorCallback = { namePtr, len, value, ctx in
            guard let namePtr, let ctx, len > 0, value.isFinite else { return }
            let readings = ctx.assumingMemoryBound(to: [String: Double].self)
            let name = String(decoding: UnsafeBufferPointer(start: namePtr, count: len), as: UTF8.self)
            let previous = readings.pointee[name] ?? value
            readings.pointee[name] = max(previous, value)
        }
        let count = withUnsafeMutablePointer(to: &readings) { context in
            ticker_thermal_scan_all(handle, callback, UnsafeMutableRawPointer(context))
        }
        if count <= 0 {
            // Reconnect next time if HID services disappeared during sleep or reconfiguration.
            ticker_thermal_scan_close(handle)
            self.handle = nil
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

    var minPercent: Int { parts.map(\.percent).min() ?? 100 }
}

/// On-demand hardware queries used exclusively while the Overview panel is open.
/// Never runs on the background sampling timer so idle CPU and RSS stay untouched.
enum OverviewExtras {
    static let bootTime: TimeInterval = {
        var bt = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bt, &size, nil, 0) == 0, bt.tv_sec > 0 else {
            return Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        }
        return Double(bt.tv_sec) + Double(bt.tv_usec) / 1_000_000
    }()

    static func systemUptimeSeconds() -> Int {
        max(0, Int((Date().timeIntervalSince1970 - bootTime).rounded()))
    }

    /// Reads secondary mounted volumes (external SSDs, USB drives, extra partitions),
    /// skipping the root volume (shown in the main disk row) and read-only disk images.
    static func mountedSecondaryVolumes() -> [MountedVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsReadOnlyKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else { return [] }
        let keySet = Set(keys)
        var result: [MountedVolumeInfo] = []
        for url in urls where url.path != "/" {
            guard let rv = try? url.resourceValues(forKeys: keySet),
                  rv.volumeIsReadOnly != true,
                  let total = rv.volumeTotalCapacity, total > 0 else { continue }
            // Non-APFS filesystems (ExFAT/FAT/NTFS) report 0 for ImportantUsage; fall back to standard capacity.
            let importantAvail = rv.volumeAvailableCapacityForImportantUsage.map(Double.init) ?? 0
            let standardAvail = rv.volumeAvailableCapacity.map(Double.init) ?? 0
            let avail = importantAvail > 0 ? importantAvail : standardAvail
            let name = rv.volumeName ?? url.lastPathComponent
            result.append(MountedVolumeInfo(
                path: url.path,
                name: name,
                total: Double(total),
                available: min(Double(total), max(0, avail)),
                isInternal: rv.volumeIsInternal ?? false
            ))
        }
        tickerInsertionSort(&result) { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }

    private static let bluetoothHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
    }()

    /// Reads connected wireless / Bluetooth accessory batteries from IOKit HID,
    /// IOKit Power Sources, and (via runtime dlopen) IOBluetoothDevice when authorized.
    static func scanBluetoothBatteries() -> [BluetoothDeviceBattery] {
        var byKey: [String: BluetoothDeviceBattery] = [:]

        func normalizeKey(address: String?, name: String) -> String {
            if let address, !address.isEmpty {
                return address.lowercased().replacingOccurrences(of: "-", with: ":")
            }
            return "name:\(name.lowercased())"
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
                let key = normalizeKey(address: addr, name: name)
                byKey[key] = BluetoothDeviceBattery(
                    id: key, name: name, icon: inferIcon(name: name),
                    parts: [BluetoothBatteryPart(label: nil, percent: pct)]
                )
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
                let key = normalizeKey(address: nil, name: name)
                if byKey[key] == nil {
                    byKey[key] = BluetoothDeviceBattery(
                        id: key, name: name, icon: inferIcon(name: name),
                        parts: [BluetoothBatteryPart(label: nil, percent: pct)]
                    )
                }
            }
        }

        // 3. Runtime-loaded IOBluetooth (AirPods Left/Right/Case & Bluetooth audio headsets).
        // Only queries when the bundle declares NSBluetoothAlwaysUsageDescription.
        let pairedSel = NSSelectorFromString("pairedDevices")
        if Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil,
           bluetoothHandle != nil,
           let deviceClass = NSClassFromString("IOBluetoothDevice") as? NSObject.Type,
           deviceClass.responds(to: pairedSel),
           let paired = deviceClass.perform(pairedSel)?.takeUnretainedValue() as? [NSObject] {
            let isConnectedSel = NSSelectorFromString("isConnected")
            let leftSel = NSSelectorFromString("batteryPercentLeft")
            let rightSel = NSSelectorFromString("batteryPercentRight")
            let caseSel = NSSelectorFromString("batteryPercentCase")
            let singleSel = NSSelectorFromString("batteryPercentSingle")
            let combinedSel = NSSelectorFromString("batteryPercentCombined")
            for device in paired {
                guard device.responds(to: isConnectedSel),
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
                if let left = safeBattery("batteryPercentLeft", leftSel) {
                    parts.append(BluetoothBatteryPart(label: L("左"), percent: left))
                }
                if let right = safeBattery("batteryPercentRight", rightSel) {
                    parts.append(BluetoothBatteryPart(label: L("右"), percent: right))
                }
                if let casePct = safeBattery("batteryPercentCase", caseSel) {
                    parts.append(BluetoothBatteryPart(label: L("盒"), percent: casePct))
                }
                if parts.isEmpty,
                   let single = safeBattery("batteryPercentSingle", singleSel) ?? safeBattery("batteryPercentCombined", combinedSel) {
                    parts.append(BluetoothBatteryPart(label: nil, percent: single))
                }
                guard !parts.isEmpty else { continue }
                let key = normalizeKey(address: addr, name: name)
                // Prefer multi-part IOBluetooth reading (e.g. AirPods L/R/Case) over single IOKit fallback.
                if byKey[key] == nil || parts.count > (byKey[key]?.parts.count ?? 0) {
                    byKey[key] = BluetoothDeviceBattery(
                        id: key, name: name, icon: inferIcon(name: name, major: major, minor: minor),
                        parts: parts
                    )
                }
            }
        }

        var result = Array(byKey.values)
        tickerInsertionSort(&result) { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }
}
