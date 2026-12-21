import Foundation

/// The program a terminal is running in front of its shell, as iTerm2 names
/// it when you close a busy tab: "vim", "npm", "ssh".
public enum ForegroundProgram {
    /// Shells and the login wrapper: in front, they mean nothing is running.
    static let shells: Set<String> = [
        "bash", "zsh", "fish", "sh", "dash", "ksh", "mksh", "tcsh", "csh", "nu", "xonsh", "elvish", "login",
    ]

    public static func isShell(_ name: String) -> Bool {
        var name = (name as NSString).lastPathComponent
        if name.hasPrefix("-") { name.removeFirst() }
        return shells.contains(name)
    }

    /// The foreground process group's leader, unless it is a shell.
    public static func running(onTerminal fd: Int32) -> String? {
        #if os(macOS)
        let group = tcgetpgrp(fd)
        guard group > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(group, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty || isShell(name) ? nil : name
        #else
        return nil
        #endif
    }
}
