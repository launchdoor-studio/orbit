import Foundation

/// The layout orbit restores on launch: its windows, their tabs, and the
/// session behind each tab. Saved to `~/.config/orbit/workspace.json`.
///
/// A tab whose session still runs in the service reconnects to it; one whose
/// session has ended opens a fresh login shell in its saved directory.
public struct Workspace: Codable, Equatable, Sendable {
    public var version = 1
    public var windows: [WindowLayout] = []
    public init(windows: [WindowLayout] = []) { self.windows = windows }

    public var sessionIDs: [String] { windows.flatMap { $0.tabs.flatMap(\.tree.sessions) } }
}

public struct WindowLayout: Codable, Equatable, Sendable {
    public var frame: Frame
    public var tabs: [TabLayout]
    public var selectedTab: Int
    public init(frame: Frame, tabs: [TabLayout], selectedTab: Int) {
        self.frame = frame
        self.tabs = tabs
        self.selectedTab = selectedTab
    }
}

public struct TabLayout: Codable, Equatable, Sendable {
    /// The focused pane's session (the only one, without splits).
    public var session: String
    public var workingDirectory: String?
    public var title: String?
    /// The tab's panes, when it is split.
    public var panes: PaneTree?
    /// A name you gave the tab, shown in place of its shell's title.
    public var name: String?
    public init(session: String, workingDirectory: String?, title: String?, panes: PaneTree? = nil,
                name: String? = nil) {
        self.session = session
        self.workingDirectory = workingDirectory
        self.title = title
        self.panes = panes
        self.name = name
    }

    /// The panes to open: the saved split, or the one pane.
    public var tree: PaneTree {
        if let panes, panes.pane(session) != nil { return panes }
        return .pane(.init(session: session, workingDirectory: workingDirectory, title: title))
    }
}

public struct Frame: Codable, Equatable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Reads and writes the workspace file. Writes go to a temporary file that
/// replaces the old one in a single rename, and the previous good file is
/// kept as `workspace.json.bak`, which a damaged file falls back to.
public struct WorkspaceStore: Sendable {
    public let file: URL
    public init(file: URL = Paths().workspaceFile) { self.file = file }

    var backup: URL { file.appendingPathExtension("bak") }

    public func load() -> Workspace? {
        for candidate in [file, backup] {
            if let data = try? Data(contentsOf: candidate),
               let workspace = try? JSONDecoder().decode(Workspace.self, from: data) {
                return workspace
            }
        }
        return nil
    }

    public func save(_ workspace: Workspace) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(workspace)
        if let current = try? Data(contentsOf: file),
           (try? JSONDecoder().decode(Workspace.self, from: current)) != nil {
            try? current.write(to: backup, options: .atomic)
        }
        try data.write(to: file, options: .atomic)
    }

    /// A new session id: random, private to orbit and the shell.
    public static func newSessionID() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}
