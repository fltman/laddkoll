import Foundation
import IOKit
import IOKit.ps

/// One reading of where the power goes, in watts.
struct PowerSample: Sendable {
    let date: Date
    let connected: Bool
    let adapterWatts: Int?     // what the charger is rated for
    let adapterVolts: Double?
    let adapterAmps: Double?
    let wallIn: Double         // drawn from the charger right now
    let system: Double         // what the computer itself uses
    let battery: Double        // + into the battery, − out of it
    let adapterLoss: Double
    let percent: Int
    let remainingmAh: Int
    let fullmAh: Int
    let amperage: Int          // mA, signed, derived from battery power (InstantAmperage flips sign between samples)
    let voltage: Int           // mV, battery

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
            battery: batteryW,
            adapterLoss: loss,
            percent: num(dict, "CurrentCapacity") ?? 0,
            remainingmAh: num(dict, "AppleRawCurrentCapacity") ?? num(battery, "RemainingCapacity") ?? 0,
            fullmAh: num(dict, "AppleRawMaxCapacity") ?? num(battery, "FullChargeCapacity") ?? 0,
            amperage: voltage > 0 ? Int(batteryW * 1_000_000 / Double(voltage)) : amperage,
            voltage: voltage
        )
    }
}
