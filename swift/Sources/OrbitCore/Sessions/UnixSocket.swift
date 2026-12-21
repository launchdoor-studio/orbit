import Foundation

/// Thin wrappers over Unix-domain sockets, enough for the session service.
enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw SessionError.refused("socket path is too long: \(path)") }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func connect(_ path: String) throws -> Int32 {
        var address = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SessionError.system("socket", errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        noSigPipe(fd)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw SessionError.system("connect \(path)", code)
        }
        return fd
    }

    static func listen(_ path: String) throws -> Int32 {
        var address = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SessionError.system("socket", errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        unlink(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Foundation.listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw SessionError.system("listen on \(path)", code)
        }
        return fd
    }

    /// Only this user's processes may talk to the service.
    static func peerIsSameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setNonBlocking(_ fd: Int32, _ enabled: Bool = true) {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, enabled ? flags | O_NONBLOCK : flags & ~O_NONBLOCK)
    }

    /// Writes everything, waiting while the other side catches up, but not
    /// forever: a reader stuck for `patience` seconds is given up on, so one
    /// frozen terminal can't stall the service's other sessions.
    @discardableResult
    static func writeAll(_ fd: Int32, _ data: Data, patience: Int = 5) -> Bool {
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return true }
            var remaining = raw.count
            var waited = 0
            while remaining > 0 {
                let written = write(fd, pointer, remaining)
                if written > 0 {
                    pointer += written
                    remaining -= written
                } else if written < 0 && (errno == EINTR) {
                    continue
                } else if written < 0 && errno == EAGAIN {
                    var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&poller, 1, 1000) == 0 {
                        waited += 1
                        if waited >= patience { return false }
                    }
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// One read of up to 64 KiB. Empty means end of stream; nil means "try again".
    static func readChunk(_ fd: Int32) -> Data?? {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(fd, &buffer, buffer.count)
        if count > 0 { return .some(Data(buffer[0..<count])) }
        if count == 0 { return .some(nil) }
        if errno == EAGAIN || errno == EINTR { return .none }
        return .some(nil)
    }
}
