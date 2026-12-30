import Dispatch
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import notify
import os.log
import smc_power

@MainActor
enum ChargingPowerEvents {
    enum ChargingMode {
        case standard
        case toLimit
        case toFull
        case forceDischarge
        case paused
    }

    static var chargingMode = ChargingMode.standard
    private static var powerToken: Int32 = 0
    private static var percentToken: Int32 = 0
    private static var isRunning = false
    /// At or above the resume point, a battery on its way back up to the limit reads the same as one
    /// sailing down from it, so a recharge that has started must be remembered until it finishes.
    private static var isSailingRechargeActive = false

    /// Width of the bounce band above `limit` before the macOS 15.8 discharge-only fallback
    /// actively force-discharges. Wider = fewer AC adapter on/off cycles, wider swing around the limit.
    private static let dischargeOnlyDeadbandPercent = 5

    /// Deadband to prevent micro-charging cycles (e.g. bouncing between 85% and 86%) when automatic discharge is enabled.
    private static let microChargeDeadbandPercent: UInt8 = 1

    /// The percent and power-source notifications are the only triggers, and one that is missed or
    /// coalesced while force discharge is active would leave the battery draining past the limit
    /// until something else poked the helper. This periodic re-evaluation bounds that delay.
    private static let watchdogInterval: Duration = .seconds(30)
    private static var watchdogTask: Task<Void, Never>?
    private static var lastLoggedSnapshot: String?

    private static let logger = Logger(subsystem: "com.dinanathdash.stasis.charging-helper", category: "ChargingPowerEvents")

