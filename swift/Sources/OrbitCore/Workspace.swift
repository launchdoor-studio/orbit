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
    /// The window's folders, in order. Each tab names its folder; nil in a
    /// workspace saved before folders, whose tabs all go in one.
    public var folders: [FolderLayout]?
    public init(frame: Frame, tabs: [TabLayout], selectedTab: Int, folders: [FolderLayout]? = nil) {
        self.frame = frame
        self.tabs = tabs
        self.selectedTab = selectedTab
        self.folders = folders
    }

    /// The folders to open and the tabs to put in them: every tab gets a
    /// folder that is listed, a folder without tabs is dropped, and a tab
    /// that names no folder (or one that isn't listed) goes in the first.
    public var resolved: (folders: [FolderLayout], tabs: [TabLayout]) {
        var folders = folders ?? []
        var tabs = tabs
        let known = Set(folders.map(\.id))
        for index in tabs.indices where !known.contains(tabs[index].folder ?? "") {
            if folders.isEmpty { folders.append(FolderLayout(id: FolderLayout.newID(), name: FolderLayout.defaultName)) }
            tabs[index].folder = folders[0].id
        }
        let used = Set(tabs.compactMap(\.folder))
        return (folders.filter { used.contains($0.id) }, tabs)
    }
}

/// A named group of a window's tabs, with a space of its own: the tab bar
/// shows one folder's tabs at a time.
public struct FolderLayout: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static let defaultName = "Default"
    public static func newID() -> String { UUID().uuidString }

    /// A name for a new folder that no other folder has: "Folder 2" and on.
    public static func freshName(among names: [String]) -> String {
        var number = names.count + 1
        while names.contains("Folder \(number)") { number += 1 }
        return "Folder \(number)"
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
    /// The id of the folder the tab is in.
    public var folder: String?
    public init(session: String, workingDirectory: String?, title: String?, panes: PaneTree? = nil,
                name: String? = nil, folder: String? = nil) {
        self.folder = folder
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
