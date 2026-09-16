import Darwin
import Foundation

public enum SystemIdentity {
    /// `kern.boottime` changes on every reboot and stays stable during one
    /// boot. It prevents a session file surviving a reboot from being treated
    /// as proof that the post-boot global SleepDisabled belongs to LidKeeper.
    public static func currentBootID() -> String {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        let result = withUnsafeMutablePointer(to: &bootTime) { pointer in
            sysctlbyname(
                "kern.boottime",
                pointer,
                &size,
                nil,
                0
            )
        }

        guard result == 0 else {
            return "unknown"
        }
        return "\(bootTime.tv_sec):\(bootTime.tv_usec)"
    }
}
