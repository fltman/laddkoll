import Foundation
import IOKit
import IOKit.ps

/// Power the computer sends out through one of its ports, e.g. to charge a phone.
struct PortOutput: Sendable, Hashable {
    let port: Int
    let name: String?          // the device's name, when it can be told
    let watts: Double
    let volts: Double
    let amps: Double
    let contractWatts: Double? // what the port has agreed to give at most
}

/// One reading of where the power goes, in watts.
struct PowerSample: Sendable {
    let date: Date
    let connected: Bool
    let adapterWatts: Int?     // what the charger is rated for
    let adapterVolts: Double?
    let adapterAmps: Double?
    let wallIn: Double         // drawn from the charger right now
    let system: Double         // what the computer itself uses, not counting the ports' output
    let outputs: [PortOutput]  // power going out through the ports to other devices
    let battery: Double        // + into the battery, − out of it
    let adapterLoss: Double
    let percent: Int
    let remainingmAh: Int
    let fullmAh: Int
    let amperage: Int          // mA, signed, derived from battery power (InstantAmperage flips sign between samples)
    let voltage: Int           // mV, battery

    var outputWatts: Double { outputs.reduce(0) { $0 + $1.watts } }

    /// Charge level from the raw capacities, with decimals (macOS's own percent is rounded and adjusted).
    var level: Double { fullmAh > 0 ? 100 * Double(remainingmAh) / Double(fullmAh) : Double(percent) }

    /// Hours until empty at the current rate.
    var hoursToEmpty: Double? {
        guard !connected, amperage < -50 else { return nil }
        return Double(remainingmAh) / Double(-amperage)
    }
}

