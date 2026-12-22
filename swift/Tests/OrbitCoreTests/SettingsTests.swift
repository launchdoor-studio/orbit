import Foundation
import Testing
@testable import OrbitCore

@Test func allTwelveThemesArePortedWithFullPalettes() {
    #expect(Palette.all.count == 12)
    #expect(Palette.all.allSatisfy { $0.ansi.count == 16 })
    #expect(Set(Palette.all.map(\.name)).count == 12)
    #expect(Palette.orbitDark.name == Palette.defaultName)
    #expect(Palette.orbitDark.accent == 0xc8875a)
    #expect(Palette.named("Gruvbox Light")?.appearance == .light)
}

@Test func botttleSettingsCarryOver() throws {
    let botttle = """
    {"theme": "Botttle Light", "terminal_font_family": "MonoLisa", "terminal_font_size": 14.0,
     "line_height": 1.4, "ligatures": false, "cursor_shape": "bar", "opacity": 0.1,
     "paste_images": false, "icon_style": "bright", "browser_allow_localhost": true}
    """
    let settings = try #require(Settings.migrated(fromBotttle: Data(botttle.utf8)))
    #expect(settings.theme == "Orbit Light")
    #expect(settings.fontFamily == "MonoLisa")
    #expect(settings.fontSize == 14)
    #expect(settings.lineHeight == 1.4)
    #expect(!settings.ligatures)
    #expect(settings.cursorShape == .bar)
    #expect(settings.opacity == 0.3)  // clamped
    #expect(!settings.pasteImages)
}

@Test func unknownThemesAndBadValuesFallBackToDefaults() throws {
    let settings = try #require(Settings.migrated(fromBotttle: Data(#"{"theme": "Nope", "terminal_font_size": 900}"#.utf8)))
    #expect(settings.theme == Palette.defaultName)
    #expect(settings.fontSize == Settings().fontSize)
}

@Test func settingsFilesWithMissingOrExtraKeysStillLoad() throws {
    let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"theme": "One Dark", "future": 1}"#.utf8))
    #expect(settings.theme == "One Dark")
    #expect(settings.fontSize == Settings().fontSize)
}

@Test func settingsStoreMigratesOnceAndLeavesBotttlesFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("botttle")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    let legacyFile = legacy.appendingPathComponent("settings.json")
    try Data(#"{"theme": "Cursor Dark"}"#.utf8).write(to: legacyFile)

    let store = SettingsStore(paths: Paths(configRoot: root), legacyDirectory: legacy)
    #expect(store.load().theme == "Cursor Dark")
    #expect(FileManager.default.fileExists(atPath: store.file.path))
    #expect(FileManager.default.fileExists(atPath: legacyFile.path))

    var changed = store.load()
    changed.theme = "One Light"
    try store.save(changed)
    #expect(store.load().theme == "One Light")
}

@Test func terminalConfigReflectsSettings() {
    var settings = Settings()
    settings.theme = "Gruvbox Dark"
    settings.lineHeight = 1.2
    settings.ligatures = false
    settings.cursorShape = .underline
    settings.shiftEnterNewline = false
    settings.copyOnSelect = false
    settings.background = "#101010"
    let config = settings.terminalConfig.ghosttyConfig
    #expect(config.contains("background = #101010\n"))
    #expect(config.contains("foreground = #ebdbb2\n"))
    #expect(config.contains("cursor-style = underline\n"))
    #expect(config.contains("font-feature = -calt\n"))
    #expect(config.contains("copy-on-select = false\n"))
    #expect(!config.contains("adjust-cell-height"))
    #expect(!config.contains("shift+enter"))

    settings.lineHeight = 1.4
    #expect(settings.terminalConfig.ghosttyConfig.contains("adjust-cell-height = 16%\n"))
}

