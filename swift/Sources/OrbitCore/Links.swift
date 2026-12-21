import Foundation

/// Paths a terminal shows, as something to open.
public enum FileLink {
    /// Resolves `text` against `directory`, dropping a `:line` or
    /// `:line:column` suffix such as compilers print (`main.rs:42:9`).
    /// Nil if nothing exists there.
    public static func resolve(_ text: String, relativeTo directory: String,
                               exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        var candidate = text.trimmingCharacters(in: .whitespaces)
        if candidate.hasPrefix("~/") {
            candidate = FileManager.default.homeDirectoryForCurrentUser.path + candidate.dropFirst(1)
        }
        let absolute = candidate.hasPrefix("/") ? candidate : directory + "/" + candidate
        let standardized = (absolute as NSString).standardizingPath
        if exists(standardized) { return standardized }
        let stripped = stripPosition(standardized)
        return stripped != standardized && exists(stripped) ? stripped : nil
    }

    /// `file.rs:42:9` → `file.rs`; `file.rs:42` → `file.rs`.
    static func stripPosition(_ path: String) -> String {
        var parts = path.split(separator: ":", omittingEmptySubsequences: false)
        var removed = 0
        while removed < 2, parts.count > 1, let last = parts.last, !last.isEmpty, last.allSatisfy(\.isNumber) {
            parts.removeLast()
            removed += 1
        }
        return parts.joined(separator: ":")
    }
}

/// Quoting for words typed at a shell prompt.
public enum ShellWords {
    /// Leaves plain paths as they are; single-quotes anything else, which
    /// every common shell (sh, bash, zsh, fish) reads the same way.
    public static func quote(_ word: String) -> String {
        let plain = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+,@%=:")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
