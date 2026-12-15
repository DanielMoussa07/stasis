import AppIntents
import Defaults
import Foundation
import smc_power

struct SetChargeLimitIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Charge Limit"
    static let description = IntentDescription("Set the maximum battery charging limit in Stasis.")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Limit (%)",
        description: "Charge limit percentage (50 to 100)",
        default: 80
    )
    var limit: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let appDelegate = AppDelegate.shared,
              let (batteryService, chargeManager, _, _) = await appDelegate.ensureServicesReady()
        else {
            throw CustomIntentError.stasisNotReady
        }

        let nativeMode = batteryService.deviceCapabilities.nativeMode
        let enforcedLimit = ChargeLimitPolicy.normalized(limit, nativeMode: nativeMode)
        Defaults[.chargeLimit] = enforcedLimit
        Defaults[.manageCharging] = true
        chargeManager.forceSyncSettings()

        let message = Self.confirmation(requested: limit, enforced: enforcedLimit, nativeMode: nativeMode)
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }

    /// Says what was really stored when it differs from the request, so a silent clamp or snap never surprises.
    static func confirmation(requested: Int, enforced: Int, nativeMode: Bool) -> String {
        if requested == enforced {
            return String(localized: "Charge limit set to \(enforced.formattedPercentage) (Managed Charging enabled).")
        }
        if nativeMode {
            return String(localized: "Charge limit set to \(enforced.formattedPercentage) because macOS only supports 80, 85, 90, 95 and 100 percent. Managed Charging enabled.")
        }
        if requested < ChargeLimitPolicy.range.lowerBound {
            return String(localized: "Charge limit set to \(enforced.formattedPercentage) (minimum allowed is \(ChargeLimitPolicy.range.lowerBound.formattedPercentage)). Managed Charging enabled.")
        }
        return String(localized: "Charge limit set to \(enforced.formattedPercentage) (maximum allowed is \(ChargeLimitPolicy.range.upperBound.formattedPercentage)). Managed Charging enabled.")
    }
}
