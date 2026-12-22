import Foundation

/// orbit's settings, stored as versioned JSON in `~/.config/orbit/settings.json`.
///
/// On first launch, botttle's `settings.json` is read once and the settings
/// that still mean the same thing are carried over; botttle's file is left in
/// place. Unknown or missing keys fall back to defaults, so an older or newer
/// file still loads.
public struct Settings: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = Settings.currentVersion
    public var theme = Palette.defaultName
    /// Nil uses the terminal engine's default font.
    public var fontFamily: String?
    public var fontSize: Double = 13
    /// Row height as a multiple of the font size.
    public var lineHeight: Double = 1.4
    public var ligatures = true
    /// Heavier glyph strokes, closer to how iTerm2 and Terminal draw text.
    public var thickerText = true
    public var cursorShape: CursorShape = .block
    /// Overrides the theme's background, as `#rrggbb`.
    public var background: String?
    /// How opaque the window is, 0.3 to 1.0.
    public var opacity: Double = 1.0
    public var blur = false
    /// How far the blur spreads, in points: low keeps shapes behind the
    /// window recognisable, high smooths them into frosted glass.
    public var blurStrength: Double = 50
    /// ctrl-v with an image on the clipboard types the path of a saved copy.
    public var pasteImages = true
    /// shift-enter sends ESC CR, which coding CLIs read as a newline.
    public var shiftEnterNewline = true
    public var copyOnSelect = true
    /// Veil the panes of a split that don't have focus.
    public var dimInactivePanes = false
    /// Where a window's tabs are: a bar along the top, or a list down the
    /// left or right side.
    public var tabPlacement: TabPlacement = .top
    public var sidebarWidth: Double = 230
    /// The side list, folded away (its button stays in the title bar).
    public var sidebarCollapsed = false
    /// Ask before closing a pane, tab or window whose program still runs.
    public var confirmClosingRunning = true
    /// Ask before "Quit and End All Sessions".
    public var confirmEndingAll = true

    public enum CursorShape: String, Codable, Sendable { case block, bar, underline }

    public enum TabPlacement: String, Codable, Sendable, CaseIterable {
        case top, left, right
        public var title: String {
            switch self {
            case .top: "Tabs on Top"
            case .left: "Tabs on the Left"
            case .right: "Tabs on the Right"
            }
        }
    }

    public static let sidebarWidths: ClosedRange<Double> = 160...420
    public static let blurStrengths: ClosedRange<Double> = 5...100
    /// The opacities the command palette offers.
    public static let opacityPresets: [Double] = [1.0, 0.95, 0.9, 0.85, 0.8, 0.75, 0.7, 0.6, 0.5, 0.4, 0.3]

    public init() {}

    public var palette: Palette { Palette.named(theme) ?? .orbitDark }

    /// Switches theme. A background override stays only while the new
    /// theme's text remains readable on it (3:1 contrast); a black override
    /// carried into a light theme would leave dark text on black.
    public mutating func choose(theme name: String) {
        guard let next = Palette.named(name) else { return }
        theme = name
        if let override = background.flatMap({ UInt32($0.dropFirst(), radix: 16) }),
           Contrast.ratio(override, next.foreground) < 3 {
            background = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        version = value(.version, defaults.version)
        theme = value(.theme, defaults.theme)
        fontFamily = value(.fontFamily, defaults.fontFamily)
        fontSize = value(.fontSize, defaults.fontSize)
        lineHeight = value(.lineHeight, defaults.lineHeight)
        ligatures = value(.ligatures, defaults.ligatures)
        thickerText = value(.thickerText, defaults.thickerText)
        cursorShape = value(.cursorShape, defaults.cursorShape)
        background = value(.background, defaults.background)
        opacity = value(.opacity, defaults.opacity)
        blur = value(.blur, defaults.blur)
        blurStrength = min(max(value(.blurStrength, defaults.blurStrength), Self.blurStrengths.lowerBound),
                           Self.blurStrengths.upperBound)
        pasteImages = value(.pasteImages, defaults.pasteImages)
        shiftEnterNewline = value(.shiftEnterNewline, defaults.shiftEnterNewline)
        copyOnSelect = value(.copyOnSelect, defaults.copyOnSelect)
        dimInactivePanes = value(.dimInactivePanes, defaults.dimInactivePanes)
        tabPlacement = value(.tabPlacement, defaults.tabPlacement)
        sidebarWidth = min(max(value(.sidebarWidth, defaults.sidebarWidth), Self.sidebarWidths.lowerBound),
                           Self.sidebarWidths.upperBound)
        sidebarCollapsed = value(.sidebarCollapsed, defaults.sidebarCollapsed)
        confirmClosingRunning = value(.confirmClosingRunning, defaults.confirmClosingRunning)
        confirmEndingAll = value(.confirmEndingAll, defaults.confirmEndingAll)
    }

    /// Carries over botttle's settings (snake_case keys, its own theme names).
    public static func migrated(fromBotttle data: Data) -> Settings? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var settings = Settings()
        if let theme = object["theme"] as? String {
            let renamed = theme.replacingOccurrences(of: "Botttle", with: "Orbit")
            if Palette.named(renamed) != nil { settings.theme = renamed }
        }
        if let family = object["terminal_font_family"] as? String, !family.isEmpty { settings.fontFamily = family }
        if let size = object["terminal_font_size"] as? Double, (6...72).contains(size) { settings.fontSize = size }
        if let height = object["line_height"] as? Double, (0.8...2.0).contains(height) { settings.lineHeight = height }
        if let ligatures = object["ligatures"] as? Bool { settings.ligatures = ligatures }
        if let shape = (object["cursor_shape"] as? String)?.lowercased(),
           let cursor = CursorShape(rawValue: shape) {
            settings.cursorShape = cursor
        }
        if let background = object["background"] as? String, background.hasPrefix("#") {
            settings.background = background
        }
        if let opacity = object["opacity"] as? Double { settings.opacity = min(max(opacity, 0.3), 1) }
        if let blur = object["blur"] as? Bool { settings.blur = blur }
        if let paste = object["paste_images"] as? Bool { settings.pasteImages = paste }
        if let shiftEnter = object["shift_enter_newline"] as? Bool { settings.shiftEnterNewline = shiftEnter }
        if let copy = object["copy_on_select"] as? Bool { settings.copyOnSelect = copy }
        return settings
    }

    /// The terminal engine's view of these settings.
    public var terminalConfig: TerminalConfig {
        var config = TerminalConfig()
        config.palette = palette
        config.fontFamily = fontFamily
        config.fontSize = fontSize
        config.lineHeight = lineHeight
        config.ligatures = ligatures
        config.thickerText = thickerText
        config.cursorShape = cursorShape
        config.background = background.flatMap { UInt32($0.dropFirst(), radix: 16) }
        config.opacity = opacity
        config.blur = blur ? Int(blurStrength.rounded()) : 0
        config.shiftEnterNewline = shiftEnterNewline
        config.copyOnSelect = copyOnSelect
        return config
    }
}

public struct SettingsStore: Sendable {
    public let file: URL
    public let legacyFile: URL

    public init(paths: Paths = Paths(), legacyDirectory: URL = Paths.legacyConfigDirectory()) {
        file = paths.settingsFile
        legacyFile = legacyDirectory.appendingPathComponent("settings.json")
    }

    /// orbit's settings; on first launch, botttle's migrated (and saved);
    /// otherwise defaults.
    public func load() -> Settings {
        if let data = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            return settings
        }
        if let data = try? Data(contentsOf: legacyFile), let settings = Settings.migrated(fromBotttle: data) {
            try? save(settings)
            return settings
        }
        return Settings()
    }

    public func save(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: file, options: .atomic)
    }
}

/// WCAG contrast between two `0xrrggbb` colours, from 1 to 21.
public enum Contrast {
    public static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 0xff) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
