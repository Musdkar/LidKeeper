import Foundation

public struct SleepObservationLedger: Codable, Equatable, Sendable {
    public let bootID: String
    public let observerID: String
    public var generation: UInt64
    public var sleepDisabled: Bool
    /// Boot-scoped liveness proof. A wall-clock timestamp is retained below
    /// for diagnostics, but safety decisions use this monotonic value.
    public var observerHeartbeatUptime: TimeInterval
    public var updatedAt: Date

    public init(
        bootID: String,
        observerID: String,
        generation: UInt64 = 0,
        sleepDisabled: Bool,
        observerHeartbeatUptime: TimeInterval = SystemClock.uptime,
        updatedAt: Date = Date()
    ) {
        self.bootID = bootID
        self.observerID = observerID
        self.generation = generation
        self.sleepDisabled = sleepDisabled
        self.observerHeartbeatUptime = observerHeartbeatUptime
        self.updatedAt = updatedAt
    }
}

public struct SleepObservationStore: Sendable {
    public let fileURL: URL

    public init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        fileURL = appSupport
            .appendingPathComponent("LidKeeper", isDirectory: true)
            .appendingPathComponent("sleep-observation.json")
    }

    public func load() throws -> SleepObservationLedger? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SleepObservationLedger.self, from: data)
    }

    public func save(_ ledger: SleepObservationLedger) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(ledger).write(to: fileURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
