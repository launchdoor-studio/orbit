import Foundation
import OrbitPTY

/// `Orbit attach`: what libghostty runs in each terminal.
///
/// It connects the terminal it runs in to a session in the service, creating
/// the session if it doesn't exist, and relays bytes both ways until the
/// session ends (exiting with its code) or the terminal closes (leaving the
/// session running). The session id comes from `ORBIT_SESSION`, set on the
/// surface; a new session starts in the relay's own working directory.
public enum AttachRelay {
    /// Bytes the terminal sends while it replays old output are its answers
    /// to queries in that output (colours, cursor position). They must not
    /// reach the shell as if typed, so after a reattach, input is dropped
    /// until shortly after the replay.
    static let replaySettle: TimeInterval = 0.25

    public static func run(executable: String) -> Never {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment[Identity.Environment.session], !id.isEmpty else {
            fail("ORBIT_SESSION is not set; this command is run by orbit's terminals")
        }
        let client: SessionClient
        do {
            client = try SessionClient(executable: executable)
            try client.send(.attach(AttachRequest(
                id: id,
                workingDirectory: FileManager.default.currentDirectoryPath,
                size: terminalSize(),
                environment: environment)))
        } catch {
            fail("\(error)")
        }

        let original = makeRaw(STDIN_FILENO)
        defer { if let original { restore(STDIN_FILENO, original) } }
        watchResizes()

        var acceptInputAfter: Date? = .distantFuture
        var reattached = false
        var fds = [
            pollfd(fd: client.fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: resizeReadFD, events: Int16(POLLIN), revents: 0),
        ]
        var reader = FrameReader()
        while true {
            if poll(&fds, nfds_t(fds.count), -1) < 0 {
                if errno == EINTR { continue }
                break
            }

            if fds[0].revents != 0 {
                guard case let .some(.some(bytes)) = UnixSocket.readChunk(client.fd) else {
                    finish(original, message: "\r\n[orbit: the session service stopped]\r\n", code: 1)
                }
                reader.append(bytes)
                do {
                    while let message = try reader.next() {
                        switch message {
                        case let .output(data): UnixSocket.writeAll(STDOUT_FILENO, data, patience: .max)
                        case let .attached(reply): reattached = !reply.created
                        case .replayDone:
                            // A new session has nothing replayed, and its shell
                            // may be waiting for answers to its own queries.
                            acceptInputAfter = reattached ? Date().addingTimeInterval(replaySettle) : nil
                        case let .exited(code): finish(original, message: nil, code: code)
                        case let .error(text): finish(original, message: "\r\n[orbit: \(text)]\r\n", code: 1)
                        default: break
                        }
                    }
                } catch {
                    finish(original, message: "\r\n[orbit: \(error)]\r\n", code: 1)
                }
            }

            if fds[1].revents != 0 {
                guard case let .some(.some(bytes)) = UnixSocket.readChunk(STDIN_FILENO) else {
                    // The terminal closed: leave the session running.
                    finish(original, message: nil, code: 0)
                }
                if let after = acceptInputAfter, Date() >= after {
                    acceptInputAfter = nil
                }
                if acceptInputAfter == nil {
                    try? client.send(.input(bytes))
                }
            }

            if fds[2].revents != 0 {
                var drain = [UInt8](repeating: 0, count: 64)
                _ = read(resizeReadFD, &drain, drain.count)
                try? client.send(.resize(terminalSize()))
            }
        }
        finish(original, message: nil, code: 1)
    }

    static func terminalSize() -> TerminalSize {
        var size = winsize()
        guard ioctl(STDIN_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else {
            return TerminalSize(columns: 80, rows: 24)
        }
        return TerminalSize(columns: size.ws_col, rows: size.ws_row)
    }

    /// Raw mode: every byte passes through untouched; the session's own
    /// terminal does the line editing and signals.
    private static func makeRaw(_ fd: Int32) -> termios? {
        var original = termios()
        guard tcgetattr(fd, &original) == 0 else { return nil }
        var raw = original
        cfmakeraw(&raw)
        tcsetattr(fd, TCSANOW, &raw)
        return original
    }

    private static func restore(_ fd: Int32, _ settings: termios) {
        var settings = settings
        tcsetattr(fd, TCSANOW, &settings)
    }

    private static func watchResizes() {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return }
        resizeReadFD = ends[0]
        resizeWriteFD = ends[1]
        UnixSocket.setNonBlocking(resizeWriteFD)
        signal(SIGWINCH) { _ in
            var byte: UInt8 = 1
            _ = write(resizeWriteFD, &byte, 1)
        }
    }

    private static func finish(_ original: termios?, message: String?, code: Int32) -> Never {
        if let original { restore(STDIN_FILENO, original) }
        if let message { UnixSocket.writeAll(STDOUT_FILENO, Data(message.utf8)) }
        exit(code)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("orbit: \(message)\n".utf8))
        exit(1)
    }
}

/// A pipe the SIGWINCH handler writes to, read by the relay's poll loop.
nonisolated(unsafe) private var resizeReadFD: Int32 = -1
nonisolated(unsafe) private var resizeWriteFD: Int32 = -1
