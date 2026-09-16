import Foundation

/// A boot-scoped clock for safety decisions. Unlike Date, this value is not
/// affected by NTP, manual clock changes, or time-zone changes.
public enum SystemClock {
    public static var uptime: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
