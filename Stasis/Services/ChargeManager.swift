import AppKit
import Defaults
import Foundation
import IOKit.pwr_mgt
import Observation
import os.log
import ServiceManagement
import smc_power

@MainActor
@Observable
class ChargeManager {
    private let batteryService: BatteryService

    private var settingsObservation: Task<Void, Never>?
    /// Only the newest sync may keep retrying, otherwise a stale retry could overwrite newer values.
    private var settingsSyncTask: Task<Void, Never>?

    private(set) var chargeLimitOverrideActive = false
    private(set) var forceDischargeActive = false
    private(set) var chargeToLimitActive = false
    private(set) var chargingPausedActive = false
    private(set) var topUpOnNextPlugInRequested = false
    private(set) var daemonSyncError = false
    private var commandError: String?
    private var settingsRejection: String?

    /// A rejected settings sync is tracked apart from command failures so neither clears the other.
    var daemonError: String? {
        commandError ?? settingsRejection
    }
    private var hasShownDaemonErrorAlert = false

    private let logger = Logger(
        subsystem: "com.dinanathdash.stasis",
        category: "ChargeManager"
    )

    init(batteryService: BatteryService) {
        self.batteryService = batteryService
        batteryService.onAdapterConnectionChange = { [weak self] connected in
            self?.handleAdapterConnectionChange(connected)
        }
        startObservingSettings()
    }

    private func startObservingSettings() {
        settingsObservation = Task { [weak self] in
            for await _ in Defaults.updates(
                [
                    .manageCharging, .sailingMode, .automaticDischarge,
                    .enableHeatProtectionMode, .manageMagSafeLED,
                    .chargeLimit, .sailingModeLimit, .heatProtectionLimit,
                    .disableSleepUntilChargeLimit, .disableSleepWhileDischarging, .chargingMagSafeLEDState,
                    .pausedMagSafeLEDState, .dischargingMagSafeLEDState, .heatProtectionMagSafeLEDState,
                ],
                initial: true
            ) {
                guard let self else { return }
                self.syncSettingsToDaemon()
            }
        }
    }

    func forceSyncSettings() {
        syncSettingsToDaemon()
    }

    private func syncSettingsToDaemon() {
        guard ChargingHelperManager.shared.isInstalled else {
            logger.info("Skipping sync: helper is not installed")
            daemonSyncError = true
            showDaemonErrorAlertIfNeeded()
            return
        }

        // Native macOS only holds fixed steps; store the step that will really be enforced so the
        // UI, HUD and helper all agree on one number.
        let enforcedLimit = ChargeLimitPolicy.normalized(
            Defaults[.chargeLimit],
            nativeMode: batteryService.deviceCapabilities.nativeMode
        )
        if enforcedLimit != Defaults[.chargeLimit] {
            Defaults[.chargeLimit] = enforcedLimit
        }

        let settings: [String: NSObject & Sendable] = [
            "manageCharging": Defaults[.manageCharging] as NSNumber,
            "chargeLimit": enforcedLimit as NSNumber,
            "sailingMode": Defaults[.sailingMode] as NSNumber,
            "sailingModeLimit": Defaults[.sailingModeLimit] as NSNumber,
            "automaticDischarge": Defaults[.automaticDischarge] as NSNumber,
            "enableHeatProtectionMode": Defaults[.enableHeatProtectionMode] as NSNumber,
            "heatProtectionLimit": Defaults[.heatProtectionLimit] as NSNumber,
            "disableSleepUntilChargeLimit": Defaults[.disableSleepUntilChargeLimit] as NSNumber,
            "disableSleepWhileDischarging": Defaults[.disableSleepWhileDischarging] as NSNumber,
            "manageMagSafeLED": Defaults[.manageMagSafeLED] as NSNumber,
            "chargingMagSafeLEDState": Defaults[.chargingMagSafeLEDState].rawValue as NSNumber,
            "pausedMagSafeLEDState": Defaults[.pausedMagSafeLEDState].rawValue as NSNumber,
            "dischargingMagSafeLEDState": Defaults[.dischargingMagSafeLEDState].rawValue as NSNumber,
            "heatProtectionMagSafeLEDState": Defaults[.heatProtectionMagSafeLEDState].rawValue as NSNumber,
        ]

        settingsSyncTask?.cancel()
        settingsSyncTask = Task {
            let maxRetries = 20
            for attempt in 1 ... maxRetries {
                guard !Task.isCancelled else { return }
                do {
                    try await batteryService.setSettings(settings: settings)
                    logger.info("Successfully synced settings to daemon on attempt \(attempt)")
                    daemonSyncError = false
                    settingsRejection = nil
                    hasShownDaemonErrorAlert = false
                    // Once settings are synced, trigger a single poll to update UI immediately
                    batteryService.scheduleSinglePoll(delay: .milliseconds(500))
                    break
                } catch let XPCError.rejected(message) {
                    // The helper is reachable but cannot honor the settings (e.g. no way to limit charging on this Mac).
                    logger.error("Helper rejected settings: \(message)")
                    daemonSyncError = false
                    settingsRejection = message
                    break
                } catch {
                    logger.error("Failed to sync settings to daemon (attempt \(attempt)): \(error.localizedDescription)")
                    if attempt < maxRetries {
                        try? await Task.sleep(for: .milliseconds(500))
                    } else {
                        daemonSyncError = true
                        showDaemonErrorAlertIfNeeded()
                    }
                }
            }
        }
    }

