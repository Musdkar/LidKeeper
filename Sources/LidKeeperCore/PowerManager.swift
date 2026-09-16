import Foundation
import IOKit
import IOKit.ps

public struct BatterySnapshot: Equatable, Sendable {
    public let percent: Int?
    public let isOnACPower: Bool

    public static let unknown = BatterySnapshot(percent: nil, isOnACPower: false)

    public init(percent: Int?, isOnACPower: Bool) {
        self.percent = percent
        self.isOnACPower = isOnACPower
    }

    public var summary: String {
        if isOnACPower {
            if let percent {
                return "接通电源 · 电量 \(percent)%"
            }
            return "接通电源"
        }

        if let percent {
            return "电池供电 · 电量 \(percent)%"
        }
        return "电池状态未知"
    }
}

public enum WriteAuthorization: Sendable {
    case promptIfNeeded
    case unattendedOnly
}

public enum PowerManagerError: LocalizedError, Sendable {
    case sleepStateUnavailable(String)
    case batteryStateUnavailable(String)
    case commandFailed(String)
    case authorizationCancelled
    case unattendedControlUnavailable
    case stateVerificationFailed(expected: Bool, actual: Bool)
    case observationUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .sleepStateUnavailable(let detail):
            return detail.isEmpty ? "无法从 IOPMrootDomain 读取 SleepDisabled。" : detail
        case .batteryStateUnavailable(let detail):
            return detail.isEmpty ? "无法读取电池状态。" : detail
        case .commandFailed(let detail):
            return detail.isEmpty ? "系统命令执行失败。" : detail
        case .authorizationCancelled:
            return "系统授权已取消；支持 Touch ID 时可以使用指纹完成认证。"
        case .unattendedControlUnavailable:
            return "尚未安装无人值守控制权限；自动保护不会弹出认证窗口。"
        case .stateVerificationFailed(let expected, let actual):
            return "系统状态校验失败：期望 SleepDisabled \(expected ? 1 : 0)，实际为 \(actual ? 1 : 0)。"
        case .observationUnavailable(let detail):
            return detail.isEmpty ? "无法建立 SleepDisabled 连续状态观察。" : detail
        }
    }
}

private struct CommandResult: Sendable {
    let status: Int32
    let standardOutput: String
    let standardError: String
}

private actor CommandRunner {
    func run(_ executablePath: String, arguments: [String]) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments
                process.standardOutput = outputPipe
                process.standardError = errorPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    continuation.resume(throwing: PowerManagerError.commandFailed(error.localizedDescription))
                    return
                }

                let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus,
                    standardOutput: String(data: outputData, encoding: .utf8) ?? "",
                    standardError: String(data: errorData, encoding: .utf8) ?? ""
                ))
            }
        }
    }

    /// Runs one fixed executable through macOS's Authorization Services
    /// command-line bridge. The authorization UI belongs to macOS, so the
    /// system can choose Touch ID or another configured authentication method.
    /// The app never receives or stores a password, and no shell is involved.
    func runAsAdministrator(
        toolPath: String,
        arguments: [String]
    ) async throws -> CommandResult {
        try await run(
            "/usr/bin/security",
            arguments: ["execute-with-privileges", toolPath] + arguments
        )
    }
}

public struct PowerManager: Sendable {
    private let commandRunner: CommandRunner
    private let sudoersURL = URL(fileURLWithPath: "/etc/sudoers.d/com.kalieri.LidKeeper")

    public init() {
        commandRunner = CommandRunner()
    }

    public func readSleepDisabled() throws -> Bool {
        let matching = IOServiceMatching("IOPMrootDomain")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            throw PowerManagerError.sleepStateUnavailable("找不到 IOPMrootDomain。")
        }
        defer { IOObjectRelease(service) }