    private static func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: watchdogInterval)
                guard !Task.isCancelled else { return }
                _ = evaluateState()
            }
        }
    }

    private static func logStateIfChanged(percent: UInt8) {
        let snapshot = "mode=\(chargingMode) percent=\(percent) limit=\(ChargingPowerState.effectiveChargeLimit) "
            + "chargingDisabled=\(ChargingPowerState.isChargingDisabled()) "
            + "powerDisabled=\(ChargingPowerState.isPowerAdapterDisabled()) "
            + "heat=\(ChargingPowerState.heatProtectionActive) native=\(ChargingPowerState.nativeMode)"
        guard snapshot != lastLoggedSnapshot else { return }
        lastLoggedSnapshot = snapshot
        logger.info("State: \(snapshot, privacy: .public)")
    }

    static func start() {
        guard !isRunning else { return }
        isRunning = true
        startWatchdog()

        notify_register_dispatch(
            kIOPSNotifyPowerSource,
            &powerToken,
            DispatchQueue.main
        ) { _ in
            self.handlePowerEvent()
        }

        notify_register_dispatch(
            "com.apple.system.powersources.percent",
            &percentToken,
            DispatchQueue.main
        ) { _ in
            self.handlePercentEvent()
        }

        let callback: IOServiceInterestCallback = { _, _, messageType, messageArgument in
            if messageType == PowerEvents.kIOMessageCanSystemSleep ||
                messageType == PowerEvents.kIOMessageSystemWillSleep
            {
                IOAllowPowerChange(
                    PowerEvents.root_port,
                    Int(bitPattern: messageArgument)
                )
            } else if messageType == PowerEvents.kIOMessageSystemHasPoweredOn {
                Task { @MainActor in
                    ChargingPowerEvents.wakeFromSleep()
                }
            }
        }

        let success = PowerEvents.register(callback: callback)
        guard success else {
            logger.error("Error registering system power event")
            exit(-1)
        }

        handlePowerEvent()
    }

    static func wakeFromSleep() {
        // Force evaluation on wake
        _ = evaluateState()
    }

    static func stop() {
        guard isRunning else { return }
        isRunning = false
        watchdogTask?.cancel()
        watchdogTask = nil
        notify_cancel(powerToken)
        notify_cancel(percentToken)
        PowerEvents.deregister()
    }

    static func chargeToLimit() -> (Bool, String?) {
        chargingMode = .toLimit
        return evaluateState(force: true)
    }

    static func chargeToFull() -> (Bool, String?) {
        chargingMode = .toFull
        return evaluateState(force: true)
    }

    static func disableCharging() -> (Bool, String?) {
        chargingMode = .standard
        isSailingRechargeActive = false
        return ChargingPowerState.disableCharging(force: true)
    }

    static func pauseCharging() -> (Bool, String?) {
        // PowerUI only accepts the fixed 80/85/90/95/100% steps. A ceiling below the battery level
        // makes the firmware run the system from the battery, and one above it keeps charging, so
        // there is no way to hold at an arbitrary level.
        guard !ChargingPowerState.nativeMode else {
            return (false, "Pause Charging is not available on macOS 27: the firmware cannot hold at an arbitrary level.")
        }
        chargingMode = .paused
        isSailingRechargeActive = false
        return evaluateState(force: true)
    }

    static func forceDischarge() -> (Bool, String?) {
        chargingMode = .forceDischarge
        isSailingRechargeActive = false
        return evaluateState(force: true)
    }

    static func cancelOverride() -> (Bool, String?) {
        chargingMode = .standard
        return evaluateState(force: true)
    }

    static func settingsChanged() {
        _ = evaluateState()
    }

    private static func handlePowerEvent() {
        _ = evaluateState()
    }

    private static func handlePercentEvent() {
        _ = evaluateState()
    }

    @discardableResult
    static func evaluateState(force: Bool = false) -> (Bool, String?) {
        ChargingPowerState.retryNativeSetupIfNeeded()
        let (percent, _) = IOKitHelper.getPercentRemaining()

        defer {
            ChargingPowerState.syncMagSafeState(percent: percent)
            logStateIfChanged(percent: percent)
        }

        // Heat Protection
        if ChargingSettings.enableHeatProtectionMode,
           let temp = IOKitHelper.getBatteryTemperature(),
           temp > Double(ChargingSettings.heatProtectionLimit)
        {
            ChargingPowerState.heatProtectionActive = true
            logger.info("Heat protection engaged (Temp: \(temp)°C)")

            if ChargingPowerState.nativeMode {
                // macOS 27: raise the PowerUI ceiling to (at least) current percent so the
                // firmware stops accepting charge now, without snapping below it into discharge.
                ChargingPowerState.applyNativePauseCeiling(atLeast: Int(percent))
                _ = ChargingPowerState.enablePowerAdapter(force: force)
                return ChargingPowerState.disableCharging(force: force)
            } else {
                // Legacy macOS 26: SMC inhibit
                _ = ChargingPowerState.enablePowerAdapter(force: force)
                return ChargingPowerState.disableCharging(force: force)
            }
        }
        ChargingPowerState.heatProtectionActive = false

        // Force Discharge
        if chargingMode == .forceDischarge {
            _ = ChargingPowerState.disableCharging(force: force)
            return ChargingPowerState.disablePowerAdapter(force: force)
        }

        // Pause is a one-shot hold at the current level; unplugging ends it.
        if chargingMode == .paused, !IOKitHelper.isDrawingUnlimitedPower() {
            chargingMode = .standard
        }
        if chargingMode == .paused {
            return applyPause(force: force)
        }

        // Charging Management Off
        if !ChargingSettings.manageCharging {
            isSailingRechargeActive = false
            if ChargingPowerState.nativeMode {
                ChargingPowerState.applyNativeLimit(100)
            }
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            return ChargingPowerState.enableCharging(force: force)
        }

        // Disconnected
        // Compared against the battery level below, so it must be the ceiling the firmware will really hold.
        let limit = ChargingPowerState.effectiveChargeLimit
        let isUnlimited = IOKitHelper.isDrawingUnlimitedPower()

        if !isUnlimited || !ChargingSettings.sailingMode || percent >= limit {
            isSailingRechargeActive = false
        }

        if !isUnlimited {
            chargingMode = .standard
            ChargingPowerState.endNativeTopUp()
            return ChargingPowerState.disableCharging(force: force)
        }

        // macOS 27 PowerUI path
        if ChargingPowerState.nativeMode {
            return evaluateStateNative(percent: percent, limit: limit, force: force)
        }
        
        if ChargingPowerState.dischargeOnlyFallback {
            return evaluateStateDischargeOnly(percent: percent, limit: limit, force: force)
        }

        // Legacy macOS 26 (inhibit-based — strictly restored)
        let sailingActive = ChargingSettings.sailingMode && chargingMode == .standard
        let sailingThreshold: UInt8 = sailingActive
            ? (limit >= ChargingSettings.sailingModeLimit ? limit - ChargingSettings.sailingModeLimit : 0)
            : 0

        if percent >= limit {
            if chargingMode == .toFull {
                _ = ChargingPowerState.enablePowerAdapter(force: force)
                return ChargingPowerState.enableCharging(force: force)
            } else {
                if ChargingSettings.automaticDischarge, percent > limit {
                    if ChargingPowerState.isPowerAdapterDisabled() || percent > limit + microChargeDeadbandPercent {
                        _ = ChargingPowerState.disablePowerAdapter(force: force)
                    } else {
                        _ = ChargingPowerState.enablePowerAdapter(force: force)
                    }
                } else {
                    _ = ChargingPowerState.enablePowerAdapter(force: force)
                }
                return ChargingPowerState.disableCharging(force: force)
            }
        } else {
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            if sailingActive, shouldHoldForSailing(percent: percent, resumeBelow: Int(sailingThreshold)) {
                if ChargingPowerState.isChargingDisabled() {
                    ChargingPowerState.syncMagSafeState(percent: percent)
                    return (true, nil)
                }
                return ChargingPowerState.disableCharging(force: force)
            }
            return ChargingPowerState.enableCharging(force: force)
        }
    }

    private static func shouldHoldForSailing(percent: UInt8, resumeBelow threshold: Int) -> Bool {
        if Int(percent) < threshold {
            isSailingRechargeActive = true
        }
        return !isSailingRechargeActive
    }

    private static func applyPause(force: Bool) -> (Bool, String?) {
        _ = ChargingPowerState.enablePowerAdapter(force: force)
        return ChargingPowerState.disableCharging(force: force)
    }

    // MARK: - macOS 27 PowerUI evaluation

    private static func powerUISailingThreshold(limit: UInt8, session: NativeChargeSession) -> Int? {
        guard ChargingSettings.sailingMode else { return nil }
        let raw = Int(limit) - Int(ChargingSettings.sailingModeLimit)
        guard let threshold = session.nearestLimit(atOrBelow: raw), threshold >= 80,
              threshold < Int(limit) else { return nil }
        return threshold
    }

    // MARK: - macOS 27 (PowerUI)
    @discardableResult
    private static func evaluateStateNative(percent: UInt8, limit: UInt8, force: Bool) -> (Bool, String?) {
        guard let session = ChargingPowerState.nativeSession else {
            return (false, "nativeSession unexpectedly nil")
        }

        let sailingActive = ChargingSettings.sailingMode && chargingMode == .standard
        let sailingThreshold = powerUISailingThreshold(limit: limit, session: session)

        // Top Up: lift the native limit (stored limit untouched) until 100% or cancel.
        try? session.endTopUpIfExpired()
        if chargingMode == .toFull {
            if percent < 100 {
                // enablePowerAdapter rewrites the native ceiling, which would cancel the temporary
                // lift, so it must run first and only when a discharge is actually in progress.
                if ChargingPowerState.isPowerAdapterDisabled() {
                    _ = ChargingPowerState.enablePowerAdapter(force: force)
                }
                do {
                    try session.beginTopUp()
                } catch {
                    logger.error("Top Up failed: \(error.localizedDescription)")
                    chargingMode = .standard
                    return (false, error.localizedDescription)
                }
                return ChargingPowerState.enableCharging(force: force)
            }
            // Top Up lasts until unplug: dropping back to the limit here would force-discharge a battery the user just filled on purpose.
            if ChargingPowerState.isPowerAdapterDisabled() {
                _ = ChargingPowerState.enablePowerAdapter(force: force)
            }
            return ChargingPowerState.enableCharging(force: force)
        }
        if session.isTopUpActive {
            do { try session.endTopUp() } catch {
                logger.error("Failed to re-arm charge limit after Top Up: \(error.localizedDescription)")
            }
        }

        if percent >= limit {
            // If they specifically ask for forced discharge, use it — disablePowerAdapter
            // sets its own ceiling (the configured limit itself, the real discharge target).
            // Otherwise, just raise the ceiling to avoid discharge, without ever setting it
            // BELOW the current percentage (which would make the firmware actively discharge).
            if ChargingSettings.automaticDischarge, percent > limit {
                if ChargingPowerState.isPowerAdapterDisabled() || percent > limit + microChargeDeadbandPercent {
                    _ = ChargingPowerState.disablePowerAdapter(force: force)
                } else {
                    // Inside deadband (e.g. 86). Quietly set native limit to the target limit
                    // so firmware handles the 1% overshoot. We do not call enablePowerAdapter()
                    // to avoid snapping the ceiling up to 90%, since powerDisabled is already false.
                    ChargingPowerState.applyNativeLimit(Int(limit))
                }
            } else {
                ChargingPowerState.applyNativePauseCeiling(atLeast: Int(percent))
                _ = ChargingPowerState.enablePowerAdapter(force: force)
            }
            return ChargingPowerState.disableCharging(force: force)
        } else if sailingActive, let threshold = sailingThreshold,
                  shouldHoldForSailing(percent: percent, resumeBelow: threshold) {
            // Sailing zone
            // Raise the ceiling to (at least) current percent to pause charging without draining
            ChargingPowerState.applyNativePauseCeiling(atLeast: Int(percent))
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            if ChargingPowerState.isChargingDisabled() {
                ChargingPowerState.syncMagSafeState(percent: percent)
                return (true, nil)
            }
            return ChargingPowerState.disableCharging(force: force)
        } else {
            // Below threshold (or sailing off): charge to limit
            ChargingPowerState.applyNativeLimit(Int(limit))
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            return ChargingPowerState.enableCharging(force: force)
        }
    }
    
    // MARK: - macOS 15.8 Fallback
    
    @discardableResult
    private static func evaluateStateDischargeOnly(percent: UInt8, limit: UInt8, force: Bool) -> (Bool, String?) {
        if chargingMode == .toFull {
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            return (true, nil)
        }
        
        // On macOS 27 without PowerUI, pausing is physically impossible. 
        // We must bounce between the limit and an upper trigger threshold.
        // We do not discharge down to sailing threshold because it forces a deep physical battery drain.
        if percent >= limit {
            if ChargingSettings.automaticDischarge {
                let triggerLimit = min(100, Int(limit) + dischargeOnlyDeadbandPercent)
                if Int(percent) > triggerLimit {
                    _ = ChargingPowerState.disablePowerAdapter(force: force)
                } else {
                    // Inside deadband (e.g. 85-86): maintain current state
                    if force {
                        if ChargingPowerState.isPowerAdapterDisabled() {
                            _ = ChargingPowerState.disablePowerAdapter(force: true)
                        } else {
                            _ = ChargingPowerState.enablePowerAdapter(force: true)
                        }
                    }
                }
            } else {
                _ = ChargingPowerState.enablePowerAdapter(force: force)
            }
            return (true, nil)
        } else {
            _ = ChargingPowerState.enablePowerAdapter(force: force)
            return (true, nil)
        }
    }
}

