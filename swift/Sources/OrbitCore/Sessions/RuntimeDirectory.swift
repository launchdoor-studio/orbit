import Foundation

/// The private folder where orbit's sockets live: `ORBIT_RUNTIME_DIR`, or
/// `/tmp/orbit-<uid>`. It must be a real directory owned by this user and
/// closed to everyone else, or orbit refuses to use it, as botttle did.
public enum RuntimeDirectory {
    public static let sessionSocketName = "sessions.sock"
    public static let serviceLockName = "service.lock"
    public static let controlSocketName = "control.sock"

    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        let path = environment[Identity.Environment.runtimeDir].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/tmp/\(Identity.name)-\(getuid())"
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw SessionError.system("cannot create \(path)", errno)
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw SessionError.system("cannot inspect \(path)", errno) }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR
        guard isDirectory, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw SessionError.unsafeRuntimeDirectory(path)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func sessionSocket() throws -> URL {
        try url().appendingPathComponent(sessionSocketName)
    }
}

public enum SessionError: Error, CustomStringConvertible, Equatable {
    case system(String, Int32)
    case unsafeRuntimeDirectory(String)
    case protocolViolation(String)
    case serviceUnavailable
    case refused(String)

    public var description: String {
        switch self {
        case let .system(what, code): "\(what): \(String(cString: strerror(code)))"
        case let .unsafeRuntimeDirectory(path): "unsafe session runtime directory \(path)"
        case let .protocolViolation(what): "session protocol: \(what)"
        case .serviceUnavailable: "the session service could not be reached"
        case let .refused(why): why
        }
    }
}