@Test func filePositionsResolveToTheFile() {
    let existing: Set<String> = ["/work/src/main.rs", "/work/notes:2024.txt"]
    let exists: (String) -> Bool = { existing.contains($0) }
    #expect(FileLink.resolve("src/main.rs:42:9", relativeTo: "/work", exists: exists) == "/work/src/main.rs")
    #expect(FileLink.resolve("src/main.rs:42", relativeTo: "/work", exists: exists) == "/work/src/main.rs")
    #expect(FileLink.resolve("/work/src/../src/main.rs", relativeTo: "/", exists: exists) == "/work/src/main.rs")
    #expect(FileLink.resolve("notes:2024.txt", relativeTo: "/work", exists: exists) == "/work/notes:2024.txt")
    #expect(FileLink.resolve("missing.rs:1", relativeTo: "/work", exists: exists) == nil)
}

@Test func shellWordsQuoteOnlyWhenNeeded() {
    #expect(ShellWords.quote("/tmp/orbit-images/pasted-1.png") == "/tmp/orbit-images/pasted-1.png")
    #expect(ShellWords.quote("/Users/me/My Shots/a.png") == "'/Users/me/My Shots/a.png'")
    #expect(ShellWords.quote("it's") == "'it'\\''s'")
    #expect(ShellWords.quote("") == "''")
}

@Test func choosingALightThemeDropsAnUnreadableDarkOverride() {
    var settings = Settings()
    settings.background = "#000000"
    settings.choose(theme: "Cursor Dark")
    #expect(settings.background == "#000000")
    settings.choose(theme: "Gruvbox Light")
    #expect(settings.theme == "Gruvbox Light")
    #expect(settings.background == nil)
    settings.choose(theme: "No Such Theme")
    #expect(settings.theme == "Gruvbox Light")
}

@Test func contrastMatchesWCAG() {
    #expect(abs(Contrast.ratio(0x000000, 0xffffff) - 21) < 0.01)
    #expect(abs(Contrast.ratio(0x777777, 0x777777) - 1) < 0.01)
}

@Test func tabPlacementIsSavedAndSidebarWidthKeptSane() throws {
    var settings = Settings()
    #expect(settings.tabPlacement == .top)
    settings.tabPlacement = .right
    settings.sidebarWidth = 9000
    let decoded = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
    #expect(decoded.tabPlacement == .right)
    #expect(decoded.sidebarWidth == Settings.sidebarWidths.upperBound)
    let unknown = try JSONDecoder().decode(Settings.self, from: Data(#"{"tabPlacement":"bottom"}"#.utf8))
    #expect(unknown.tabPlacement == .top)
}

@Test func panesAreNotDimmedAndTextIsThickerByDefault() throws {
    let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"version":1,"theme":"Orbit Light"}"#.utf8))
    #expect(settings.dimInactivePanes == false)
    #expect(settings.thickerText == true)
    #expect(settings.terminalConfig.ghosttyConfig.contains("font-thicken = true\nfont-thicken-strength = 160\n"))

    var thin = settings
    thin.thickerText = false
    thin.dimInactivePanes = true
    #expect(!thin.terminalConfig.ghosttyConfig.contains("font-thicken"))
    let saved = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(thin))
    #expect(saved.dimInactivePanes && !saved.thickerText)
}

@Test func blurStrengthSetsTheBlurRadius() throws {
    var settings = Settings()
    #expect(settings.terminalConfig.ghosttyConfig.contains("background-blur = false\n"))
    settings.blur = true
    #expect(settings.blurStrength == 50)
    #expect(settings.terminalConfig.ghosttyConfig.contains("background-blur = 50\n"))
    settings.blurStrength = 85
    #expect(settings.terminalConfig.ghosttyConfig.contains("background-blur = 85\n"))
    // Out of range in the file is brought back in.
    let loaded = try JSONDecoder().decode(Settings.self, from: Data(#"{"blur":true,"blurStrength":900}"#.utf8))
    #expect(loaded.blurStrength == 100)
}