@MainActor
enum PowerEvents {
    private static func err_system(_ x: UInt32) -> UInt32 {
        return (x & 0x3F) << 26
    }

    private static func err_sub(_ x: UInt32) -> UInt32 {
        return (x & 0xFFF) << 14
    }

    private static let sys_iokit = err_system(0x38)
    private static let sub_iokit_common = err_sub(0)
    private static func iokit_common_msg(_ message: UInt32) -> UInt32 {
        return sys_iokit | sub_iokit_common | message
    }

    static let kIOMessageCanSystemSleep = iokit_common_msg(0x270)
    static let kIOMessageSystemWillSleep = iokit_common_msg(0x280)
    static let kIOMessageSystemHasPoweredOn = iokit_common_msg(0x300)

    private static var notifyPortRef: IONotificationPortRef?
    private static var notifierObject: io_object_t = IO_OBJECT_NULL
    private(set) static var root_port: io_connect_t = IO_OBJECT_NULL

    static func register(callback: @escaping IOServiceInterestCallback) -> Bool {
        assert(root_port == IO_OBJECT_NULL)
        assert(notifyPortRef == nil)
        assert(notifierObject == IO_OBJECT_NULL)

        root_port = IORegisterForSystemPower(
            nil,
            &notifyPortRef,
            callback,
            &notifierObject
        )
        guard root_port != IO_OBJECT_NULL else {
            return false
        }

        assert(notifyPortRef != nil)
        assert(notifierObject != IO_OBJECT_NULL)

        IONotificationPortSetDispatchQueue(
            notifyPortRef!,
            DispatchQueue.main
        )

        return true
    }

    static func deregister() {
        assert(root_port != IO_OBJECT_NULL)
        assert(notifyPortRef != nil)
        assert(notifierObject != IO_OBJECT_NULL)

        IODeregisterForSystemPower(&notifierObject)
        IOServiceClose(root_port)
        IONotificationPortDestroy(notifyPortRef!)

        root_port = IO_OBJECT_NULL
        notifyPortRef = nil
        notifierObject = IO_OBJECT_NULL
    }
}
