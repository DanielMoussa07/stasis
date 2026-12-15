import Foundation

public struct SMCBatteryReading: Sendable {
    public let batteryVoltage: Double
    public let batteryCurrent: Double
    public let batteryPower: Double

    public init(
        batteryVoltage: Double,
        batteryCurrent: Double,
        batteryPower: Double
    ) {
        self.batteryVoltage = batteryVoltage
        self.batteryCurrent = batteryCurrent
        self.batteryPower = batteryPower
    }
}

public struct SMCAdapterReading: Sendable {
    public let adapterVoltage: Double
    public let adapterCurrent: Double
    public let adapterPower: Double

    public init(
        adapterVoltage: Double,
        adapterCurrent: Double,
        adapterPower: Double
    ) {
        self.adapterVoltage = adapterVoltage
        self.adapterCurrent = adapterCurrent
        self.adapterPower = adapterPower
    }
}

public struct DeviceCapabilities: Sendable {
    public let chargingControl: Bool
    public let adapterControl: Bool
    public let hasMagSafe: Bool
    public let magsafeLEDControl: Bool
    public let nativeMode: Bool
    /// True when this Mac has no charge-inhibit key and no working native (PowerUI) limit —
    /// only force-discharge is available (macOS 15.8 with the new firmware). The charge limit
    /// can only be held by bouncing the AC adapter; it is not enforced unless automatic
    /// discharge is also enabled.
    public let dischargeOnlyFallback: Bool

    public init(
        chargingControl: Bool,
        adapterControl: Bool,
        hasMagSafe: Bool,
        magsafeLEDControl: Bool,
        nativeMode: Bool = false,
        dischargeOnlyFallback: Bool = false
    ) {
        self.chargingControl = chargingControl
        self.adapterControl = adapterControl
        self.hasMagSafe = hasMagSafe
        self.magsafeLEDControl = magsafeLEDControl
        self.nativeMode = nativeMode
        self.dischargeOnlyFallback = dischargeOnlyFallback
    }

    public static func from(
        battery: BatteryCapabilities,
        adapter: AdapterCapabilities
    ) -> DeviceCapabilities {
        DeviceCapabilities(
            chargingControl: battery.inhibitChargeControl,
            adapterControl: battery.forceDischargeControl,
            hasMagSafe: adapter.magSafeControl,
            magsafeLEDControl: adapter.magSafeControl
        )
    }
}

public enum ChargeLimitPolicy {
    public static let range = 50 ... 100

    /// The only ceilings PowerUI accepts. The helper snaps with the live list from the OS; this
    /// copy lets the app show the value that will actually be enforced.
    public static let nativeSteps = [80, 85, 90, 95, 100]

    /// Clamps to the supported range and, in native mode, snaps down to the step the firmware holds.
    public static func normalized(_ value: Int, nativeMode: Bool) -> Int {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard nativeMode else { return clamped }
        return nativeSteps.last { $0 <= clamped } ?? nativeSteps[0]
    }

    public static let sailingDropRange = 1 ... 20
    public static let heatProtectionRange = 30 ... 50

    /// Clamps a sailing drop. In native mode the resume point must itself be a firmware step, so the
    /// drop is a multiple of 5 that fits between `chargeLimit` and 80; nil when no such drop exists.
    public static func normalizedSailingDrop(_ value: Int, chargeLimit: Int, nativeMode: Bool) -> Int? {
        guard nativeMode else {
            return min(max(value, sailingDropRange.lowerBound), sailingDropRange.upperBound)
        }
        let largestDrop = min(chargeLimit - nativeSteps[0], sailingDropRange.upperBound)
        guard largestDrop >= 5 else { return nil }
        return min(max((value / 5) * 5, 5), largestDrop)
    }

    public static func normalizedHeatProtectionLimit(_ value: Int) -> Int {
        min(max(value, heatProtectionRange.lowerBound), heatProtectionRange.upperBound)
    }
}
