import Foundation

/// The local protocol between orbit's processes and its session service.
///
/// Each message is one frame: a kind byte, a big-endian 32-bit length, then
/// the payload. Terminal bytes travel as raw payloads; everything else is
/// JSON. A version mismatch is caught by the first message, `hello`.
public enum SessionMessage: Equatable, Sendable {
    // To the service
    case hello(version: UInt32)
    case attach(AttachRequest)
    case input(Data)
    case resize(TerminalSize)
    case terminate(ids: [String])
    case list
    /// What each session is running in front of its shell, if anything.
    case foreground(ids: [String])

    // From the service
    case welcome(version: UInt32)
    case attached(AttachReply)
    case output(Data)
    case replayDone
    case exited(code: Int32)
    case sessions([SessionInfo])
    /// Session id to program name, for those running one.
    case running([String: String])
    case ok
    case error(String)

    /// 2 since a build that had more messages; kept so a running service
    /// from it still accepts this app.
    public static let version: UInt32 = 2
    static let maxPayload = 16 * 1024 * 1024
}

public struct TerminalSize: Codable, Equatable, Sendable {
    public var columns: UInt16
    public var rows: UInt16
    public init(columns: UInt16, rows: UInt16) {
        self.columns = columns
        self.rows = rows
    }
}

public struct AttachRequest: Codable, Equatable, Sendable {
    public var id: String
    /// Where a new session starts. Ignored when the session already exists.
    public var workingDirectory: String?
    public var size: TerminalSize
    /// The environment a new session's shell starts with.
    public var environment: [String: String]

    public init(id: String, workingDirectory: String?, size: TerminalSize, environment: [String: String]) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.size = size
        self.environment = environment
    }
}


public struct AttachReply: Codable, Equatable, Sendable {
    /// False when an existing session was reattached.
    public var created: Bool
    public init(created: Bool) { self.created = created }
}

public struct SessionInfo: Codable, Equatable, Sendable {
    public var id: String
    public var pid: Int32
    public var attached: Bool
    public init(id: String, pid: Int32, attached: Bool) {
        self.id = id
        self.pid = pid
        self.attached = attached
    }
}

extension SessionMessage {
    private enum Kind: UInt8 {
        case hello = 1, attach, input, resize, terminate, list, foreground
        case welcome = 64, attached, output, replayDone, exited, sessions, ok, error, running
    }

    public func encoded() -> Data {
        let kind: Kind
        let payload: Data
        let json = JSONEncoder()
        switch self {
        case let .hello(version): kind = .hello; payload = Self.number(version)
        case let .attach(request): kind = .attach; payload = (try? json.encode(request)) ?? Data()
        case let .input(bytes): kind = .input; payload = bytes
        case let .resize(size): kind = .resize; payload = (try? json.encode(size)) ?? Data()
        case let .terminate(ids): kind = .terminate; payload = (try? json.encode(ids)) ?? Data()
        case .list: kind = .list; payload = Data()
        case let .foreground(ids): kind = .foreground; payload = (try? json.encode(ids)) ?? Data()
        case let .running(names): kind = .running; payload = (try? json.encode(names)) ?? Data()
        case let .welcome(version): kind = .welcome; payload = Self.number(version)
        case let .attached(reply): kind = .attached; payload = (try? json.encode(reply)) ?? Data()
        case let .output(bytes): kind = .output; payload = bytes
        case .replayDone: kind = .replayDone; payload = Data()
        case let .exited(code): kind = .exited; payload = Self.number(UInt32(bitPattern: code))
        case let .sessions(list): kind = .sessions; payload = (try? json.encode(list)) ?? Data()
        case .ok: kind = .ok; payload = Data()
        case let .error(message): kind = .error; payload = Data(message.utf8)
        }
        var frame = Data([kind.rawValue])
        frame.append(Self.number(UInt32(payload.count)))
        frame.append(payload)
        return frame
    }

    static func decode(kind rawKind: UInt8, payload: Data) throws -> SessionMessage {
        guard let kind = Kind(rawValue: rawKind) else {
            throw SessionError.protocolViolation("unknown message kind \(rawKind)")
        }
        let json = JSONDecoder()
        do {
            switch kind {
            case .hello: return .hello(version: try number(payload))
            case .attach: return .attach(try json.decode(AttachRequest.self, from: payload))
            case .input: return .input(payload)
            case .resize: return .resize(try json.decode(TerminalSize.self, from: payload))
            case .terminate: return .terminate(ids: try json.decode([String].self, from: payload))
            case .list: return .list
            case .foreground: return .foreground(ids: try json.decode([String].self, from: payload))
            case .running: return .running(try json.decode([String: String].self, from: payload))
            case .welcome: return .welcome(version: try number(payload))
            case .attached: return .attached(try json.decode(AttachReply.self, from: payload))
            case .output: return .output(payload)
            case .replayDone: return .replayDone
            case .exited: return .exited(code: Int32(bitPattern: try number(payload)))
            case .sessions: return .sessions(try json.decode([SessionInfo].self, from: payload))
            case .ok: return .ok
            case .error: return .error(String(decoding: payload, as: UTF8.self))
            }
        } catch let error as SessionError {
            throw error
        } catch {
            throw SessionError.protocolViolation("malformed \(kind) message")
        }
    }

    private static func number(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func number(_ data: Data) throws -> UInt32 {
        guard data.count == 4 else { throw SessionError.protocolViolation("bad number") }
        return data.reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Collects bytes from a stream and hands back whole messages.
public struct FrameReader: Sendable {
    private var buffer = Data()
    public init() {}

    public mutating func append(_ bytes: Data) { buffer.append(bytes) }

    /// The next complete message, or nil until more bytes arrive.
    public mutating func next() throws -> SessionMessage? {
        guard buffer.count >= 5 else { return nil }
        let start = buffer.startIndex
        let length = buffer[(start + 1)..<(start + 5)].reduce(0) { $0 << 8 | Int($1) }
        guard length <= SessionMessage.maxPayload else {
            throw SessionError.protocolViolation("message of \(length) bytes is too large")
        }
        guard buffer.count >= 5 + length else { return nil }
        let kind = buffer[start]
        let payload = Data(buffer[(start + 5)..<(start + 5 + length)])
        buffer.removeSubrange(start..<(start + 5 + length))
        return try SessionMessage.decode(kind: kind, payload: payload)
    }
}
