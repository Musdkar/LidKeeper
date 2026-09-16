import AppKit
import Foundation
import LidKeeperCore
import ServiceManagement
import SwiftUI

enum SleepStatus: Equatable {
    case checking
    case disabled
    case enabledOwned
    case enabledExternal
    case staleOwned
    case unavailable

    var title: String {
        switch self {
        case .checking:
            return "正在检查系统状态"
        case .disabled:
            return "合盖运行已关闭"
        case .enabledOwned:
            return "合盖运行已开启"
        case .enabledExternal:
            return "系统禁止睡眠（外部）"
        case .staleOwned:
            return "上次会话未正常结束"
        case .unavailable:
            return "无法读取系统状态"
        }
    }

    var detail: String {
        switch self {
        case .checking:
            return "正在读取实时 SleepDisabled"
        case .disabled:
            return "合盖后按系统设置进入睡眠"
        case .enabledOwned:
            return "LidKeeper 正在保持系统唤醒"
        case .enabledExternal:
            return "系统已被其他设置或程序保持唤醒"
        case .staleOwned:
            return "已检测到 LidKeeper 会话，但心跳已失联"
        case .unavailable:
            return "无法从 IOPMrootDomain 读取状态"
        }
    }

    var menuBarTitle: String {
        switch self {
        case .checking:
            return "检查中"
        case .disabled:
            return "合盖睡眠"
        case .enabledOwned:
            return "合盖运行"
        case .enabledExternal:
            return "外部保持唤醒"
        case .staleOwned:
            return "会话待恢复"
        case .unavailable:
            return "状态未知"
        }
    }

    var symbolName: String {
        switch self {
        case .checking:
            return "arrow.triangle.2.circlepath"
        case .disabled:
            return "moon.fill"
        case .enabledOwned:
            return "sun.max.fill"
        case .enabledExternal:
            return "sun.max.fill"
        case .staleOwned:
            return "exclamationmark.triangle"
        case .unavailable:
            return "exclamationmark.triangle"
        }
    }

    var isSleepDisabled: Bool {
        switch self {
        case .enabledOwned, .enabledExternal, .staleOwned:
            return true
        case .checking, .disabled, .unavailable:
            return false
        }
    }

