import AppIntents
import Defaults
import Foundation
import smc_power

struct ToggleForceDischargeIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Force Discharge"
    static let description = IntentDescription("Enable or disable force discharging the battery while plugged in.")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Enable Force Discharge",
        description: "True to start discharge, false to stop. Leave empty (nil) to toggle current state.",
        default: nil
    )
    var enable: Bool?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let appDelegate = AppDelegate.shared,
              let (_, chargeManager, _, _) = await appDelegate.ensureServicesReady()
        else {
            throw CustomIntentError.stasisNotReady
        }

        let targetState = enable ?? !chargeManager.forceDischargeActive
        if chargeManager.forceDischargeActive != targetState {
            chargeManager.toggleForceDischarge()
        }

        let message = targetState ? String(localized: "Force Discharge started. Draining to limit.") : String(localized: "Force Discharge stopped.")
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}
