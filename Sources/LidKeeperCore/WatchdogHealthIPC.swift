import Darwin
import Foundation

public struct WatchdogHealthSnapshot: Codable, Equatable, Sendable {
    public let bootID: String
    public let observerID: String
    public let generation: UInt64
    public let sleepDisabled: Bool
    public let observerHeartbeatUptime: TimeInterval
    public let respondedAtUptime: TimeInterval

    public init(
        bootID: String,
        observerID: String,
        generation: UInt64,
        sleepDisabled: Bool,
        observerHeartbeatUptime: TimeInterval,
        respondedAtUptime: TimeInterval
    ) {
        self.bootID = bootID
        self.observerID = observerID
        self.generation = generation
        self.sleepDisabled = sleepDisabled
        self.observerHeartbeatUptime = observerHeartbeatUptime
        self.respondedAtUptime = respondedAtUptime
    }
}

public enum WatchdogIPCError: LocalizedError, Sendable {
    case pathTooLong
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case timeout
    case invalidRequest
    case invalidResponse
    case ioFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong:
            return "watchdog IPC socket 路径过长。"
        case .socketCreationFailed(let code):
            return "无法创建 watchdog IPC socket（errno \(code)）。"
        case .bindFailed(let code):
            return "无法绑定 watchdog IPC socket（errno \(code)）。"
        case .listenFailed(let code):
            return "无法监听 watchdog IPC socket（errno \(code)）。"
        case .connectFailed(let code):
            return "无法连接 watchdog IPC（errno \(code)）。"
        case .timeout:
            return "watchdog IPC 响应超时。"
        case .invalidRequest:
            return "watchdog IPC 请求无效。"
        case .invalidResponse:
            return "watchdog IPC 响应无效。"
        case .ioFailed(let code):
            return "watchdog IPC 读写失败（errno \(code)）。"
        }
    }
}

public enum WatchdogIPC {
    public static var socketURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("LidKeeper", isDirectory: true)
            .appendingPathComponent("watchdog.sock")
    }
}

public struct WatchdogHealthClient: Sendable {
    public let socketURL: URL

    public init(socketURL: URL = WatchdogIPC.socketURL) {
        self.socketURL = socketURL
    }

    public func request(timeout: TimeInterval = 1.0) async throws -> WatchdogHealthSnapshot {
        let socketURL = self.socketURL
        let timeout = max(0.1, min(timeout, 5.0))
        return try await Task.detached(priority: .utility) {
            try Self.requestSynchronously(socketURL: socketURL, timeout: timeout)
        }.value
    }

    private static func requestSynchronously(
        socketURL: URL,
        timeout: TimeInterval
    ) throws -> WatchdogHealthSnapshot {
        let descriptor = try UnixSocketSupport.makeSocket()
        defer { Darwin.close(descriptor) }
        try UnixSocketSupport.setTimeout(descriptor, seconds: timeout)

        var address = try UnixSocketSupport.address(for: socketURL.path)
        let connected = withUnsafePointer(to: &address.value) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, address.length)
            }
        }
        guard connected == 0 else {
            if errno == EAGAIN || errno == EWOULDBLOCK {
                throw WatchdogIPCError.timeout
            }
            throw WatchdogIPCError.connectFailed(errno)
        }

        try UnixSocketSupport.writeAll(Data("health\n".utf8), to: descriptor)
        let response = try UnixSocketSupport.readLine(from: descriptor, timeout: timeout)
        guard let data = response.data(using: .utf8) else {
            throw WatchdogIPCError.invalidResponse
        }
        do {
            return try JSONDecoder().decode(WatchdogHealthSnapshot.self, from: data)
        } catch {
            throw WatchdogIPCError.invalidResponse
        }
    }
}

/// A user-session-only health endpoint. It never accepts a command that can
/// change power state; it only returns an in-memory observer snapshot.
public final class WatchdogHealthServer: @unchecked Sendable {
    private let socketURL: URL
    private let stateLock = NSLock()
    private var serverDescriptor: Int32 = -1
    private var source: DispatchSourceRead?
    private var handler: (@MainActor @Sendable () -> WatchdogHealthSnapshot)?

    public init(socketURL: URL = WatchdogIPC.socketURL) {
        self.socketURL = socketURL
    }

