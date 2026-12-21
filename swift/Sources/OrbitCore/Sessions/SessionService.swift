import Foundation
import OrbitPTY

/// The background process that owns every shell (`Orbit service`).
///
/// It holds each session's PTY and recent output, so closing or quitting the
/// app, or the app crashing, only detaches its terminals. A terminal attaches
/// through `Orbit attach` (see `AttachRelay`), which libghostty runs as the
/// surface's command. The service exits once it has no sessions and no
/// connections for a few seconds.
///
/// All state lives on one serial queue.
public final class SessionService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "orbit.sessions")
    private let runtimeDirectory: URL
    private var listener: DispatchSourceRead?
    private var sessions: [String: Session] = [:]
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var idleExit: DispatchWorkItem?
    private static let idleGrace: TimeInterval = 5

    /// Runs the service until it goes idle. Returns at once if another
    /// service already holds the lock.
    public static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        do {
            let directory = try RuntimeDirectory.url()
            guard let lock = acquireLock(in: directory) else { exit(0) }
            _ = lock
            let service = SessionService(runtimeDirectory: directory)
            try service.start()
            dispatchMain()
        } catch {
            FileHandle.standardError.write(Data("orbit service: \(error)\n".utf8))
            exit(1)
        }
    }

    init(runtimeDirectory: URL) {
        self.runtimeDirectory = runtimeDirectory
    }

    /// One service per user: held for the service's lifetime.
    private static func acquireLock(in directory: URL) -> Int32? {
        let path = directory.appendingPathComponent(RuntimeDirectory.serviceLockName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        return fd
    }

    func start() throws {
        let path = runtimeDirectory.appendingPathComponent(RuntimeDirectory.sessionSocketName).path
        let fd = try UnixSocket.listen(path)
        UnixSocket.setNonBlocking(fd)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [unowned self] in acceptAll(fd) }
        source.resume()
        listener = source
        queue.async { self.scheduleIdleExitIfIdle() }
    }


    private func acceptAll(_ listenerFD: Int32) {
        while true {
            let fd = accept(listenerFD, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            guard UnixSocket.peerIsSameUser(fd) else { close(fd); continue }
            UnixSocket.noSigPipe(fd)
            UnixSocket.setNonBlocking(fd)
            let connection = Connection(fd: fd, queue: queue)
            connections[ObjectIdentifier(connection)] = connection
            idleExit?.cancel()
            connection.onMessage = { [unowned self, unowned connection] in handle($0, from: connection) }
            connection.onClose = { [unowned self, unowned connection] in closed(connection) }
            connection.start()
        }
    }

    // MARK: Messages

    private func handle(_ message: SessionMessage, from connection: Connection) {
        switch message {
        case let .hello(version):
            if version == SessionMessage.version {
                connection.helloed = true
                connection.send(.welcome(version: SessionMessage.version))
            } else {
                connection.send(.error("orbit's session service speaks version \(SessionMessage.version), not \(version)"))
                connection.close()
            }
        case _ where !connection.helloed:
            connection.close()
        case let .attach(request):
            attach(request, to: connection)
        case let .input(bytes):
            guard let session = connection.session else { return }
            UnixSocket.writeAll(session.master, bytes)
        case let .resize(size):
            connection.session?.resize(size)
        case let .terminate(ids):
            for id in ids { sessions[id]?.hangUp() }
            connection.send(.ok)
        case .list:
            connection.send(.sessions(sessions.values.map {
                SessionInfo(id: $0.id, pid: $0.pid, attached: $0.client != nil)
            }.sorted { $0.id < $1.id }))
        case let .foreground(ids):
            var running: [String: String] = [:]
            for id in ids {
                if let session = sessions[id], let name = ForegroundProgram.running(onTerminal: session.master) {
                    running[id] = name
                }
            }
            connection.send(.running(running))

        default:
            connection.send(.error("unexpected message"))
        }
    }

    private func attach(_ request: AttachRequest, to connection: Connection) {
        if let existing = sessions[request.id] {
            // A session shows in one place: an older attachment is let go.
            if let previous = existing.client, previous !== connection {
                previous.send(.error("this session was opened elsewhere"))
                previous.close()
            }
            existing.client = connection
            connection.session = existing
            connection.send(.attached(AttachReply(created: false)))
            connection.send(.output(existing.replay.contents))
            connection.send(.replayDone)
            existing.resize(request.size)
            // Full-screen programs redraw on SIGWINCH, even at the same size.
            existing.signalForeground(SIGWINCH)
            return
        }

        let account = LoginShell.account()
        let shell = LoginShell.make(
            shell: request.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? account.shell,
            user: account.user,
            environment: request.environment,
            sessionID: request.id,
            runtimeDirectory: runtimeDirectory.path)
        do {
            let session = try Session(id: request.id, shell: shell, workingDirectory: request.workingDirectory,
                                      size: request.size, queue: queue)
            session.onExit = { [unowned self, unowned session] code in ended(session, code: code) }

            sessions[request.id] = session
            session.client = connection
            connection.session = session
            connection.send(.attached(AttachReply(created: true)))
            connection.send(.replayDone)
            session.start()
        } catch {
            connection.send(.error("could not start the shell: \(error)"))
            connection.close()
        }
    }

    private func ended(_ session: Session, code: Int32) {
        sessions.removeValue(forKey: session.id)
        if let client = session.client {
            client.send(.exited(code: code))
            client.session = nil
            client.close()
        }
        scheduleIdleExitIfIdle()
    }

    private func closed(_ connection: Connection) {
        if let session = connection.session, session.client === connection {
            session.client = nil
        }
        connection.session = nil
        connections.removeValue(forKey: ObjectIdentifier(connection))
        scheduleIdleExitIfIdle()
    }

    private func scheduleIdleExitIfIdle() {
        guard sessions.isEmpty, connections.isEmpty else { return }
        idleExit?.cancel()
        let work = DispatchWorkItem { [unowned self] in
            guard sessions.isEmpty, connections.isEmpty else { return }
            unlink(runtimeDirectory.appendingPathComponent(RuntimeDirectory.sessionSocketName).path)
            exit(0)
        }
        idleExit = work
        queue.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
    }
}

