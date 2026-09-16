import Foundation

public struct ProtectionInputs: Equatable, Sendable {
    public let sleepDisabled: Bool
    public let hasLidKeeperOwnership: Bool
    public let unattendedControlAvailable: Bool
    public let lowPowerProtectionEnabled: Bool
    public let isOnACPower: Bool
    public let batteryPercent: Int?
    public let lowPowerThreshold: Int
    public let thermalProtectionTriggered: Bool
    public let lowPowerModeProtectionEnabled: Bool
    public let lowPowerModeEnabled: Bool
    public let autoOffExpired: Bool

    public init(
        sleepDisabled: Bool,
        hasLidKeeperOwnership: Bool,
        unattendedControlAvailable: Bool,
        lowPowerProtectionEnabled: Bool,
        isOnACPower: Bool,
        batteryPercent: Int?,
        lowPowerThreshold: Int,
        thermalProtectionTriggered: Bool,
        lowPowerModeProtectionEnabled: Bool,
        lowPowerModeEnabled: Bool,
        autoOffExpired: Bool
    ) {
        self.sleepDisabled = sleepDisabled
        self.hasLidKeeperOwnership = hasLidKeeperOwnership
        self.unattendedControlAvailable = unattendedControlAvailable
        self.lowPowerProtectionEnabled = lowPowerProtectionEnabled
        self.isOnACPower = isOnACPower
        self.batteryPercent = batteryPercent
        self.lowPowerThreshold = lowPowerThreshold
        self.thermalProtectionTriggered = thermalProtectionTriggered
        self.lowPowerModeProtectionEnabled = lowPowerModeProtectionEnabled
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.autoOffExpired = autoOffExpired
    }
}

public enum ProtectionReason: Equatable, Sendable {
    case lowBattery(threshold: Int)
    case thermal
    case lowPowerMode
    case timer

    public var summary: String {
        switch self {
        case .lowBattery(let threshold):
            return "电量低于 \(threshold)%"
        case .thermal:
            return "系统进入严重或临界热状态"
        case .lowPowerMode:
            return "系统进入低电量模式"
        case .timer:
            return "自动关闭计时结束"
        }
    }
}

public enum ProtectionDecision: Equatable, Sendable {
    case doNothing
    case leaveExternalState
    case waitForUnattended(ProtectionReason)
    case disable(ProtectionReason)
}

public enum SafetyPolicy {
    public static func decision(for inputs: ProtectionInputs) -> ProtectionDecision {
        guard inputs.sleepDisabled else {
            return .doNothing
        }
        guard inputs.hasLidKeeperOwnership else {
            return .leaveExternalState
        }

        let reason: ProtectionReason?
        if inputs.lowPowerProtectionEnabled,
           !inputs.isOnACPower,
           let batteryPercent = inputs.batteryPercent,
           batteryPercent < inputs.lowPowerThreshold {
            reason = .lowBattery(threshold: inputs.lowPowerThreshold)
        } else if inputs.thermalProtectionTriggered {
            reason = .thermal
        } else if inputs.lowPowerModeProtectionEnabled,
                  inputs.lowPowerModeEnabled {
            reason = .lowPowerMode
        } else if inputs.autoOffExpired {
            reason = .timer
        } else {
            reason = nil
        }

        guard let reason else {
            return .doNothing
        }
        return inputs.unattendedControlAvailable
            ? .disable(reason)
            : .waitForUnattended(reason)
    }
}

public enum RetryBackoff {
    public static func seconds(forFailureCount failureCount: Int) -> TimeInterval {
        let clampedCount = min(max(failureCount, 1), 6)
        return TimeInterval(min(300, 30 * Int(pow(2.0, Double(clampedCount - 1)))))
    }
}