        guard let unmanagedValue = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        ) else {
            throw PowerManagerError.sleepStateUnavailable("IOPMrootDomain 没有 SleepDisabled 属性。")
        }

        let value = unmanagedValue.takeRetainedValue()
        if CFGetTypeID(value) == CFBooleanGetTypeID() {
            let boolean = unsafeDowncast(value, to: CFBoolean.self)
            return CFBooleanGetValue(boolean)
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            switch string.lowercased() {
            case "yes", "true", "1":
                return true
            case "no", "false", "0":
                return false
            default:
                break
            }
        }

        throw PowerManagerError.sleepStateUnavailable("无法解析 IOPMrootDomain 的 SleepDisabled 属性。")
    }

    public func readBatterySnapshot() throws -> BatterySnapshot {
        guard let unmanagedInfo = IOPSCopyPowerSourcesInfo() else {
            throw PowerManagerError.batteryStateUnavailable("IOKit 没有返回电源信息。")
        }
        let info = unmanagedInfo.takeRetainedValue()

        let powerSourceType = IOPSGetProvidingPowerSourceType(info)?
            .takeUnretainedValue() as String?
        let isOnACPower = powerSourceType == kIOPMACPowerKey
        guard let unmanagedSourceList = IOPSCopyPowerSourcesList(info) else {
            throw PowerManagerError.batteryStateUnavailable("IOKit 没有返回电源列表。")
        }
        let sourceList = unmanagedSourceList.takeRetainedValue() as [CFTypeRef]

        var percentage: Int?
        for source in sourceList {
            guard let unmanagedDescription = IOPSGetPowerSourceDescription(info, source) else {
                continue
            }
            let description = unmanagedDescription.takeUnretainedValue() as NSDictionary
            if let currentCapacity = description[kIOPSCurrentCapacityKey] as? NSNumber {
                percentage = currentCapacity.intValue
                break
            }
        }

        return BatterySnapshot(percent: percentage, isOnACPower: isOnACPower)
    }

    public func setSleepDisabled(
        _ enabled: Bool,
        authorization: WriteAuthorization
    ) async throws {
        let value = enabled ? "1" : "0"

        let unattendedSucceeded: Bool
        do {
            unattendedSucceeded = try await runUnattendedCommand(value: value)
        } catch {
            unattendedSucceeded = false
        }

        if unattendedSucceeded {
            try verifySleepState(expected: enabled)
            return
        }

        guard authorization == .promptIfNeeded else {
            throw PowerManagerError.unattendedControlUnavailable
        }

        let result = try await commandRunner.runAsAdministrator(
            toolPath: "/usr/bin/pmset",
            arguments: ["-a", "disablesleep", value]
        )
        guard result.status == 0 else {
            let detail = result.standardError + result.standardOutput
            if detail.lowercased().contains("user canceled")
                || detail.lowercased().contains("user cancelled") {
                throw PowerManagerError.authorizationCancelled
            }
            throw PowerManagerError.commandFailed(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        try verifySleepState(expected: enabled)
    }

    public func unattendedControlAvailable() -> Bool {
        guard let contents = try? String(contentsOf: sudoersURL, encoding: .utf8) else {
            return false
        }

        let expected = "\(NSUserName()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
        guard contents == expected else {
            return false
        }

        guard let attributes = try? FileManager.default.attributesOfItem(atPath: sudoersURL.path),
              let permissions = attributes[.posixPermissions] as? NSNumber,
              let owner = attributes[.ownerAccountID] as? NSNumber,
              let group = attributes[.groupOwnerAccountID] as? NSNumber else {
            return false
        }

        return permissions.intValue == 0o440 && owner.intValue == 0 && group.intValue == 0
    }

    private func runUnattendedCommand(value: String) async throws -> Bool {
        let result = try await commandRunner.run(
            "/usr/bin/sudo",
            arguments: ["-n", "/usr/bin/pmset", "-a", "disablesleep", value]
        )
        return result.status == 0
    }

    private func verifySleepState(expected: Bool) throws {
        let actual = try readSleepDisabled()
        guard actual == expected else {
            throw PowerManagerError.stateVerificationFailed(expected: expected, actual: actual)
        }
    }
}