    var isOwnedSession: Bool {
        self == .enabledOwned
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let autoOffOptions: [Int] = [0, 30, 60, 120, 240, 480]

    @Published private(set) var status: SleepStatus = .checking
    @Published private(set) var battery = BatterySnapshot.unknown
    @Published private(set) var batteryReadError: String?
    @Published private(set) var isBusy = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var message: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var unattendedProtectionAvailable = false
    @Published private(set) var thermalState = ProcessInfo.ThermalState.nominal
    @Published private(set) var lowPowerModeEnabled = false
    @Published private(set) var activeAutoOffAt: Date?
    @Published var showKeepStateWarning = false
    @Published var showForceCloseWarning = false

    @Published var lowPowerProtectionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(lowPowerProtectionEnabled, forKey: Self.protectionKey)
        }
    }

    @Published var lowPowerThreshold: Int {
        didSet {
            UserDefaults.standard.set(lowPowerThreshold, forKey: Self.thresholdKey)
        }
    }

    @Published var thermalProtectionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(thermalProtectionEnabled, forKey: Self.thermalProtectionKey)
        }
    }

    @Published var lowPowerModeProtectionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(lowPowerModeProtectionEnabled, forKey: Self.lowPowerModeProtectionKey)
        }
    }

    @Published var autoOffMinutes: Int {
        didSet {
            UserDefaults.standard.set(autoOffMinutes, forKey: Self.autoOffKey)
            if oldValue != autoOffMinutes {
                Task { @MainActor [weak self] in
                    await self?.rescheduleActiveSession()
                }
            }
        }
    }

    @Published private(set) var launchAtLoginEnabled = false

    private static let protectionKey = "lowPowerProtectionEnabled"
    private static let thresholdKey = "lowPowerThreshold"
    private static let thermalProtectionKey = "thermalProtectionEnabled"
    private static let lowPowerModeProtectionKey = "lowPowerModeProtectionEnabled"
    private static let autoOffKey = "autoOffMinutes"
    private static let observerFreshness: TimeInterval = 15
    private static let healthResponseFreshness: TimeInterval = 5

    private let powerManager = PowerManager()
    private let sessionStore = SessionStore()
    private let observationStore = SleepObservationStore()
    private let watchdogHealthClient = WatchdogHealthClient()
    private var monitorTask: Task<Void, Never>?
    private var automaticRetryUptime: TimeInterval?
    private var automaticFailureCount = 0
    private var activeAutoOffUptime: TimeInterval?

    init() {
        UserDefaults.standard.register(defaults: [
            Self.protectionKey: true,
            Self.thresholdKey: 20,
            Self.thermalProtectionKey: true,
            Self.lowPowerModeProtectionKey: true,
            Self.autoOffKey: 0
        ])

        lowPowerProtectionEnabled = UserDefaults.standard.bool(forKey: Self.protectionKey)
        lowPowerThreshold = max(5, min(50, UserDefaults.standard.integer(forKey: Self.thresholdKey)))
        thermalProtectionEnabled = UserDefaults.standard.bool(forKey: Self.thermalProtectionKey)
        lowPowerModeProtectionEnabled = UserDefaults.standard.bool(forKey: Self.lowPowerModeProtectionKey)

        let storedAutoOff = UserDefaults.standard.integer(forKey: Self.autoOffKey)
        autoOffMinutes = Self.autoOffOptions.contains(storedAutoOff) ? storedAutoOff : 0

        if #available(macOS 13.0, *) {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        }

        startMonitoring()
    }

    deinit {
        monitorTask?.cancel()
    }

    func refreshNow() async {
        errorMessage = nil
        await refreshAndProtectIfNeeded()
    }

    func requestToggle() {
        guard !isBusy else { return }
        if status == .staleOwned || status == .enabledExternal {
            showForceCloseWarning = true
        } else {
            Task { @MainActor [weak self] in
                await self?.toggleLidMode()
            }
        }
    }

    func confirmForceClose() async {
        showForceCloseWarning = false
        await forceDisableGlobalSleep()
    }

    func toggleLidMode() async {
        guard !isBusy else { return }

        switch status {
        case .checking, .unavailable:
            await refreshAndProtectIfNeeded()
        case .disabled:
            await enableLidMode()
        case .enabledOwned:
            await disableGlobalSleep(
                requiringFreshOwnership: true,
                successMessage: "已恢复正常合盖睡眠。"
            )
        case .staleOwned, .enabledExternal:
            await forceDisableGlobalSleep()
        }
    }

    private func enableLidMode() async {
        guard !isBusy else { return }

        do {
            let liveState = try powerManager.readSleepDisabled()
            guard !liveState else {
                await refreshAndProtectIfNeeded()
                return
            }
        } catch {
            errorMessage = friendlyError(error)
            status = .unavailable
            return
        }

        if lowPowerProtectionEnabled,
           !battery.isOnACPower,
           let percent = battery.percent,
           percent < lowPowerThreshold {
            errorMessage = "当前电量 \(percent)%，低于保护阈值 \(lowPowerThreshold)%；请接通电源或先关闭低电量保护后再开启。"
            return
        }

        isBusy = true
        message = nil
        errorMessage = nil

        do {
            let observationBeforeEnable = try? observationStore.load()
            try await powerManager.setSleepDisabled(true, authorization: .promptIfNeeded)

            let startedAt = Date()
            let startedUptime = SystemClock.uptime
            let autoOffDuration = autoOffMinutes > 0
                ? TimeInterval(autoOffMinutes * 60)
                : nil
            let autoOffAt = autoOffDuration.map { startedAt.addingTimeInterval($0) }
            let autoOffUptime = autoOffDuration.map { startedUptime + $0 }
            let observationAfterEnable = await waitForObservationAfterEnable(
                before: observationBeforeEnable
            )
            let session = OwnedSession(
                observationID: observationAfterEnable?.observerID,
                observationGeneration: observationAfterEnable?.generation,
                previousSleepDisabled: false,
                startedAt: startedAt,
                startedUptime: startedUptime,
                lastHeartbeat: startedAt,
                lastHeartbeatUptime: startedUptime,
                autoOffAt: autoOffAt,
                autoOffUptime: autoOffUptime
            )
            do {
                try sessionStore.save(session)
            } catch {
                // Do not attempt a compensating pmset write here. The
                // global boolean has no compare-and-swap, so a rollback
                // could close another program's state after a race. Keep
                // the current state and require an explicit user action.
                throw PowerManagerError.commandFailed("无法保存 LidKeeper ownership；为避免误关闭其他程序，保留当前系统状态，请手动确认关闭。\n\(friendlyError(error))")
            }
            if unattendedProtectionAvailable,
               observationBeforeEnable != nil,
               observationAfterEnable == nil {
                errorMessage = "watchdog 未能确认连续 observation；本次会话不会启用无人值守状态证明。"
            }
            message = "已开启系统级合盖运行。"

            automaticRetryUptime = nil
            automaticFailureCount = 0
            isBusy = false
            await refreshAndProtectIfNeeded()
        } catch {
            isBusy = false
            errorMessage = friendlyError(error)
            await refreshAndProtectIfNeeded()
        }
    }

    private func forceDisableGlobalSleep() async {
        await disableGlobalSleep(
            requiringFreshOwnership: false,
            successMessage: "已关闭全局 SleepDisabled。"
        )
    }

    private func disableGlobalSleep(
        requiringFreshOwnership: Bool,
        successMessage: String
    ) async {
        guard !isBusy else { return }
        isBusy = true
        message = nil
        errorMessage = nil

        do {
            if requiringFreshOwnership {
                guard await revalidateOwnershipImmediatelyBeforeWrite() else {
                    isBusy = false
                    return
                }
            } else {
                // Force-close is deliberately one-way. A state change while
                // the confirmation dialog was open can only become a no-op;
                // it can never turn the command into pmset ... 1.
                guard try powerManager.readSleepDisabled() else {
                    try? sessionStore.clear()
                    isBusy = false
                    message = "系统状态已经关闭。"
                    await refreshAndProtectIfNeeded()
                    return
                }
            }

            try await powerManager.setSleepDisabled(false, authorization: .promptIfNeeded)
            try? sessionStore.clear()
            isBusy = false
            automaticRetryUptime = nil
            automaticFailureCount = 0
            activeAutoOffAt = nil
            activeAutoOffUptime = nil
            message = successMessage
            await refreshAndProtectIfNeeded()
        } catch {
            isBusy = false
            errorMessage = friendlyError(error)
            await refreshAndProtectIfNeeded()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else {
            errorMessage = "当前系统不支持现代登录项注册。"
            return
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: "launchAtLoginEnabled")
            message = enabled ? "已启用登录时自动启动。" : "已关闭登录时自动启动。"
        } catch {
            errorMessage = "登录项设置失败：\(friendlyError(error))"
        }
    }

    func quit(keepingSystemState: Bool) async {
        guard !isBusy else { return }

        if keepingSystemState {
            // Explicitly abandoning the sentinel tells the watchdog that the
            // user chose to keep the global setting after quitting.
            try? sessionStore.clear()
            NSApplication.shared.terminate(nil)
            return
        }

        // A stale session is not proven ownership. Safe quit must never turn
        // that uncertainty into a global pmset write; it only abandons the
        // local sentinel and preserves the current system state.
        guard status == .enabledOwned else {
            try? sessionStore.clear()
            NSApplication.shared.terminate(nil)
            return
        }

        isBusy = true
        guard await revalidateOwnershipImmediatelyBeforeWrite() else {
            isBusy = false
            return
        }
        do {
            try await powerManager.setSleepDisabled(false, authorization: .promptIfNeeded)
            try? sessionStore.clear()
            NSApplication.shared.terminate(nil)
        } catch {
            isBusy = false
            errorMessage = "安全退出未完成：\(friendlyError(error))"
        }
    }

    var autoOffSummary: String {
        guard autoOffMinutes > 0 else { return "永不自动关闭" }
        if let activeAutoOffUptime {
            let remaining = max(0, Int((activeAutoOffUptime - SystemClock.uptime).rounded(.up)))
            return "剩余 \(formatDuration(remaining))"
        }
        return "开启后 \(formatDuration(autoOffMinutes * 60)) 自动关闭"
    }

    var thermalSummary: String {
        switch thermalState {
        case .nominal:
            return "正常"
        case .fair:
            return "偏高"
        case .serious:
            return "严重"
        case .critical:
            return "临界"
        @unknown default:
            return "未知"
        }
    }

    private func startMonitoring() {
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self {
                    await self.refreshAndProtectIfNeeded()
                }

                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    return
                }
            }
        }
    }

    private func refreshAndProtectIfNeeded() async {
        guard !isBusy else { return }

        let sleepDisabled: Bool
        do {
            // Sleep state is authoritative and intentionally independent from
            // battery reads. A battery API failure must not hide the switch.
            sleepDisabled = try powerManager.readSleepDisabled()
        } catch {
            status = .unavailable
            lastUpdated = Date()
            errorMessage = friendlyError(error)
            return
        }

        do {
            battery = try powerManager.readBatterySnapshot()
            batteryReadError = nil
        } catch {
            battery = .unknown
            batteryReadError = friendlyError(error)
        }

        thermalState = ProcessInfo.processInfo.thermalState
        lowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        unattendedProtectionAvailable = powerManager.unattendedControlAvailable()
        lastUpdated = Date()

        var session: OwnedSession?
        do {
            session = try sessionStore.load()
        } catch {
            session = nil
            errorMessage = "无法读取 LidKeeper ownership；为安全起见不会自动关闭外部状态。"
        }

        var observationLedger: SleepObservationLedger?
        var observationReadFailed = false
        do {
            observationLedger = try observationStore.load()
        } catch {
            observationReadFailed = true
            observationLedger = nil
            errorMessage = "无法读取 watchdog observation ledger；为安全起见不会自动执行无人值守恢复。"
        }

        let currentBootID = SystemIdentity.currentBootID()
        let sessionBelongsToCurrentBoot: (OwnedSession) -> Bool = { session in
            currentBootID != "unknown"
                && session.bootID == currentBootID
                && session.ownershipToken != "legacy"
        }

        if !sleepDisabled {
            if session != nil {
                try? sessionStore.clear()
            }
            activeAutoOffAt = nil
            activeAutoOffUptime = nil
            status = .disabled
        } else if let session,
                  session.previousSleepDisabled == false,
                  sessionBelongsToCurrentBoot(session) {
            activeAutoOffAt = session.autoOffAt
            activeAutoOffUptime = session.autoOffUptime
            let currentUptime = SystemClock.uptime
            let isStale: Bool
            if let lastHeartbeatUptime = session.lastHeartbeatUptime,
               currentUptime >= lastHeartbeatUptime {
                isStale = currentUptime - lastHeartbeatUptime > 90
            } else {
                // Legacy or clock-inconsistent sessions never qualify for
                // automatic recovery; the user can explicitly close them.
                isStale = true
            }
            let observationIsContinuous: Bool
            if observationReadFailed {
                observationIsContinuous = false
            } else if let observationLedger {
                let observerHeartbeatIsFresh = observationLedger.observerHeartbeatUptime >= 0
                    && currentUptime >= observationLedger.observerHeartbeatUptime
                    && currentUptime - observationLedger.observerHeartbeatUptime <= Self.observerFreshness
                observationIsContinuous = observerHeartbeatIsFresh
                    && session.observationID == observationLedger.observerID
                    && session.observationGeneration == observationLedger.generation
                    && observationLedger.bootID == currentBootID
                    && observationLedger.sleepDisabled
            } else {
                // No ledger is acceptable only when the strict unattended
                // installation is absent. If sudoers says it is installed,
                // a missing ledger means the observer is unhealthy.
                observationIsContinuous = !unattendedProtectionAvailable
            }

            status = isStale || !observationIsContinuous ? .staleOwned : .enabledOwned

            if !isStale && observationIsContinuous {
                var heartbeat = session
                heartbeat.lastHeartbeat = Date()
                heartbeat.lastHeartbeatUptime = currentUptime
                do {
                    try sessionStore.save(heartbeat)
                } catch {
                    errorMessage = "无法更新安全心跳；若应用失联，系统状态会保留，请手动确认关闭。"
                }
            } else if !observationIsContinuous {
                errorMessage = "watchdog observation 已中断；不会自动关闭全局 SleepDisabled，请手动确认。"
            }
        } else {
            // A true global state without our sentinel belongs to the system
            // or another tool. Automatic protection must not touch it.
            activeAutoOffAt = nil
            activeAutoOffUptime = nil
            status = .enabledExternal
            if session != nil {
                try? sessionStore.clear()
            }
        }

        await protectIfNeeded()
    }

    private func waitForObservationAfterEnable(
        before: SleepObservationLedger?
    ) async -> SleepObservationLedger? {
        // `try?` over an optional-returning load flattens to an optional ledger;
        // an absent ledger means unattended observation was not installed.
        guard let before,
              before.bootID == SystemIdentity.currentBootID(),
              before.sleepDisabled == false else {
            return nil
        }

        let expectedGeneration = before.generation &+ 1
        for _ in 0..<15 {
            if let current = try? observationStore.load(),
               current.bootID == before.bootID,
               current.observerID == before.observerID,
               current.generation == expectedGeneration,
               current.sleepDisabled,
               current.observerHeartbeatUptime >= 0,
               SystemClock.uptime >= current.observerHeartbeatUptime,
               SystemClock.uptime - current.observerHeartbeatUptime <= Self.observerFreshness {
                return current
            }

            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Revalidates all ownership inputs immediately before an automatic or
    /// safe ownership-based `pmset 0`. Cached `status` is never sufficient:
    /// the watchdog may have died or invalidated its ledger since the last
    /// 30-second UI refresh.
    private func revalidateOwnershipImmediatelyBeforeWrite() async -> Bool {
        let liveState: Bool
        do {
            liveState = try powerManager.readSleepDisabled()
        } catch {
            status = .unavailable
            errorMessage = "无法在写入前读取 SleepDisabled：\(friendlyError(error))"
            return false
        }

        guard liveState else {
            try? sessionStore.clear()
            activeAutoOffAt = nil
            activeAutoOffUptime = nil
            status = .disabled
            message = "系统状态已经关闭。"
            return false
        }

        let session: OwnedSession
        do {
            guard let loaded = try sessionStore.load() else {
                status = .staleOwned
                errorMessage = "LidKeeper ownership 已消失；不会写入全局 SleepDisabled。"
                return false
            }
            session = loaded
        } catch {
            status = .staleOwned
            errorMessage = "无法重新读取 LidKeeper ownership；不会写入全局 SleepDisabled。"
            return false
        }

        let currentBootID = SystemIdentity.currentBootID()
        let now = SystemClock.uptime
        guard session.previousSleepDisabled == false,
              session.ownershipToken != "legacy",
              currentBootID != "unknown",
              session.bootID == currentBootID,
              let lastHeartbeatUptime = session.lastHeartbeatUptime,
              lastHeartbeatUptime >= 0,
              now >= lastHeartbeatUptime,
              now - lastHeartbeatUptime <= 90 else {
            status = .staleOwned
            errorMessage = "LidKeeper ownership 已过期或不属于当前启动；不会写入全局 SleepDisabled。"
            return false
        }

        let helperAvailable = powerManager.unattendedControlAvailable()
        unattendedProtectionAvailable = helperAvailable
        let needsWatchdogProof = helperAvailable || session.observationID != nil
        guard needsWatchdogProof else {
            // Without the optional unattended installation, this is a direct
            // foreground session. Its live state, current boot and fresh
            // monotonic app heartbeat have just been rechecked above.
            return true
        }

        let ledger: SleepObservationLedger
        do {
            guard let loaded = try observationStore.load() else {
                status = .staleOwned
                errorMessage = "watchdog observation ledger 不存在；不会写入全局 SleepDisabled。"
                return false
            }
            ledger = loaded
        } catch {
            status = .staleOwned
            errorMessage = "watchdog observation ledger 无法读取；不会写入全局 SleepDisabled。"
            return false
        }

        guard ledger.bootID == currentBootID,
              ledger.observerID == session.observationID,
              ledger.generation == session.observationGeneration,
              ledger.sleepDisabled,
              ledger.observerHeartbeatUptime >= 0,
              now >= ledger.observerHeartbeatUptime,
              now - ledger.observerHeartbeatUptime <= Self.observerFreshness else {
            status = .staleOwned
            errorMessage = "watchdog observation 已过期；请明确确认后再关闭全局 SleepDisabled。"
            return false
        }

        let health: WatchdogHealthSnapshot
        do {
            health = try await watchdogHealthClient.request(timeout: 1.0)
        } catch {
            status = .staleOwned
            errorMessage = "无法向 watchdog 完成实时健康检查；不会写入全局 SleepDisabled。"
            return false
        }

        let responseNow = SystemClock.uptime
        guard health.bootID == currentBootID,
              health.observerID == ledger.observerID,
              health.generation == ledger.generation,
              health.sleepDisabled,
              health.observerHeartbeatUptime >= 0,
              responseNow >= health.observerHeartbeatUptime,
              responseNow - health.observerHeartbeatUptime <= Self.observerFreshness,
              health.respondedAtUptime >= 0,
              responseNow >= health.respondedAtUptime,
              responseNow - health.respondedAtUptime <= Self.healthResponseFreshness else {
            status = .staleOwned
            errorMessage = "watchdog 实时健康检查未通过；不会写入全局 SleepDisabled。"
            return false
        }

        return true
    }

    private func protectIfNeeded() async {
        guard status == .enabledOwned,
              !isBusy,
              SystemClock.uptime >= (automaticRetryUptime ?? 0) else {
            return
        }

        let decision = SafetyPolicy.decision(for: ProtectionInputs(
            sleepDisabled: status.isSleepDisabled,
            hasLidKeeperOwnership: status == .enabledOwned,
            unattendedControlAvailable: unattendedProtectionAvailable,
            lowPowerProtectionEnabled: lowPowerProtectionEnabled,
            isOnACPower: battery.isOnACPower,
            batteryPercent: battery.percent,
            lowPowerThreshold: lowPowerThreshold,
            thermalProtectionTriggered: thermalProtectionEnabled
                && (thermalState == .serious || thermalState == .critical),
            lowPowerModeProtectionEnabled: lowPowerModeProtectionEnabled,
            lowPowerModeEnabled: lowPowerModeEnabled,
            autoOffExpired: activeAutoOffUptime.map { $0 <= SystemClock.uptime } ?? false
        ))

        let reason: ProtectionReason
        switch decision {
        case .doNothing, .leaveExternalState:
            automaticFailureCount = 0
            automaticRetryUptime = nil
            return
        case .waitForUnattended(let pendingReason):
            automaticRetryUptime = SystemClock.uptime + 300
            errorMessage = "\(pendingReason.summary)；无人值守保护尚未安装，不会弹出认证窗口。"
            return
        case .disable(let activeReason):
            reason = activeReason
        }

        isBusy = true
        guard await revalidateOwnershipImmediatelyBeforeWrite() else {
            isBusy = false
            automaticRetryUptime = nil
            return
        }
        do {
            try await powerManager.setSleepDisabled(false, authorization: .unattendedOnly)
            try sessionStore.clear()
            isBusy = false
            automaticFailureCount = 0
            automaticRetryUptime = nil
            activeAutoOffAt = nil
            activeAutoOffUptime = nil
            message = "\(reason.summary)：已自动恢复正常合盖睡眠。"
            await refreshAndProtectIfNeeded()
        } catch {
            isBusy = false
            automaticFailureCount = min(automaticFailureCount + 1, 6)
            automaticRetryUptime = SystemClock.uptime + RetryBackoff.seconds(
                forFailureCount: automaticFailureCount
            )
            errorMessage = "\(reason.summary)保护未完成（不会弹出认证窗口）：\(friendlyError(error))；将在稍后重试。"
        }
    }

    private func rescheduleActiveSession() async {
        guard status == .enabledOwned else { return }
        guard var session = try? sessionStore.load() else { return }

        let autoOffDuration = autoOffMinutes > 0
            ? TimeInterval(autoOffMinutes * 60)
            : nil
        session.autoOffAt = autoOffDuration.map {
            session.startedAt.addingTimeInterval($0)
        }
        session.autoOffUptime = autoOffDuration.map {
            (session.startedUptime ?? SystemClock.uptime) + $0
        }
        activeAutoOffAt = session.autoOffAt
        activeAutoOffUptime = session.autoOffUptime
        do {
            try sessionStore.save(session)
        } catch {
            errorMessage = "无法更新自动关闭计时：\(friendlyError(error))"
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let minutes = max(0, seconds / 60)
        if minutes >= 60 {
            let hours = minutes / 60
            let remainingMinutes = minutes % 60
            return remainingMinutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainingMinutes) 分钟"
        }
        return "\(minutes) 分钟"
    }

    private func friendlyError(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription,
           !localized.isEmpty {
            return localized
        }
        return error.localizedDescription
    }
}
