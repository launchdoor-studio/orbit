import Foundation
import Testing
@testable import OrbitCore

@Test func tabNameIsSavedAndRestored() throws {
    let tab = TabLayout(session: "a", workingDirectory: "/tmp", title: "zsh", name: "server")
    let workspace = Workspace(windows: [WindowLayout(frame: Frame(x: 0, y: 0, width: 800, height: 600),
                                                     tabs: [tab], selectedTab: 0)])
    let decoded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    #expect(decoded.windows[0].tabs[0].name == "server")
    #expect(decoded.windows[0].tabs[0].title == "zsh")
}

@Test func workspaceSavedBeforeTabNamesStillLoads() throws {
    let json = #"{"version":1,"windows":[{"frame":{"x":0,"y":0,"width":800,"height":600},"selectedTab":0,"tabs":[{"session":"a","title":"zsh"}]}]}"#
    let decoded = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
    #expect(decoded.windows[0].tabs[0].name == nil)
    #expect(decoded.windows[0].tabs[0].title == "zsh")
}
