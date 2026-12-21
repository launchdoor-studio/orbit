import Foundation
import Testing
@testable import OrbitCore

@Test func configRootFollowsXDG() {
    let home = URL(fileURLWithPath: "/Users/someone")
    #expect(Paths.configRoot(environment: ["XDG_CONFIG_HOME": "/tmp/xdg"], home: home).path == "/tmp/xdg")
    #expect(Paths.configRoot(environment: [:], home: home).path == "/Users/someone/.config")
    #expect(Paths.configRoot(environment: ["XDG_CONFIG_HOME": ""], home: home).path == "/Users/someone/.config")
}

@Test func orbitAndBotttleFoldersSitSideBySide() {
    let root = URL(fileURLWithPath: "/Users/someone/.config")
    #expect(Paths(configRoot: root).settingsFile.path == "/Users/someone/.config/orbit/settings.json")
    #expect(Paths.legacyConfigDirectory(configRoot: root).path == "/Users/someone/.config/botttle")
}

@Test func terminalConfigWritesGhosttySyntax() {
    let config = TerminalConfig().ghosttyConfig
    #expect(config.contains("background = #0e0e0f\n"))
    #expect(config.contains("palette = 0=#15181e\n"))
    #expect(config.contains("palette = 15=#edf0f6\n"))
    #expect(config.contains("keybind = shift+enter=text:\\x1b\\r\n"))
    #expect(!config.contains("font-family"))
}

@Test func terminalConfigRunsItsCommandDirectly() {
    var config = TerminalConfig()
    config.command = ["/Applications/My Apps/Orbit.app/Contents/MacOS/Orbit", "attach"]
    #expect(config.ghosttyConfig.contains(
        "command = direct:\"/Applications/My Apps/Orbit.app/Contents/MacOS/Orbit\" attach\n"))
}
