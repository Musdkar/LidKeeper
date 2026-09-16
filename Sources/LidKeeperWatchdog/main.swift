import Foundation
import LidKeeperCore

private final class WatchdogHealthState: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return valid
    }

    func invalidate() {
        lock.lock()
        valid = false
        lock.unlock()
    }
}

/// The watchdog is deliberately an observer, not a privileged recovery
/// actor. SleepDisabled is a global boolean with no owner token or
/// compare-and-swap API. After an app crash there is no mathematically safe
/// way to decide that a later `true` still belongs to LidKeeper, so this
/// process only publishes a short-lived observation proof. The foreground
/// app may use that proof while it is alive; a stale/crashed session leaves
/// the global state untouched until the user explicitly changes it.
@main
struct LidKeeperWatchdog {
    private static let pollInterval: TimeInterval = 1

    @MainActor
    static func main() async {
        let powerManager = PowerManager()
        let observationStore = SleepObservationStore()
        let bootID = SystemIdentity.currentBootID()
        guard bootID != "unknown",
              let initialState = try? powerManager.readSleepDisabled() else {
            appendLog("watchdog refused to start without a reliable boot/state identity")
            return
        }

        let observerID = UUID().uuidString
        let previousLedger: SleepObservationLedger?
        do {
            previousLedger = try observationStore.load()
        } catch {
            // An old schema, truncated file, or malformed JSON is never
            // trusted as proof. If the directory is writable, replace it
            // with a fresh observer below; any old session then fails the
            // new observerID check.
            appendLog("previous observation ledger was unreadable; starting a new observer")
            previousLedger = nil
        }

        var ledger: SleepObservationLedger
        do {
            if let previous = previousLedger, previous.bootID == bootID {
                ledger = SleepObservationLedger(
                    bootID: bootID,
                    observerID: observerID,
                    generation: previous.generation,
                    sleepDisabled: initialState
                )
            } else {
                ledger = SleepObservationLedger(
                    bootID: bootID,
                    observerID: observerID,
                    sleepDisabled: initialState
                )
            }
            try observationStore.save(ledger)
        } catch {
            appendLog("watchdog refused to start without a writable observation ledger: \(error.localizedDescription)")
            return
        }

        let monitor: SleepDisabledChangeMonitor
        do {
            // A restart always gets a new observerID. An old session can
            // therefore never inherit the previous process's confidence.
            monitor = try SleepDisabledChangeMonitor()
        } catch {
            abandonObservation(
                &ledger,
                using: observationStore,
                reason: "IOKit observation could not be established: \(error.localizedDescription)"
            )
            return
        }

        var seenChangeCount = monitor.observedChangeCount
        if monitor.didFailToObserve {
            abandonObservation(
                &ledger,
                using: observationStore,
                reason: "IOKit observer failed during registration"
            )
            return
        }

        if monitor.currentState != ledger.sleepDisabled {
            ledger.generation &+= 1
            ledger.sleepDisabled = monitor.currentState
        }
        ledger.observerHeartbeatUptime = SystemClock.uptime
        ledger.updatedAt = Date()
        guard save(ledger, using: observationStore) else { return }

        let healthState = WatchdogHealthState()
        let healthServer = WatchdogHealthServer()
        do {
            try healthServer.start { @MainActor in
                let proofIsValid = healthState.isValid && !monitor.didFailToObserve
                let liveState = proofIsValid
                    ? try? powerManager.readSleepDisabled()
                    : nil
                return WatchdogHealthSnapshot(
                    bootID: bootID,
                    observerID: observerID,
                    generation: ledger.generation,
                    sleepDisabled: proofIsValid && liveState == true,
                    observerHeartbeatUptime: !proofIsValid || liveState == nil
                        ? -1
                        : ledger.observerHeartbeatUptime,
                    respondedAtUptime: SystemClock.uptime
                )
            }
        } catch {
            abandonObservation(
                &ledger,
                using: observationStore,
                reason: "watchdog health IPC could not start: \(error.localizedDescription)"
            )
            return
        }

        while !Task.isCancelled {
            monitor.run(for: pollInterval)

            // A failed callback read invalidates this observer permanently;
            // do not pause and later reuse the same generation.
            guard !monitor.didFailToObserve else {
                healthState.invalidate()
                abandonObservation(
                    &ledger,
                    using: observationStore,
                    reason: "IOKit observer lost a live SleepDisabled read"
                )
                return
            }

            guard let currentState = try? powerManager.readSleepDisabled() else {
                healthState.invalidate()
                abandonObservation(
                    &ledger,
                    using: observationStore,
                    reason: "live SleepDisabled read failed"
                )
                return
            }

            let callbackChanges = monitor.observedChangeCount
            let callbackDelta = callbackChanges >= seenChangeCount
                ? callbackChanges - seenChangeCount
                : 1
            if callbackDelta > 0 || currentState != ledger.sleepDisabled {
                ledger.generation &+= max(callbackDelta, 1)
                ledger.sleepDisabled = currentState
            }
            seenChangeCount = callbackChanges

            // The heartbeat is written even when the state is unchanged.
            // AppModel treats an old or invalid heartbeat as stale and will
            // not use the ledger for unattended protection.
            ledger.observerHeartbeatUptime = SystemClock.uptime
            ledger.updatedAt = Date()
            guard save(ledger, using: observationStore) else {
                healthState.invalidate()
                return
            }
        }
    }

    private static func abandonObservation(
        _ ledger: inout SleepObservationLedger,
        using store: SleepObservationStore,
        reason: String
    ) {
        ledger.generation &+= 1
        ledger.observerHeartbeatUptime = -1
        ledger.updatedAt = Date()
        _ = save(ledger, using: store)
        appendLog("observation abandoned; no automatic SleepDisabled recovery: \(reason)")
    }

    private static func save(
        _ ledger: SleepObservationLedger,
        using store: SleepObservationStore
    ) -> Bool {
        do {
            try store.save(ledger)
            return true
        } catch {
            appendLog("observation ledger write failed; watchdog will exit: \(error.localizedDescription)")
            return false
        }
    }

    private static func appendLog(_ message: String) {
        let logDirectory = FileManager.default.urls(
            for: .libraryDirectory,
            in: .userDomainMask
        ).first?.appendingPathComponent("Logs/LidKeeper", isDirectory: true)
        guard let logDirectory else { return }

        try? FileManager.default.createDirectory(
            at: logDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let logURL = logDirectory.appendingPathComponent("watchdog.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            }
        } else {
            try? Data(line.utf8).write(to: logURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: logURL.path
            )
        }
    }
}
