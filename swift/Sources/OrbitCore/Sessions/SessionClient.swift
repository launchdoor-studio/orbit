import Foundation

/// A blocking connection to the session service, starting the service first
/// if it isn't running.
public final class SessionClient {
    public let fd: Int32
    private var reader = FrameReader()

    /// Connects, starting `executable service` if nothing answers.
    public init(executable: String) throws {
        let socket = try RuntimeDirectory.sessionSocket().path
        if let fd = try? UnixSocket.connect(socket) {
            self.fd = fd
        } else {
            try Self.startService(executable: executable)
            var connected: Int32?
            for _ in 0..<60 {
                if let fd = try? UnixSocket.connect(socket) {
                    connected = fd
                    break
                }
                usleep(50_000)
            }
            guard let connected else { throw SessionError.serviceUnavailable }
            self.fd = connected
        }
        try send(.hello(version: SessionMessage.version))
        switch try receive() {
        case .welcome: break
        case let .error(message): throw SessionError.refused(message)
        default: throw SessionError.protocolViolation("no welcome")
        }
    }

    deinit { close(fd) }

    public func send(_ message: SessionMessage) throws {
        guard UnixSocket.writeAll(fd, message.encoded(), patience: .max) else {
            throw SessionError.system("write to the session service", errno)
        }
    }

    /// The next message; throws once the service has gone.
    public func receive() throws -> SessionMessage {
        while true {
            if let message = try reader.next() { return message }
            switch UnixSocket.readChunk(fd) {
            case let .some(.some(bytes)): reader.append(bytes)
            case .some(.none): throw SessionError.serviceUnavailable
            case .none: continue
            }
        }
    }

    /// Ends sessions, as closing their tabs does.
    public func terminate(_ ids: [String]) throws {
        try send(.terminate(ids: ids))
        _ = try receive()
    }

    /// What each session runs in front of its shell; idle ones are left out.
    public func running(_ ids: [String]) throws -> [String: String] {
        try send(.foreground(ids: ids))
        guard case let .running(names) = try receive() else {
            throw SessionError.protocolViolation("expected running programs")
        }
        return names
    }

    public func list() throws -> [SessionInfo] {
        try send(.list)
        guard case let .sessions(list) = try receive() else {
            throw SessionError.protocolViolation("expected a session list")
        }
        return list
    }

    /// Starts the service in its own session, so it outlives whoever started
    /// it, with nothing inherited but /dev/null.
    static func startService(executable: String) throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var flags = Int16(POSIX_SPAWN_SETSID)
        #if os(macOS)
        flags |= Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, flags)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in [0, 1, 2] {
            posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }

        let arguments = [executable, "service"].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, arguments, environ)
        guard result == 0 else { throw SessionError.system("start the session service", result) }
    }
}
