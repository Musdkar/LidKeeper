import Darwin
import Foundation
import LidKeeperCore

@main
struct LidKeeperCoreSelfTest {
    static func main() async {
        var failures: [String] = []

        func check(_ name: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                print("PASS  \(name)")
            } else {
                failures.append(name)
                print("FAIL  \(name)")
            }
        }

        let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let original = OwnedSession(
            id: "self-test-session",
            previousSleepDisabled: false,
            startedAt: startedAt,
            startedUptime: 1_000,
            lastHeartbeat: startedAt.addingTimeInterval(45),
            lastHeartbeatUptime: 1_045,
            autoOffAt: startedAt.addingTimeInterval(3600),
            autoOffUptime: 4_600
        )
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(OwnedSession.self, from: encoder.encode(original))
            check("owned session round-trip", decoded == original)
            check("fresh session records previous state as sleep-enabled", !decoded.previousSleepDisabled)
            check("session is bound to current boot", decoded.bootID == SystemIdentity.currentBootID())
            check("session has a non-legacy ownership token", decoded.ownershipToken != "legacy")
            check("session stores monotonic heartbeat", decoded.lastHeartbeatUptime == 1_045)
            check("session stores monotonic timer", decoded.autoOffUptime == 4_600)
        } catch {
            failures.append("owned session round-trip threw \(error)")
        }

        let ledger = SleepObservationLedger(
            bootID: SystemIdentity.currentBootID(),
            observerID: "self-test-observer",
            generation: 7,
            sleepDisabled: true,
            observerHeartbeatUptime: 12_345,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(
                SleepObservationLedger.self,
                from: encoder.encode(ledger)
            )
            check("observation ledger round-trip", decoded == ledger)
            check("observation generation is persisted", decoded.generation == 7)
            check("observation heartbeat is persisted", decoded.observerHeartbeatUptime == 12_345)
        } catch {
            failures.append("observation ledger round-trip threw \(error)")
        }

        do {
            // AF_UNIX paths have a small platform limit; keep this test path
            // short even when the workspace's temporary directory is nested.
            let testDirectory = URL(
                fileURLWithPath: "/tmp/lk-ipc-\(UUID().uuidString)",
                isDirectory: true
            )
            let socketURL = testDirectory.appendingPathComponent("watchdog.sock")
            let expected = WatchdogHealthSnapshot(
                bootID: SystemIdentity.currentBootID(),
                observerID: "ipc-self-test-observer",
                generation: 11,
                sleepDisabled: true,
                observerHeartbeatUptime: SystemClock.uptime,
                respondedAtUptime: SystemClock.uptime
            )
            let server = WatchdogHealthServer(socketURL: socketURL)
            defer {
                server.stop()
                try? FileManager.default.removeItem(at: testDirectory)
            }
            try server.start { @MainActor in expected }
            let received = try await WatchdogHealthClient(socketURL: socketURL).request(timeout: 2)
            check("watchdog IPC liveness challenge round-trip", received == expected)
        } catch {
            failures.append("watchdog IPC liveness challenge threw \(error)")
            print("FAIL  watchdog IPC liveness challenge threw \(error)")
        }

        let externalState = ProtectionInputs(
            sleepDisabled: true,
            hasLidKeeperOwnership: false,
            unattendedControlAvailable: true,
            lowPowerProtectionEnabled: true,
            isOnACPower: false,
            batteryPercent: 10,
            lowPowerThreshold: 20,
            thermalProtectionTriggered: true,
            lowPowerModeProtectionEnabled: true,
            lowPowerModeEnabled: true,
            autoOffExpired: true
        )
        check(
            "external SleepDisabled is never auto-closed",
            SafetyPolicy.decision(for: externalState) == .leaveExternalState
        )

        let lowBattery = ProtectionInputs(
            sleepDisabled: true,
            hasLidKeeperOwnership: true,
            unattendedControlAvailable: true,
            lowPowerProtectionEnabled: true,
            isOnACPower: false,
            batteryPercent: 19,
            lowPowerThreshold: 20,
            thermalProtectionTriggered: false,
            lowPowerModeProtectionEnabled: true,
            lowPowerModeEnabled: false,
            autoOffExpired: false
        )
        check(
            "owned low-battery session requests automatic disable",
            SafetyPolicy.decision(for: lowBattery) == .disable(.lowBattery(threshold: 20))
        )

        var noHelper = lowBattery
        noHelper = ProtectionInputs(
            sleepDisabled: noHelper.sleepDisabled,
            hasLidKeeperOwnership: noHelper.hasLidKeeperOwnership,
            unattendedControlAvailable: false,
            lowPowerProtectionEnabled: noHelper.lowPowerProtectionEnabled,
            isOnACPower: noHelper.isOnACPower,
            batteryPercent: noHelper.batteryPercent,
            lowPowerThreshold: noHelper.lowPowerThreshold,
            thermalProtectionTriggered: noHelper.thermalProtectionTriggered,
            lowPowerModeProtectionEnabled: noHelper.lowPowerModeProtectionEnabled,
            lowPowerModeEnabled: noHelper.lowPowerModeEnabled,
            autoOffExpired: noHelper.autoOffExpired
        )
        check(
            "automatic protection waits instead of prompting without helper",
            SafetyPolicy.decision(for: noHelper) == .waitForUnattended(.lowBattery(threshold: 20))
        )

        let thermal = ProtectionInputs(
            sleepDisabled: true,
            hasLidKeeperOwnership: true,
            unattendedControlAvailable: true,
            lowPowerProtectionEnabled: false,
            isOnACPower: true,
            batteryPercent: nil,
            lowPowerThreshold: 20,
            thermalProtectionTriggered: true,
            lowPowerModeProtectionEnabled: true,
            lowPowerModeEnabled: true,
            autoOffExpired: true
        )
        check(
            "thermal protection takes precedence",
            SafetyPolicy.decision(for: thermal) == .disable(.thermal)
        )

        let lowPowerMode = ProtectionInputs(
            sleepDisabled: true,
            hasLidKeeperOwnership: true,
            unattendedControlAvailable: true,
            lowPowerProtectionEnabled: false,
            isOnACPower: true,
            batteryPercent: nil,
            lowPowerThreshold: 20,
            thermalProtectionTriggered: false,
            lowPowerModeProtectionEnabled: true,
            lowPowerModeEnabled: true,
            autoOffExpired: true
        )
        check(
            "low power mode protection is supported",
            SafetyPolicy.decision(for: lowPowerMode) == .disable(.lowPowerMode)
        )

        let timer = ProtectionInputs(
            sleepDisabled: true,
            hasLidKeeperOwnership: true,
            unattendedControlAvailable: true,
            lowPowerProtectionEnabled: false,
            isOnACPower: true,
            batteryPercent: nil,
            lowPowerThreshold: 20,
            thermalProtectionTriggered: false,
            lowPowerModeProtectionEnabled: false,
            lowPowerModeEnabled: false,
            autoOffExpired: true
        )
        check(
            "timer expiry requests automatic disable",
            SafetyPolicy.decision(for: timer) == .disable(.timer)
        )

        check("retry backoff starts at 30 seconds", RetryBackoff.seconds(forFailureCount: 1) == 30)
        check("retry backoff caps at five minutes", RetryBackoff.seconds(forFailureCount: 99) == 300)
        check("boot-scoped monotonic clock is available", SystemClock.uptime > 0)

        do {
            let liveSleepState = try PowerManager().readSleepDisabled()
            check("live SleepDisabled is readable through IOKit", liveSleepState == true || liveSleepState == false)
        } catch {
            failures.append("live SleepDisabled read threw \(error)")
            print("FAIL  live SleepDisabled read threw \(error)")
        }

        do {
            let battery = try PowerManager().readBatterySnapshot()
            check("battery snapshot is independently readable", (battery.percent ?? 0) >= 0 && (battery.percent ?? 100) <= 100)
        } catch {
            failures.append("battery read threw \(error)")
            print("FAIL  battery read threw \(error)")
        }

        do {
            let monitor = try SleepDisabledChangeMonitor(expectedState: false)
            monitor.run(for: 0.05)
            check("IOKit SleepDisabled change monitor can establish a quiet interval", !monitor.didObserveUnexpectedState)
        } catch {
            failures.append("SleepDisabled change monitor threw \(error)")
            print("FAIL  SleepDisabled change monitor threw \(error)")
        }

        if ProcessInfo.processInfo.environment["LIDKEEPER_RUN_POWER_INTEGRATION"] == "1" {
            let integrationManager = PowerManager()
            if !integrationManager.unattendedControlAvailable() {
                print("SKIP  transition integration test (strict unattended permission is not installed)")
            } else {
                var originalState: Bool?
                do {
                    let state = try integrationManager.readSleepDisabled()
                    originalState = state
                    let monitor = try SleepDisabledChangeMonitor(expectedState: state)
                    try await integrationManager.setSleepDisabled(
                        !state,
                        authorization: .unattendedOnly
                    )
                    monitor.run(for: 0.75)
                    let firstChangeCount = monitor.observedChangeCount

                    try await integrationManager.setSleepDisabled(
                        state,
                        authorization: .unattendedOnly
                    )
                    monitor.run(for: 0.75)
                    let secondChangeCount = monitor.observedChangeCount
                    check(
                        "IOKit monitor observes both SleepDisabled transitions",
                        secondChangeCount >= firstChangeCount + 1
                            && firstChangeCount >= 1
                            && monitor.didObserveUnexpectedState
                            && monitor.currentState == state
                    )
                } catch {
                    if let originalState {
                        try? await integrationManager.setSleepDisabled(
                            originalState,
                            authorization: .unattendedOnly
                        )
                    }
                    failures.append("transition integration test threw \(error)")
                    print("FAIL  transition integration test threw \(error)")
                }
            }
        }

        if failures.isEmpty {
            print("\nAll LidKeeper core self-tests passed.")
        } else {
            print("\nFailures: \(failures.joined(separator: ", "))")
            Darwin.exit(1)
        }
    }
}
