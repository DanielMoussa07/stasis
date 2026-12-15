import AppIntents
import Defaults
import Foundation
import smc_power

struct SetHeatProtectionLimitIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Heat Protection Temperature"
    static let description = IntentDescription("Set the temperature threshold for Heat Protection Mode (30°C to 50°C) in Stasis.")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Temperature (°C)",
        description: "Temperature threshold for Heat Protection Mode (30 to 50)",
        default: 40
    )
    var temperatureC: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let appDelegate = AppDelegate.shared,
              let (_, chargeManager, _, _) = await appDelegate.ensureServicesReady()
        else {
            throw CustomIntentError.stasisNotReady
        }

        let clampedTemp = ChargeLimitPolicy.normalizedHeatProtectionLimit(temperatureC)
        Defaults[.heatProtectionLimit] = clampedTemp
        Defaults[.enableHeatProtectionMode] = true
        chargeManager.forceSyncSettings()

        let message = String(localized: "Heat Protection threshold set to \(clampedTemp)°C.")
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}
