import Foundation

/// How a session's shell is started: the account's login shell, through
/// `login(1)` on macOS as Terminal and Ghostty do, so it gets a proper login
/// environment, with Ghostty's shell integration injected for fish and zsh.
public struct LoginShell: Equatable, Sendable {
    public var path: String
    public var arguments: [String]
    public var environment: [String: String]

    /// - Parameters:
    ///   - shell: the user's shell, e.g. `/opt/homebrew/bin/fish`.
    ///   - user: the account name, for `login -f`.
    ///   - environment: what the shell inherits, already cleaned.
    ///   - sessionID: exported as `ORBIT_SESSION`.
    public static func make(
        shell: String,
        user: String,
        environment base: [String: String],
        sessionID: String,
        runtimeDirectory: String?
    ) -> LoginShell {
        var environment = base
        for name in ["PWD", "OLDPWD", "_", "SHLVL"] { environment.removeValue(forKey: name) }
        // The relay's own session variables are replaced with this session's.
        environment[Identity.Environment.session] = sessionID
        if let runtimeDirectory {
            environment[Identity.Environment.runtimeDir] = runtimeDirectory
            environment[Identity.Environment.controlSocket] =
                runtimeDirectory + "/" + RuntimeDirectory.controlSocketName
        }
        // Programs look at TERM_PROGRAM to learn what the terminal can do,
        // images among it (Codex, for one, needs it to show them). The
        // terminal is libghostty, so orbit answers as Ghostty does;
        // ORBIT_SESSION still tells a script it runs in orbit.
        environment["TERM_PROGRAM"] = "ghostty"
        environment["TERM_PROGRAM_VERSION"] = Identity.ghosttyVersion
        environment["COLORTERM"] = "truecolor"
        injectShellIntegration(shell: shell, into: &environment)

        #if os(macOS)
        // `login -flp`: no password, keep this environment, and don't make
        // login itself the login shell; bash's `exec -l` does that instead.
        let command = "exec -l " + quote(shell)
        return LoginShell(
            path: "/usr/bin/login",
            arguments: ["login", "-flp", user, "/bin/bash", "--noprofile", "--norc", "-c", command],
            environment: environment)
        #else
        let name = "-" + (shell as NSString).lastPathComponent
        return LoginShell(path: shell, arguments: [name], environment: environment)
        #endif
    }

    /// Ghostty finds its shell integration through `GHOSTTY_RESOURCES_DIR`,
    /// but only injects it when it starts the shell itself. Here the session
    /// service starts the shell, so it injects the same way Ghostty does.
    static func injectShellIntegration(shell: String, into environment: inout [String: String]) {
        guard let resources = environment["GHOSTTY_RESOURCES_DIR"], !resources.isEmpty else { return }
        let integration = resources + "/shell-integration"
        environment["GHOSTTY_SHELL_FEATURES"] = environment["GHOSTTY_SHELL_FEATURES"] ?? "cursor:blink,path,title"
        switch (shell as NSString).lastPathComponent {
        case "fish":
            let existing = environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 }
                ?? "/usr/local/share:/usr/share"
            environment["XDG_DATA_DIRS"] = integration + ":" + existing
            environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = integration
        case "zsh":
            if let existing = environment["ZDOTDIR"], !existing.isEmpty {
                environment["GHOSTTY_ZSH_ZDOTDIR"] = existing
            }
            environment["ZDOTDIR"] = integration + "/zsh"
        default:
            break
        }
    }

    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The account's shell and name, from the password database.
    public static func account() -> (shell: String, user: String) {
        guard let entry = getpwuid(getuid()) else { return ("/bin/zsh", NSUserName()) }
        let shell = entry.pointee.pw_shell.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        return (shell ?? "/bin/zsh", String(cString: entry.pointee.pw_name))
    }
}