enum PowerReader {
    static func read() -> PowerSample? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }

        // The kernel stores these as 64-bit numbers; negative values (discharging) only come out right as Int64.
        func num(_ d: [String: Any]?, _ key: String) -> Int? {
            (d?[key] as? NSNumber).map { Int($0.int64Value) }
        }

        let connected = (dict["ExternalConnected"] as? Bool) ?? false
        let voltage = num(dict, "Voltage") ?? 0
        let amperage = num(dict, "InstantAmperage") ?? num(dict, "Amperage") ?? 0
        let battery = dict["BatteryData"] as? [String: Any]
        let telemetry = dict["PowerTelemetryData"] as? [String: Any]

        // Telemetry gives a set that adds up: wall in = system + battery (+ small losses).
        // Fall back to voltage × current where it is missing.
        let measuredBattery = Double(voltage * amperage) / 1_000_000
        let batteryW = num(telemetry, "BatteryPower").map { Double($0) / 1000 } ?? measuredBattery
        let loss = connected ? Double(num(telemetry, "AdapterEfficiencyLoss") ?? 0) / 1000 : 0
        // These are snapshots: power use comes in bursts, so one reading can say 0 W and the next 57 W.
        // PowerModel averages them over time and takes the battery's flow from its capacity in mAh.
        let wallIn = connected ? Double(num(telemetry, "SystemPowerIn") ?? 0) / 1000 : 0
        var system = Double(num(telemetry, "SystemLoad") ?? 0) / 1000
        if system <= 0 { system = max(0, wallIn - batteryW) }
        // The system load includes what the ports hand out, so that is taken off the computer's share.
        let outputs = portOutputs(dict["PowerOutDetails"] as? [[String: Any]])
        system = max(0, system - outputs.reduce(0) { $0 + $1.watts })

        var adapterWatts: Int?
        var adapterVolts: Double?
        var adapterAmps: Double?
        if connected {
            // IOPS sometimes comes back empty; the battery's own copy of the adapter details is the fallback.
            let adapter = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])
                .flatMap { num($0, "Watts") == nil ? nil : $0 }
                ?? dict["AdapterDetails"] as? [String: Any]
            adapterWatts = num(adapter, "Watts")
            adapterVolts = num(adapter, "AdapterVoltage").map { Double($0) / 1000 }
            adapterAmps = num(adapter, "Current").map { Double($0) / 1000 }
        }

        return PowerSample(
            date: Date(),
            connected: connected,
            adapterWatts: adapterWatts,
            adapterVolts: adapterVolts,
            adapterAmps: adapterAmps,
            wallIn: wallIn,
            system: system,
            outputs: outputs,
            battery: batteryW,
            adapterLoss: loss,
            percent: num(dict, "CurrentCapacity") ?? 0,
            remainingmAh: num(dict, "AppleRawCurrentCapacity") ?? num(battery, "RemainingCapacity") ?? 0,
            fullmAh: num(dict, "AppleRawMaxCapacity") ?? num(battery, "FullChargeCapacity") ?? 0,
            amperage: voltage > 0 ? Int(batteryW * 1_000_000 / Double(voltage)) : amperage,
            voltage: voltage
        )
    }

    /// Ports that are powering something. macOS refreshes these figures about once a minute.
    private static func portOutputs(_ details: [[String: Any]]?) -> [PortOutput] {
        func num(_ d: [String: Any], _ key: String) -> Double? { (d[key] as? NSNumber)?.doubleValue }
        return (details ?? []).compactMap { d -> PortOutput? in
            let volts = (num(d, "AdapterVoltage") ?? num(d, "ConfiguredVoltage") ?? 0) / 1000
            let amps = (num(d, "Current") ?? 0) / 1000
            let watts = num(d, "Watts").map { $0 / 1000 } ?? volts * amps
            guard watts >= 0.1 else { return nil }
            let port = Int(num(d, "PortIndex") ?? 0)
            return PortOutput(port: port, name: deviceName(onPort: port), watts: watts, volts: volts, amps: amps,
                              contractWatts: num(d, "PDPowermW").map { $0 / 1000 })
        }
    }

    /// The name of what is plugged into a USB-C port: the names of its volumes for a drive, its USB product
    /// name for other USB devices, otherwise the manufacturer string it gave over USB Power Delivery.
    static func deviceName(onPort port: Int) -> String? {
        usbProductName(onPort: port) ?? powerDeliveryName(onPort: port)
    }

    /// The USB controller's ports carry the USB-C port number; the device hangs right below them.
    private static func usbProductName(onPort port: Int) -> String? {
        var number = UInt32(port).littleEndian
        let match: [String: Any] = ["IOPropertyMatch": ["usb-c-port-number": Data(bytes: &number, count: 4)]]
        for controllerPort in services(matching: match) {
            defer { IOObjectRelease(controllerPort) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(controllerPort, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                if IOObjectConformsTo(child, "IOUSBHostDevice") != 0,
                   let product = string(child, "USB Product Name") ?? string(child, "kUSBProductString") {
                    let volumes = volumeNames(below: child)
                    return volumes.isEmpty ? withVendor(product, string(child, "USB Vendor Name")) : volumes.joined(separator: ", ")
                }
            }
        }
        return nil
    }

    /// The names of the mounted volumes on a USB drive. Every disk below the device in the registry is
    /// collected, APFS volumes included, and matched against what is mounted; hidden system volumes are left out.
    private static func volumeNames(below device: io_object_t) -> [String] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var disks = Set<String>()
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if IOObjectConformsTo(entry, "IOMedia") != 0, let bsd = string(entry, "BSD Name") { disks.insert(bsd) }
        }
        guard !disks.isEmpty else { return [] }

        var mounts: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&mounts, MNT_NOWAIT))
        guard count > 0, let mounts else { return [] }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        var names: [String] = []
        for m in UnsafeBufferPointer(start: mounts, count: count) where m.f_flags & UInt32(MNT_DONTBROWSE) == 0 {
            let from = text(m.f_mntfromname)
            guard disks.contains(from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : from) else { continue }
            let url = URL(fileURLWithPath: text(m.f_mntonname))
            names.append((try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? url.lastPathComponent)
        }
        return names.sorted()
    }

    /// Product names are often generic ("External", "USB Storage"), so the maker goes in front, trimmed of
    /// "Inc." and the like, unless the name already has it. Apple's own devices are named well enough.
    private static func withVendor(_ product: String, _ vendor: String?) -> String {
        guard var v = vendor, !v.isEmpty, !v.hasPrefix("Apple") else { return product }
        for suffix in [", Inc.", " Inc.", " Inc", " Corporation", " Corp.", " Co., Ltd.", " Co.,Ltd.", " Ltd.", " GmbH"]
        where v.hasSuffix(suffix) { v.removeLast(suffix.count) }
        let first = v.split(separator: " ").first.map(String.init) ?? v
        return product.localizedCaseInsensitiveContains(first) ? product : "\(v) \(product)"
    }

    private static func powerDeliveryName(onPort port: Int) -> String? {
        let match: [String: Any] = ["IOPropertyMatch": ["PortDescription": "Port-USB-C@\(port)"]]
        var name: String?
        for entry in services(matching: match) {
            defer { IOObjectRelease(entry) }
            if name == nil, let s = string(entry, "SOPMfgString"), !s.isEmpty, s != "Not Supported" { name = s }
        }
        return name
    }

    /// Matching services; the caller releases each one.
    private static func services(matching: [String: Any]) -> [io_object_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching as CFDictionary, &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [io_object_t] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 { result.append(entry) }
        return result
    }

    private static func string(_ entry: io_object_t, _ key: String) -> String? {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)?
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Array {
    var onlyElement: Element? { count == 1 ? first : nil }
}
