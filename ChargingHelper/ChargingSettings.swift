import Foundation
import os.log
import smc_power

@MainActor
enum ChargingSettings {
    private static let defaults = UserDefaults.standard
    private static let logger = Logger(subsystem: "com.dinanathdash.stasis.charging-helper", category: "ChargingSettings")

    static var manageCharging: Bool {
        get { defaults.bool(forKey: "manageCharging") }
        set { defaults.set(newValue, forKey: "manageCharging") }
    }

    static var disableSleepUntilChargeLimit: Bool {
        get { defaults.bool(forKey: "disableSleepUntilChargeLimit") }
        set { defaults.set(newValue, forKey: "disableSleepUntilChargeLimit") }
    }

    static var disableSleepWhileDischarging: Bool {
        get { defaults.bool(forKey: "disableSleepWhileDischarging") }
        set { defaults.set(newValue, forKey: "disableSleepWhileDischarging") }
    }

    /// A missing key is "unset"; a stored 0 is a real value, which matters for MagSafe LED states
    /// (0 = reset to system). Out-of-range plist values are clamped rather than trapping.
    private static func storedValue(forKey key: String, fallback: Int) -> Int {
        (defaults.object(forKey: key) as? Int) ?? fallback
    }

    static var chargeLimit: UInt8 {
        get {
            let range = ChargeLimitPolicy.range
            let stored = storedValue(forKey: "chargeLimit", fallback: 80)
            return UInt8(clamping: min(max(stored, range.lowerBound), range.upperBound))
        }
        set { defaults.set(newValue, forKey: "chargeLimit") }
    }

    static var sailingMode: Bool {
        get { defaults.bool(forKey: "sailingMode") }
        set { defaults.set(newValue, forKey: "sailingMode") }
    }

    static var sailingModeLimit: UInt8 {
        get {
            UInt8(clamping: max(1, storedValue(forKey: "sailingModeLimit", fallback: 5)))
        }
        set { defaults.set(newValue, forKey: "sailingModeLimit") }
    }

    static var automaticDischarge: Bool {
        get { defaults.bool(forKey: "automaticDischarge") }
        set { defaults.set(newValue, forKey: "automaticDischarge") }
    }

    static var enableHeatProtectionMode: Bool {
        get { defaults.bool(forKey: "enableHeatProtectionMode") }
        set { defaults.set(newValue, forKey: "enableHeatProtectionMode") }
    }

    static var heatProtectionLimit: Int {
        get {
            max(1, storedValue(forKey: "heatProtectionLimit", fallback: 35))
        }
        set { defaults.set(newValue, forKey: "heatProtectionLimit") }
    }

    static var manageMagSafeLED: Bool {
        get { defaults.bool(forKey: "manageMagSafeLED") }
        set { defaults.set(newValue, forKey: "manageMagSafeLED") }
    }

    static var chargingMagSafeLEDState: UInt8 {
        get {
            UInt8(clamping: storedValue(forKey: "chargingMagSafeLEDState", fallback: 4)) // 4 is Orange
        }
        set { defaults.set(newValue, forKey: "chargingMagSafeLEDState") }
    }

    static var pausedMagSafeLEDState: UInt8 {
        get {
            UInt8(clamping: storedValue(forKey: "pausedMagSafeLEDState", fallback: 3)) // 3 is Green
        }
        set { defaults.set(newValue, forKey: "pausedMagSafeLEDState") }
    }

    static var dischargingMagSafeLEDState: UInt8 {
        get {
            UInt8(clamping: storedValue(forKey: "dischargingMagSafeLEDState", fallback: 3)) // 3 is Green
        }
        set { defaults.set(newValue, forKey: "dischargingMagSafeLEDState") }
    }

    static var heatProtectionMagSafeLEDState: UInt8 {
        get {
            UInt8(clamping: storedValue(forKey: "heatProtectionMagSafeLEDState", fallback: 6)) // 6 is blinkOrangeSlow
        }
        set { defaults.set(newValue, forKey: "heatProtectionMagSafeLEDState") }
    }

    static func getSettings() -> [String: NSObject & Sendable] {
        return [
            "manageCharging": manageCharging as NSNumber,
            "chargeLimit": chargeLimit as NSNumber,
            "sailingMode": sailingMode as NSNumber,
            "sailingModeLimit": sailingModeLimit as NSNumber,
            "automaticDischarge": automaticDischarge as NSNumber,
            "enableHeatProtectionMode": enableHeatProtectionMode as NSNumber,
            "heatProtectionLimit": heatProtectionLimit as NSNumber,
            "disableSleepUntilChargeLimit": disableSleepUntilChargeLimit as NSNumber,
            "disableSleepWhileDischarging": disableSleepWhileDischarging as NSNumber,
            "manageMagSafeLED": manageMagSafeLED as NSNumber,
            "chargingMagSafeLEDState": chargingMagSafeLEDState as NSNumber,
            "pausedMagSafeLEDState": pausedMagSafeLEDState as NSNumber,
            "dischargingMagSafeLEDState": dischargingMagSafeLEDState as NSNumber,
            "heatProtectionMagSafeLEDState": heatProtectionMagSafeLEDState as NSNumber,
        ]
    }

    static func setSettings(settings: [String: Any]) {
        for (key, value) in settings {
            switch key {
            case "manageCharging":
                manageCharging = value as? Bool ?? manageCharging
            case "chargeLimit":
                if let intVal = value as? Int {
                    chargeLimit = UInt8(clamping: min(max(intVal, ChargeLimitPolicy.range.lowerBound), ChargeLimitPolicy.range.upperBound))
                }
            case "sailingMode":
                sailingMode = value as? Bool ?? sailingMode
            case "sailingModeLimit":
                if let intVal = value as? Int {
                    sailingModeLimit = UInt8(clamping: min(max(intVal, ChargeLimitPolicy.sailingDropRange.lowerBound), ChargeLimitPolicy.sailingDropRange.upperBound))
                }
            case "automaticDischarge":
                automaticDischarge = value as? Bool ?? automaticDischarge
            case "enableHeatProtectionMode":
                enableHeatProtectionMode = value as? Bool ?? enableHeatProtectionMode
            case "heatProtectionLimit":
                if let intVal = value as? Int {
                    heatProtectionLimit = ChargeLimitPolicy.normalizedHeatProtectionLimit(intVal)
                }
            case "disableSleepUntilChargeLimit":
                disableSleepUntilChargeLimit = value as? Bool ?? disableSleepUntilChargeLimit
            case "disableSleepWhileDischarging":
                disableSleepWhileDischarging = value as? Bool ?? disableSleepWhileDischarging
            case "manageMagSafeLED":
                manageMagSafeLED = value as? Bool ?? manageMagSafeLED
            case "chargingMagSafeLEDState":
                if let intVal = value as? Int {
                    chargingMagSafeLEDState = UInt8(clamping: intVal)
                }
            case "pausedMagSafeLEDState":
                if let intVal = value as? Int {
                    pausedMagSafeLEDState = UInt8(clamping: intVal)
                }
            case "dischargingMagSafeLEDState":
                if let intVal = value as? Int {
                    dischargingMagSafeLEDState = UInt8(clamping: intVal)
                }
            case "heatProtectionMagSafeLEDState":
                if let intVal = value as? Int {
                    heatProtectionMagSafeLEDState = UInt8(clamping: intVal)
                }
            default:
                logger.warning("Unknown setting key: \(key)")
            }
        }

        _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        logger.info("Settings updated via XPC (CFPreferencesAppSynchronize)")
    }
}
