import AppIntents
import Defaults
import Foundation
import smc_power

struct ToggleHeatProtectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Heat Protection"
    static let description = IntentDescription("Enable or disable Heat Protection Mode in Stasis.")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Enable Heat Protection",
        description: "True to enable, false to disable. Leave empty (nil) to toggle current state.",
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

        let targetState = enable ?? !Defaults[.enableHeatProtectionMode]
        Defaults[.enableHeatProtectionMode] = targetState
        chargeManager.forceSyncSettings()

        let message = targetState ? String(localized: "Heat Protection Mode enabled.") : String(localized: "Heat Protection Mode disabled.")
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}
