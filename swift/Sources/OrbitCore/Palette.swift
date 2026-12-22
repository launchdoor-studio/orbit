/// A terminal colour palette, as plain `0xrrggbb` values. The twelve
/// themes are in `Palettes.swift`.
public struct Palette: Sendable, Equatable {
    public enum Appearance: String, Codable, Sendable { case dark, light }

    public var name: String
    public var appearance: Appearance
    public var background: UInt32
    public var foreground: UInt32
    /// The one accent, kept for what needs attention.
    public var accent: UInt32
    public var cursor: UInt32
    public var selection: UInt32
    /// 0-7 normal, 8-15 bright.
    public var ansi: [UInt32]

    /// Monochrome greys with one copper accent.
    public static let orbitDark = all[0]
    public static let defaultName = "Orbit Dark"
}

/// The settings orbit hands the terminal engine, in Ghostty's config syntax.
///
/// orbit doesn't read the user's own Ghostty config: it is a different app,
/// and its look and keys are orbit's. Everything the engine needs is written
/// out here instead.
public struct TerminalConfig: Sendable {
    public var palette: Palette = .orbitDark
    public var fontFamily: String?
    public var fontSize: Double = 13
    /// Row height as a multiple of the font size, as botttle measured it.
    public var lineHeight: Double = 1.4
    public var ligatures = true
    public var thickerText = true
    public var cursorShape: Settings.CursorShape = .block
    /// Overrides the palette's background.
    public var background: UInt32?
    public var opacity: Double = 1.0
    /// The blur radius behind a see-through window; 0 is none.
    public var blur = 0
    public var shiftEnterNewline = true
    public var copyOnSelect = true
    /// Run directly, without a shell. Nil runs the login shell.
    public var command: [String]?

    public init() {}

    /// A font's natural row is about 1.2 times its size; Ghostty adjusts
    /// from there, botttle multiplied the size. This converts between them.
    static let naturalLineHeight = 1.2

    public var ghosttyConfig: String {
        func hex(_ value: UInt32) -> String {
            let digits = String(value, radix: 16)
            return "#" + String(repeating: "0", count: max(0, 6 - digits.count)) + digits
        }
        var lines = [
            "background = \(hex(background ?? palette.background))",
            "foreground = \(hex(palette.foreground))",
            "cursor-color = \(hex(palette.cursor))",
            "selection-background = \(hex(palette.selection))",
            "font-size = \(fontSize)",
            "cursor-style = \(cursorShape.rawValue)",
            "window-padding-x = 8",
            "window-padding-y = 6",
            "window-padding-balance = true",
            "background-opacity = \(min(max(opacity, 0.3), 1))",
            "background-blur = \(blur > 0 ? String(min(blur, 255)) : "false")",
            "copy-on-select = \(copyOnSelect ? "clipboard" : "false")",
            // orbit asks before closing; the engine shouldn't ask again.
            "confirm-close-surface = false",
            "shell-integration = detect",
        ]
        let adjust = Int(((lineHeight / Self.naturalLineHeight) - 1) * 100)
        if adjust != 0 { lines.append("adjust-cell-height = \(adjust)%") }
        if thickerText {
            // Ghostty's full strength reads as bold; this is nearer iTerm2.
            lines.append("font-thicken = true")
            lines.append("font-thicken-strength = 160")
        }
        if !ligatures {
            lines.append("font-feature = -calt")
            lines.append("font-feature = -liga")
        }
        // Coding CLIs read ESC CR as a newline rather than a send.
        if shiftEnterNewline { lines.append("keybind = shift+enter=text:\\x1b\\r") }
        if let fontFamily { lines.append("font-family = \(fontFamily)") }
        if let command, !command.isEmpty {
            let words = command.map { $0.contains(" ") ? "\"\($0)\"" : $0 }
            lines.append("command = direct:" + words.joined(separator: " "))
        }
        for (index, color) in palette.ansi.enumerated() {
            lines.append("palette = \(index)=\(hex(color))")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
