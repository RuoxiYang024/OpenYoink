import Foundation
import IOKit
import IOKit.ps

struct BatteryElectricalSample: Equatable, Sendable {
    let voltageMillivolts: Int64
    let currentMilliamps: Int64

    func signedPowerWatts(isCharging: Bool, isConnectedToPower: Bool) -> Double {
        let rawWatts = Double(voltageMillivolts) * Double(currentMilliamps) / 1_000_000
        if isCharging { return abs(rawWatts) }
        if !isConnectedToPower { return -abs(rawWatts) }
        return rawWatts
    }
}

enum BatteryElectricalReader {
    private static let registryCurrentKeys = ["InstantAmperage", "Amperage"]

    static func sample(
        powerSourceDescription: [String: Any],
        registryProperties: [String: Any]? = nil
    ) -> BatteryElectricalSample? {
        let sourceVoltage = integer(powerSourceDescription[kIOPSVoltageKey])
        let sourceCurrent = integer(powerSourceDescription[kIOPSCurrentKey])
        let registryVoltage = integer(registryProperties?["Voltage"])
        // Apple silicon can report a zero IOPS current while the battery
        // registry still publishes a live instantaneous value.
        let registryCurrents = registryCurrentKeys.compactMap {
            integer(registryProperties?[$0])
        }
        let registryCurrent = registryCurrents.first(where: { $0 != 0 })
            ?? registryCurrents.first

        guard let voltage = validVoltage(sourceVoltage) ?? validVoltage(registryVoltage) else {
            return nil
        }
        let current: Int64?
        if let sourceCurrent, sourceCurrent != 0 {
            current = sourceCurrent
        } else {
            current = registryCurrent ?? sourceCurrent
        }
        guard let current, validCurrent(current) else { return nil }
        return .init(voltageMillivolts: voltage, currentMilliamps: current)
    }

    static func readRegistryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(
            service,
            &properties,
            kCFAllocatorDefault,
            0
        ) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    private static func integer(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }

    private static func validVoltage(_ value: Int64?) -> Int64? {
        guard let value, value > 0, value <= 100_000 else { return nil }
        return value
    }

    private static func validCurrent(_ value: Int64) -> Bool {
        value != Int64.min && abs(value) <= 100_000
    }
}

enum BatteryPowerFormatting {
    static func string(watts: Double) -> String {
        let normalized = abs(watts) < 0.05 ? 0 : watts
        let format = normalized == 0 ? "%.1f W" : "%+.1f W"
        return String(format: format, locale: .current, normalized)
    }
}
