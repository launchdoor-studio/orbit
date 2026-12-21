import Foundation

/// A session's recent output, replayed into a fresh terminal on reattach so
/// it shows what it showed before.
///
/// Bounded: once full, the oldest output goes. A replay must not begin in
/// the middle of an escape sequence or a line, so after trimming, the buffer
/// starts just past the next newline instead.
public struct ReplayBuffer: Sendable {
    public let capacity: Int
    private var storage = Data()
    /// True once anything has been trimmed, so a replay starts mid-history.
    public private(set) var truncated = false

    public init(capacity: Int = 2 * 1024 * 1024) {
        self.capacity = capacity
    }

    public mutating func append(_ bytes: Data) {
        storage.append(bytes)
        guard storage.count > capacity else { return }
        // Trim to three quarters, so trimming happens rarely.
        var cut = storage.count - capacity * 3 / 4
        if let newline = storage[(storage.startIndex + cut)...].firstIndex(of: 0x0A) {
            cut = newline - storage.startIndex + 1
        }
        storage.removeSubrange(storage.startIndex..<(storage.startIndex + cut))
        storage = Data(storage)
        truncated = true
    }

    public var contents: Data { storage }
    public var count: Int { storage.count }
}
