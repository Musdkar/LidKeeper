import CoreFoundation
import Foundation
import IOKit

/// Observes IOPMrootDomain property-change notifications while the watchdog
/// holds a stale-session check open. If SleepDisabled ever leaves the expected
/// state, ownership is invalidated and the watchdog refuses to restore it.
///
/// The global SleepDisabled bit has no owner field. This monitor therefore
/// follows a conservative rule: a stale session may be restored only when the
/// watchdog has observed a continuous expected-state interval in the current
/// boot. If the monitor cannot establish that interval, it does nothing.
public final class SleepDisabledChangeMonitor: @unchecked Sendable {
    private let powerManager = PowerManager()
    private var notificationPort: IONotificationPortRef?
    private var notificationObject: io_object_t = IO_OBJECT_NULL
    private var runLoopSource: CFRunLoopSource?
    private let stateLock = NSLock()
    private var lastState: Bool
    private var changeCount: UInt64 = 0
    private var unexpectedStateObserved = false
    private var observationFailed = false
    private let expectedState: Bool?

    public init(expectedState: Bool? = nil) throws {
        self.expectedState = expectedState
        lastState = try powerManager.readSleepDisabled()
        guard expectedState == nil || lastState == expectedState else {
            throw PowerManagerError.observationUnavailable("初始化 watchdog 观察时 SleepDisabled 已不是预期状态。")
        }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            throw PowerManagerError.observationUnavailable("无法创建 IOKit 电源状态通知端口。")
        }
        notificationPort = port

        let matching = IOServiceMatching("IOPMrootDomain")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else {
            throw PowerManagerError.observationUnavailable("找不到 IOPMrootDomain，无法观察状态变化。")
        }
        defer { IOObjectRelease(service) }

        let refCon = Unmanaged.passUnretained(self).toOpaque()
        let result = IOServiceAddInterestNotification(
            port,
            service,
            kIOGeneralInterest,
            sleepDisabledInterestCallback,
            refCon,
            &notificationObject
        )
        guard result == KERN_SUCCESS else {
            throw PowerManagerError.observationUnavailable("无法注册 IOPMrootDomain 状态通知。")
        }

        guard let unmanagedSource = IONotificationPortGetRunLoopSource(port) else {
            throw PowerManagerError.observationUnavailable("无法创建 IOKit RunLoop source。")
        }
        let source = unmanagedSource.takeUnretainedValue()
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, CFRunLoopMode.defaultMode)

        // Close the registration window with a second live read. A mismatch
        // invalidates this observer; it never silently assumes continuity.
        let stateAfterRegistration = try powerManager.readSleepDisabled()
        stateLock.lock()
        if stateAfterRegistration != lastState {
            changeCount &+= 1
            lastState = stateAfterRegistration
            if let expectedState, stateAfterRegistration != expectedState {
                unexpectedStateObserved = true
            }
        }
        stateLock.unlock()
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, CFRunLoopMode.defaultMode)
        }
        if notificationObject != IO_OBJECT_NULL {
            IOObjectRelease(notificationObject)
        }
        if let notificationPort {
            IONotificationPortDestroy(notificationPort)
        }
    }

    public var didObserveUnexpectedState: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return unexpectedStateObserved
    }

    public var currentState: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastState
    }

    public var observedChangeCount: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return changeCount
    }

    /// A failed live read is not a transient pause. The observer can no
    /// longer prove continuity, so its generation must be abandoned.
    public var didFailToObserve: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return observationFailed
    }

    public func run(for seconds: TimeInterval) {
        guard seconds > 0 else { return }
        _ = CFRunLoopRunInMode(CFRunLoopMode.defaultMode, seconds, true)
    }

    fileprivate func handlePropertyChange() {
        guard let currentState = try? powerManager.readSleepDisabled() else {
            stateLock.lock()
            changeCount &+= 1
            observationFailed = true
            unexpectedStateObserved = true
            stateLock.unlock()
            return
        }

        stateLock.lock()
        if currentState != lastState {
            changeCount &+= 1
            if let expectedState, currentState != expectedState {
                unexpectedStateObserved = true
            }
            lastState = currentState
        }
        stateLock.unlock()
    }
}

private func sleepDisabledInterestCallback(
    _ refCon: UnsafeMutableRawPointer?,
    _: io_service_t,
    _ messageType: UInt32,
    _: UnsafeMutableRawPointer?
) {
    // The SDK does not expose the kIOMessageServicePropertyChange macro to
    // Swift. We safely handle every general-interest callback by rereading
    // the single property we care about; unrelated events leave lastState
    // unchanged.
    guard let refCon else {
        return
    }

    let monitor = Unmanaged<SleepDisabledChangeMonitor>
        .fromOpaque(refCon)
        .takeUnretainedValue()
    monitor.handlePropertyChange()
}
