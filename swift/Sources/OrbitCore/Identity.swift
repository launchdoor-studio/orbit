import Foundation

/// The names orbit goes by, and the ones botttle used before the rename.
///
/// Everything that spells out the app's name, bundle ID, config folder or
/// environment variables reads it from here, so the rename lives in one place.
public enum Identity {
    public static let name = "orbit"
    public static let bundleID = "dev.orbit"
    public static let version = "0.1.5"
    /// The Ghostty release libghostty is built from (scripts/build-libghostty.sh).
    public static let ghosttyVersion = "1.3.1"

    /// Environment variables orbit sets in every session.
    public enum Environment {
        public static let session = "ORBIT_SESSION"
        public static let controlSocket = "ORBIT_CONTROL_SOCKET"
        public static let runtimeDir = "ORBIT_RUNTIME_DIR"
    }

    /// botttle's names, kept so orbit can find and import its files.
    public enum Legacy {
        public static let name = "botttle"
        public static let bundleID = "dev.botttle"
        public static let mcpServerName = "botttle"
    }
}

/// Where orbit keeps its files.
public struct Paths: Sendable {
    public let configDirectory: URL

    /// `XDG_CONFIG_HOME` when it is set, otherwise `~/.config`; the same rule
    /// botttle follows, so the two folders sit side by side.
    public static func configRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
        }
        return home.appendingPathComponent(".config", isDirectory: true)
    }

    public init(configRoot: URL = Paths.configRoot()) {
        configDirectory = configRoot.appendingPathComponent(Identity.name, isDirectory: true)
    }

    public var settingsFile: URL { configDirectory.appendingPathComponent("settings.json") }
    public var workspaceFile: URL { configDirectory.appendingPathComponent("workspace.json") }

    /// botttle's folder, read once on first launch and left in place.
    public static func legacyConfigDirectory(configRoot: URL = Paths.configRoot()) -> URL {
        configRoot.appendingPathComponent(Identity.Legacy.name, isDirectory: true)
    }
}