    public func start(
        handler: @escaping @MainActor @Sendable () -> WatchdogHealthSnapshot
    ) throws {
        let directory = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        if FileManager.default.fileExists(atPath: socketURL.path) {
            var existing = stat()
            guard lstat(socketURL.path, &existing) == 0,
                  (existing.st_mode & S_IFMT) == S_IFSOCK else {
                throw WatchdogIPCError.bindFailed(EEXIST)
            }
            guard unlink(socketURL.path) == 0 else {
                throw WatchdogIPCError.bindFailed(errno)
            }
        }

        let descriptor = try UnixSocketSupport.makeSocket()
        do {
            var address = try UnixSocketSupport.address(for: socketURL.path)
            let bound = withUnsafePointer(to: &address.value) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, address.length)
                }
            }
            guard bound == 0 else {
                throw WatchdogIPCError.bindFailed(errno)
            }
            guard chmod(socketURL.path, 0o600) == 0 else {
                throw WatchdogIPCError.bindFailed(errno)
            }
            guard Darwin.listen(descriptor, 8) == 0 else {
                throw WatchdogIPCError.listenFailed(errno)
            }
            try UnixSocketSupport.setNonBlocking(descriptor)
        } catch {
            Darwin.close(descriptor)
            throw error
        }

        stateLock.lock()
        serverDescriptor = descriptor
        self.handler = handler
        stateLock.unlock()

        let readSource = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: DispatchQueue.global(qos: .utility)
        )
        readSource.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        readSource.setCancelHandler {
            Darwin.close(descriptor)
        }
        source = readSource
        readSource.resume()
    }

    deinit {
        stop()
    }

    public func stop() {
        stateLock.lock()
        let readSource = source
        source = nil
        let path = socketURL.path
        serverDescriptor = -1
        handler = nil
        stateLock.unlock()

        readSource?.cancel()
        _ = unlink(path)
    }

    private func acceptPendingConnections() {
        let descriptor: Int32
        stateLock.lock()
        descriptor = serverDescriptor
        stateLock.unlock()
        guard descriptor >= 0 else { return }

        while true {
            var address = sockaddr_un()
            var length = socklen_t(MemoryLayout<sockaddr_un>.size)
            let client = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(descriptor, $0, &length)
                }
            }
            guard client >= 0 else {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    return
                }
                return
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.handle(client: client)
            }
        }
    }

    private func handle(client: Int32) {
        do {
            try UnixSocketSupport.setTimeout(client, seconds: 1.0)
            let request = try UnixSocketSupport.readLine(from: client, timeout: 1.0)
            guard request == "health" else {
                Darwin.close(client)
                return
            }

            stateLock.lock()
            let handler = self.handler
            stateLock.unlock()
            guard let handler else {
                Darwin.close(client)
                return
            }

            Task { @MainActor in
                let snapshot = handler()
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? UnixSocketSupport.writeAll(data + Data([10]), to: client)
                }
                Darwin.close(client)
            }
        } catch {
            Darwin.close(client)
        }
    }
}

private struct UnixSocketAddress {
    var value: sockaddr_un
    let length: socklen_t
}

private enum UnixSocketSupport {
    static func makeSocket() throws -> Int32 {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw WatchdogIPCError.socketCreationFailed(errno)
        }
        var noSignal: Int32 = 1
        _ = setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSignal,
            socklen_t(MemoryLayout<Int32>.size)
        )
        return descriptor
    }

    static func address(for path: String) throws -> UnixSocketAddress {
        let bytes = Array(path.utf8)
        guard bytes.count < 104 else {
            throw WatchdogIPCError.pathTooLong
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        #if os(macOS)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        let pathBytes = bytes + [0]
        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            rawBuffer.copyBytes(from: pathBytes)
        }
        return UnixSocketAddress(
            value: address,
            length: socklen_t(MemoryLayout<sockaddr_un>.size)
        )
    }

    static func setNonBlocking(_ descriptor: Int32) throws {
        let flags = fcntl(descriptor, F_GETFL, 0)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw WatchdogIPCError.ioFailed(errno)
        }
    }

    static func setTimeout(_ descriptor: Int32, seconds: TimeInterval) throws {
        var timeout = timeval(
            tv_sec: Int(seconds),
            tv_usec: Int32((seconds.truncatingRemainder(dividingBy: 1) * 1_000_000).rounded())
        )
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0 else {
            throw WatchdogIPCError.ioFailed(errno)
        }
    }

    static func readLine(
        from descriptor: Int32,
        timeout: TimeInterval
    ) throws -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        while data.count < 256 {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(descriptor, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                data.append(contentsOf: buffer.prefix(Int(count)))
                if data.contains(10) {
                    let line = data.prefix { $0 != 10 && $0 != 13 }
                    return String(decoding: line, as: UTF8.self)
                }
                continue
            }
            if count == 0 {
                throw WatchdogIPCError.invalidResponse
            }
            if errno == EINTR {
                continue
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                _ = timeout
                throw WatchdogIPCError.timeout
            }
            throw WatchdogIPCError.ioFailed(errno)
        }
        throw WatchdogIPCError.invalidRequest
    }

    static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let count = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    rawBuffer.count - offset
                )
                if count > 0 {
                    offset += count
                    continue
                }
                if errno == EINTR {
                    continue
                }
                throw WatchdogIPCError.ioFailed(errno)
            }
        }
    }
}