    private func showDaemonErrorAlertIfNeeded() {
        guard !hasShownDaemonErrorAlert, !ChargingHelperManager.shared.isInstalling else { return }
        hasShownDaemonErrorAlert = true

        let alert = NSAlert()
        alert.icon = NSImage(named: "AppIcon")
        alert.messageText = String(localized: "Background Helper Disconnected")
        alert.informativeText = String(localized: "Stasis can't reach its background helper. Click Enable Helper and approve with Touch ID or your password.")
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "Enable Helper"))
        alert.addButton(withTitle: String(localized: "Dismiss"))

        alert.window.level = .screenSaver
        alert.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }

        NSSound.beep()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            Task {
                do {
                    try await ChargingHelperManager.shared.install()
                    hasShownDaemonErrorAlert = false
                    syncSettingsToDaemon()
                } catch {
                    logger.error("Enable Helper failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func toggleChargeLimitOverride() {
        chargeLimitOverrideActive.toggle()
        if chargeLimitOverrideActive {
            forceDischargeActive = false
            chargeToLimitActive = false
            chargingPausedActive = false
            topUpOnNextPlugInRequested = false
            if Defaults[.calibrationStatus] != .idle {
                Defaults[.calibrationStatus] = .idle
            }
        }
        Task {
            do {
                if chargeLimitOverrideActive {
                    try await batteryService.chargeToFull()
                } else {
                    try await batteryService.cancelOverride()
                    syncSettingsToDaemon()
                }
                batteryService.scheduleSinglePoll()
                self.commandError = nil
            } catch {
                logger.error("Failed to toggle charge limit override: \(error.localizedDescription)")
                self.commandError = error.localizedDescription
                chargeLimitOverrideActive.toggle() // revert on failure
            }
        }
    }

    func toggleForceDischarge() {
        forceDischargeActive.toggle()
        if forceDischargeActive {
            chargeLimitOverrideActive = false
            chargeToLimitActive = false
            chargingPausedActive = false
            if Defaults[.calibrationStatus] != .idle {
                Defaults[.calibrationStatus] = .idle
            }
        }
        Task {
            do {
                if forceDischargeActive {
                    try await batteryService.disablePowerAdapter()
                } else {
                    try await batteryService.cancelOverride()
                    syncSettingsToDaemon()
                }
                batteryService.scheduleSinglePoll()
                self.commandError = nil
            } catch {
                logger.error("Failed to toggle force discharge: \(error.localizedDescription)")
                self.commandError = error.localizedDescription
                forceDischargeActive.toggle() // revert on failure
            }
        }
    }

    func toggleChargeToLimit() {
        chargeToLimitActive.toggle()
        if chargeToLimitActive {
            chargeLimitOverrideActive = false
            forceDischargeActive = false
            chargingPausedActive = false
            if Defaults[.calibrationStatus] != .idle {
                Defaults[.calibrationStatus] = .idle
            }
        }
        Task {
            do {
                if chargeToLimitActive {
                    try await batteryService.chargeToLimit()
                } else {
                    try await batteryService.cancelOverride()
                    syncSettingsToDaemon()
                }
                batteryService.scheduleSinglePoll()
                self.commandError = nil
            } catch {
                logger.error("Failed to toggle charge to limit: \(error.localizedDescription)")
                self.commandError = error.localizedDescription
                chargeToLimitActive.toggle() // revert on failure
            }
        }
    }

    func togglePauseCharging() {
        chargingPausedActive.toggle()
        if chargingPausedActive {
            chargeLimitOverrideActive = false
            forceDischargeActive = false
            chargeToLimitActive = false
            if Defaults[.calibrationStatus] != .idle {
                Defaults[.calibrationStatus] = .idle
            }
        }
        Task {
            do {
                if chargingPausedActive {
                    try await batteryService.pauseCharging()
                } else {
                    try await batteryService.cancelOverride()
                    syncSettingsToDaemon()
                }
                batteryService.scheduleSinglePoll()
                self.commandError = nil
            } catch {
                logger.error("Failed to toggle pause charging: \(error.localizedDescription)")
                self.commandError = error.localizedDescription
                chargingPausedActive.toggle() // revert on failure
            }
        }
    }

    func toggleTopUpOnNextPlugIn() {
        topUpOnNextPlugInRequested.toggle()
    }

    // The helper ends every override when the adapter is removed, so the app-side flags must follow.
    private func handleAdapterConnectionChange(_ connected: Bool) {
        if !connected {
            chargeLimitOverrideActive = false
            chargeToLimitActive = false
            chargingPausedActive = false
            return
        }
        guard topUpOnNextPlugInRequested else { return }
        topUpOnNextPlugInRequested = false
        Task {
            // Give the helper's power-source event time to observe the adapter first.
            try? await Task.sleep(for: .seconds(2))
            guard Defaults[.manageCharging] else { return }
            chargeLimitOverrideActive = true
            do {
                try await batteryService.chargeToFull()
                commandError = nil
            } catch {
                logger.error("Failed to start Top Up on plug-in: \(error.localizedDescription)")
                commandError = error.localizedDescription
                chargeLimitOverrideActive = false
            }
            batteryService.scheduleSinglePoll()
        }
    }

    func stop() {
        settingsSyncTask?.cancel()
        settingsSyncTask = nil
        settingsObservation?.cancel()
        settingsObservation = nil
    }
}
