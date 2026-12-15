import AppKit
import Defaults
import Foundation
import smc_power
import UserNotifications

@MainActor
final class StasisURLHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = StasisURLHandler()

    private var isPromptingForApproval = false

    /// Commands are matched against fixed names; anything else never reaches a prompt or notification.
    private static func isWellFormed(command: String) -> Bool {
        !command.isEmpty && command.count <= 32
            && command.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    override private init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    @discardableResult
    func handleURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "stasis" else {
            return false
        }

        Task {
            await executeURLCommand(url)
        }
        return true
    }

    /// Commands that only show information; every other command changes charging behavior.
    private static let readOnlyCommands: Set<String> = [
        "dashboard", "open-dashboard", "settings",
        "menu", "open-menu", "menubar", "dialog",
        "status", "battery-status", "battery",
    ]

    /// Any web page or local app can open a `stasis://` URL, so commands that change charging
    /// behavior need the user's say-so. The prompt can be silenced for people who automate on purpose.
    private func userApproves(command: String) -> Bool {
        guard !Self.readOnlyCommands.contains(command), !Defaults[.skipURLCommandConfirmation] else { return true }
        // One prompt at a time: a flood of links must not stack focus-stealing modals.
        guard !isPromptingForApproval else { return false }
        isPromptingForApproval = true
        defer { isPromptingForApproval = false }

        let alert = NSAlert()
        alert.messageText = String(localized: "Run Stasis command?")
        alert.informativeText = String(localized: "A link or app is asking Stasis to run “\(command)”. Only continue if you started this.")
        // Cancel owns Return so a stray key press from a focus-stealing sender cannot approve.
        let runButton = alert.addButton(withTitle: String(localized: "Run"))
        let cancelButton = alert.addButton(withTitle: String(localized: "Cancel"))
        runButton.keyEquivalent = ""
        cancelButton.keyEquivalent = "\r"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again for stasis:// commands")
        NSApp.activate(ignoringOtherApps: true)

        let approved = alert.runModal() == .alertFirstButtonReturn
        if approved, alert.suppressionButton?.state == .on {
            Defaults[.skipURLCommandConfirmation] = true
        }
        return approved
    }

    private func executeURLCommand(_ url: URL) async {
        guard let appDelegate = AppDelegate.shared,
              let (batteryService, chargeManager, viewModel, calibrationManager) = await appDelegate.ensureServicesReady()
        else {
            showNotification(title: String(localized: "Stasis Error"), message: String(localized: "Stasis background services are not running or ready."))
            return
        }

        let command = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
        let params = Dictionary(queryItems.compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name.lowercased(), val)
        }, uniquingKeysWith: { $1 })

        guard Self.isWellFormed(command: command) else {
            showNotification(title: String(localized: "Stasis URL Scheme"), message: String(localized: "Unknown Stasis command."))
            return
        }
        guard userApproves(command: command) else { return }

        func getBoolParam(key: String, defaultValue: Bool) -> Bool {
            if let val = params[key]?.lowercased() {
                return val == "true" || val == "1" || val == "yes"
            }
            return !defaultValue // toggle if omitted
        }

        func getIntParam(key: String, fallback: Int) -> Int {
            if let str = params[key], let val = Int(str) {
                return val
            }
            return fallback
        }

        switch command {
        case "dashboard", "open-dashboard", "settings":
            appDelegate.showSettingsWindow()
            NSApp.activate(ignoringOtherApps: true)

        case "menu", "open-menu", "menubar", "dialog":
            appDelegate.openMenuBarMenu()
            showNotification(title: String(localized: "Stasis Menu"), message: String(localized: "Stasis menu bar dialog opened."))

        case "status", "battery-status", "battery":
            let percentage = viewModel.displayPercentage
            let chargingMode = viewModel.chargingMode
            let limit = Defaults[.chargeLimit]
            let isSailing = Defaults[.sailingMode]
            let healthText = viewModel.batteryHealthText
            let tempText = viewModel.batteryTemperatureText

            var modeText = ""
            switch chargingMode {
            case .charging:
                modeText = String(localized: "Charging")
            case .discharging:
                modeText = String(localized: "On Battery")
            case .pluggedIn:
                if isSailing {
                    modeText = String(localized: "Sailing Mode (\(limit.formattedPercentage))")
                } else {
                    modeText = String(localized: "On Hold (\(limit.formattedPercentage))")
                }
            }

            let batteryWatts = abs(viewModel.batteryPower)
            let statusString = String(localized: "\(percentage.formattedPercentage) (\(modeText)) • \(String(format: "%.1fW", batteryWatts)) • Health: \(healthText) • Temp: \(tempText)")
            showNotification(title: String(localized: "Stasis Battery Status"), message: statusString)

        case "charge-limit", "set-charge-limit", "limit":
            let targetValue = getIntParam(key: "value", fallback: Defaults[.chargeLimit])
            let nativeMode = batteryService.deviceCapabilities.nativeMode
            let enforcedLimit = ChargeLimitPolicy.normalized(targetValue, nativeMode: nativeMode)
            Defaults[.chargeLimit] = enforcedLimit
            Defaults[.manageCharging] = true
            chargeManager.forceSyncSettings()
            showNotification(
                title: String(localized: "Stasis Charge Limit"),
                message: SetChargeLimitIntent.confirmation(requested: targetValue, enforced: enforcedLimit, nativeMode: nativeMode)
            )

        case "topup", "toggle-top-up":
            let targetState = getBoolParam(key: "enable", defaultValue: chargeManager.chargeLimitOverrideActive)
            if chargeManager.chargeLimitOverrideActive != targetState {
                chargeManager.toggleChargeLimitOverride()
            }
            let message = targetState ? String(localized: "Top-Up to 100 percent started.") : String(localized: "Top-Up to 100 percent cancelled.")
            showNotification(title: String(localized: "Stasis Top-Up"), message: message)

        case "sailing", "toggle-sailing-mode", "sailing-mode":
            let enable = getBoolParam(key: "enable", defaultValue: Defaults[.sailingMode])
            Defaults[.sailingMode] = enable
            chargeManager.forceSyncSettings()
            let message = ChargeManagementNotice.appended(
                to: enable ? String(localized: "Sailing Mode enabled.") : String(localized: "Sailing Mode disabled.")
            )
            showNotification(title: String(localized: "Stasis Sailing Mode"), message: message)

        case "sailing-limit", "set-sailing-mode-limit":
            let targetValue = getIntParam(key: "value", fallback: Defaults[.sailingModeLimit])
            let nativeMode = batteryService.deviceCapabilities.nativeMode
            let chargeLimit = ChargeLimitPolicy.normalized(Defaults[.chargeLimit], nativeMode: nativeMode)
            guard let clamped = ChargeLimitPolicy.normalizedSailingDrop(targetValue, chargeLimit: chargeLimit, nativeMode: nativeMode) else {
                showNotification(
                    title: String(localized: "Stasis Sailing Mode Range"),
                    message: String(localized: "Sailing Mode with a Charge Limit of \(chargeLimit.formattedPercentage) is not supported on this macOS version.")
                )
                return
            }
            Defaults[.sailingModeLimit] = clamped
            chargeManager.forceSyncSettings()
            showNotification(title: String(localized: "Stasis Sailing Mode Range"), message: String(localized: "Sailing drop percentage set to \(clamped)% below limit."))

        case "force-discharge", "toggle-force-discharge":
            let targetState = getBoolParam(key: "enable", defaultValue: chargeManager.forceDischargeActive)
            if chargeManager.forceDischargeActive != targetState {
                chargeManager.toggleForceDischarge()
            }
            let message = targetState ? String(localized: "Force Discharge started.") : String(localized: "Force Discharge stopped.")
            showNotification(title: String(localized: "Stasis Force Discharge"), message: message)

        case "calibrate", "calibration", "start-calibration", "cancel-calibration":
            if batteryService.deviceCapabilities.nativeMode {
                showNotification(
                    title: String(localized: "Stasis Battery Calibration"),
                    message: String(localized: "Battery Calibration is not supported on this macOS version.")
                )
                return
            }
            let defaultAction = command == "cancel-calibration" ? "cancel" : "start"
            let action = (params["action"] ?? defaultAction).lowercased()
            if action == "cancel" || action == "stop" {
                calibrationManager.cancelCalibration()
                showNotification(title: String(localized: "Stasis Battery Calibration"), message: String(localized: "Calibration cycle cancelled."))
            } else {
                calibrationManager.startCalibration()
                showNotification(title: String(localized: "Stasis Battery Calibration"), message: String(localized: "Calibration cycle started."))
            }

        case "heat-protection", "toggle-heat-protection":
            let enable = getBoolParam(key: "enable", defaultValue: Defaults[.enableHeatProtectionMode])
            Defaults[.enableHeatProtectionMode] = enable
            chargeManager.forceSyncSettings()
            let message = enable ? String(localized: "Heat Protection Mode enabled.") : String(localized: "Heat Protection Mode disabled.")
            showNotification(title: String(localized: "Stasis Heat Protection"), message: message)

        case "sleep-while-discharging", "toggle-sleep-while-discharging":
            let enable = getBoolParam(key: "enable", defaultValue: Defaults[.disableSleepWhileDischarging])
            Defaults[.disableSleepWhileDischarging] = enable
            chargeManager.forceSyncSettings()
            let message = ChargeManagementNotice.appended(
                to: enable ? String(localized: "Sleep while discharging disabled.") : String(localized: "Sleep while discharging enabled.")
            )
            showNotification(title: String(localized: "Stasis Sleep Prevention"), message: message)

        case "heat-protection-limit", "set-heat-protection-limit", "heat-limit":
            let targetValue = getIntParam(key: "value", fallback: Defaults[.heatProtectionLimit])
            let clamped = ChargeLimitPolicy.normalizedHeatProtectionLimit(targetValue)
            Defaults[.heatProtectionLimit] = clamped
            chargeManager.forceSyncSettings()
            showNotification(title: String(localized: "Stasis Heat Protection Threshold"), message: String(localized: "Heat Protection threshold set to \(clamped)°C."))

        case "magsafe-led", "toggle-magsafe-led":
            let enable = getBoolParam(key: "enable", defaultValue: Defaults[.manageMagSafeLED])
            Defaults[.manageMagSafeLED] = enable
            chargeManager.forceSyncSettings()
            let message = enable ? String(localized: "MagSafe LED custom control enabled.") : String(localized: "MagSafe LED custom control disabled.")
            showNotification(title: String(localized: "Stasis MagSafe LED"), message: message)

        default:
            showNotification(title: String(localized: "Stasis URL Scheme"), message: String(localized: "Unknown Stasis command: stasis://\(command)"))
        }
    }

    private func showNotification(title: String, message: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }

        let legacyNotification = NSUserNotification()
        legacyNotification.title = title
        legacyNotification.informativeText = message
        legacyNotification.soundName = NSUserNotificationDefaultSoundName
        NSUserNotificationCenter.default.deliver(legacyNotification)
    }
}
