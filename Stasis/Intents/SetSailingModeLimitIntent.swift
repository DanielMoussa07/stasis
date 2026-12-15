import AppIntents
import Defaults
import Foundation
import smc_power

struct SetSailingModeLimitIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Sailing Mode Drop Range"
    static let description = IntentDescription("Set the percentage range for Sailing Mode (1 to 20 percent) in Stasis.")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Drop Range (%)",
        description: "Percentage drop allowed before recharging in Sailing Mode (1 to 20)",
        default: 5
    )
    var dropPercentage: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let appDelegate = AppDelegate.shared,
              let (batteryService, chargeManager, _, _) = await appDelegate.ensureServicesReady()
        else {
            throw CustomIntentError.stasisNotReady
        }

        let nativeMode = batteryService.deviceCapabilities.nativeMode
        let chargeLimit = ChargeLimitPolicy.normalized(Defaults[.chargeLimit], nativeMode: nativeMode)
        guard let clampedDrop = ChargeLimitPolicy.normalizedSailingDrop(
            dropPercentage, chargeLimit: chargeLimit, nativeMode: nativeMode
        ) else {
            throw CustomIntentError.unsupportedOnOS("Sailing Mode with a Charge Limit of \(chargeLimit.formattedPercentage)")
        }

        Defaults[.sailingModeLimit] = clampedDrop
        chargeManager.forceSyncSettings()

        let message = ChargeManagementNotice.appended(
            to: String(localized: "Sailing Mode drop range set to \(clampedDrop.formattedPercentage).")
        )
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}