/// One shell on one PTY.
private final class Session {
    let id: String
    let master: Int32
    let pid: pid_t
    var replay = ReplayBuffer()
    weak var client: Connection?
    var onExit: ((Int32) -> Void)?
    private var output: DispatchSourceRead?
    private var process: DispatchSourceProcess?
    private let queue: DispatchQueue
    private var size: TerminalSize

    init(id: String, shell: LoginShell, workingDirectory: String?, size: TerminalSize, queue: DispatchQueue) throws {
        self.id = id
        self.queue = queue
        self.size = size
        var master: Int32 = -1
        var pid: pid_t = 0
        let arguments = shell.arguments.map { strdup($0) } + [nil]
        let environment = shell.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            arguments.forEach { free($0) }
            environment.forEach { free($0) }
        }
        let directory = workingDirectory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let result = directory.withCString { cwd in
            orbit_pty_spawn(shell.path, arguments, environment, cwd,
                            max(size.columns, 1), max(size.rows, 1), &master, &pid)
        }
        guard result == 0 else { throw SessionError.system("spawn \(shell.path)", errno) }
        self.master = master
        self.pid = pid
    }

    func start() {
        UnixSocket.setNonBlocking(master)
        let output = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        output.setEventHandler { [unowned self] in drain() }
        output.resume()
        self.output = output

        let process = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        process.setEventHandler { [unowned self] in finish() }
        process.resume()
        self.process = process
    }

    /// Reads whatever the shell has written, keeping it and passing it on.
    private func drain() {
        while true {
            switch UnixSocket.readChunk(master) {
            case let .some(.some(bytes)):
                replay.append(bytes)
                client?.send(.output(bytes))
            case .some(.none):
                // End of output (EIO once the shell is gone): stop watching.
                output?.cancel()
                output = nil
                return
            case .none:
                return
            }
        }
    }

    private func finish() {
        drain()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        output?.cancel()
        process?.cancel()
        close(master)
        onExit?(code)
    }

    func resize(_ newSize: TerminalSize) {
        guard newSize.columns > 0, newSize.rows > 0 else { return }
        size = newSize
        orbit_pty_resize(master, newSize.columns, newSize.rows)
    }

    func signalForeground(_ signal: Int32) {
        let group = tcgetpgrp(master)
        if group > 0 { kill(-group, signal) }
    }

    /// Ends the session the way closing a terminal window does.
    func hangUp() {
        signalForeground(SIGHUP)
        kill(-pid, SIGHUP)
    }
}

/// One process talking to the service: a relay or the app.
private final class Connection {
    let fd: Int32
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var reader = FrameReader()
    var helloed = false
    var session: Session?
    var onMessage: ((SessionMessage) -> Void)?
    var onClose: (() -> Void)?
    private var closed = false

    init(fd: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.queue = queue
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [unowned self] in receive() }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        source.resume()
        self.source = source
    }

    private func receive() {
        while !closed {
            switch UnixSocket.readChunk(fd) {
            case let .some(.some(bytes)):
                reader.append(bytes)
                do {
                    while !closed, let message = try reader.next() { onMessage?(message) }
                } catch {
                    send(.error("\(error)"))
                    close()
                }
            case .some(.none):
                close()
            case .none:
                return
            }
        }
    }

    func send(_ message: SessionMessage) {
        guard !closed else { return }
        if !UnixSocket.writeAll(fd, message.encoded()) { close() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        source?.cancel()
        onClose?()
    }
}
