import Foundation

public struct OwnedSession: Codable, Equatable, Sendable {
    public let id: String
    public let ownershipToken: String
    public let bootID: String
    public let observationID: String?
    public let observationGeneration: UInt64?
    public let previousSleepDisabled: Bool
    public let startedAt: Date
    /// Monotonic timestamps are bound to the current boot and are used for
    /// safety decisions. The wall-clock fields above remain for display and
    /// migration compatibility.
    public let startedUptime: TimeInterval?
    public var lastHeartbeat: Date
    public var lastHeartbeatUptime: TimeInterval?
    public var autoOffAt: Date?
    public var autoOffUptime: TimeInterval?

    public init(
        id: String = UUID().uuidString,
        ownershipToken: String = UUID().uuidString,
        bootID: String = SystemIdentity.currentBootID(),
        observationID: String? = nil,
        observationGeneration: UInt64? = nil,
        previousSleepDisabled: Bool,
        startedAt: Date = Date(),
        startedUptime: TimeInterval? = nil,
        lastHeartbeat: Date = Date(),
        lastHeartbeatUptime: TimeInterval? = nil,
        autoOffAt: Date? = nil,
        autoOffUptime: TimeInterval? = nil
    ) {
        self.id = id
        self.ownershipToken = ownershipToken
        self.bootID = bootID
        self.observationID = observationID
        self.observationGeneration = observationGeneration
        self.previousSleepDisabled = previousSleepDisabled
        self.startedAt = startedAt
        self.startedUptime = startedUptime
        self.lastHeartbeat = lastHeartbeat
        self.lastHeartbeatUptime = lastHeartbeatUptime
        self.autoOffAt = autoOffAt
        self.autoOffUptime = autoOffUptime
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case ownershipToken
        case bootID
        case observationID
        case observationGeneration
        case previousSleepDisabled
        case startedAt
        case startedUptime
        case lastHeartbeat
        case lastHeartbeatUptime
        case autoOffAt
        case autoOffUptime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        ownershipToken = try container.decodeIfPresent(String.self, forKey: .ownershipToken) ?? "legacy"
        bootID = try container.decodeIfPresent(String.self, forKey: .bootID) ?? "unknown"
        observationID = try container.decodeIfPresent(String.self, forKey: .observationID)
        observationGeneration = try container.decodeIfPresent(UInt64.self, forKey: .observationGeneration)
        previousSleepDisabled = try container.decode(Bool.self, forKey: .previousSleepDisabled)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        startedUptime = try container.decodeIfPresent(TimeInterval.self, forKey: .startedUptime)
        lastHeartbeat = try container.decode(Date.self, forKey: .lastHeartbeat)
        lastHeartbeatUptime = try container.decodeIfPresent(TimeInterval.self, forKey: .lastHeartbeatUptime)
        autoOffAt = try container.decodeIfPresent(Date.self, forKey: .autoOffAt)
        autoOffUptime = try container.decodeIfPresent(TimeInterval.self, forKey: .autoOffUptime)
    }
}

public struct SessionStore: Sendable {
    public let fileURL: URL

    public init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        fileURL = appSupport
            .appendingPathComponent("LidKeeper", isDirectory: true)
            .appendingPathComponent("owned-session.json")
    }

    public func load() throws -> OwnedSession? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(OwnedSession.self, from: data)
    }

    public func save(_ session: OwnedSession) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(session)
        try data.write(to: fileURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return
        }
        try FileManager.default.removeItem(at: fileURL)
    }
}
