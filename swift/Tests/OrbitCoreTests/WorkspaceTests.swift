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

@Test func foldersAreSavedAndRestored() throws {
    let folders = [FolderLayout(id: "f1", name: "apps"), FolderLayout(id: "f2", name: "content")]
    let tabs = [TabLayout(session: "a", workingDirectory: nil, title: nil, folder: "f1"),
                TabLayout(session: "b", workingDirectory: nil, title: nil, folder: "f2")]
    let workspace = Workspace(windows: [WindowLayout(frame: Frame(x: 0, y: 0, width: 800, height: 600),
                                                     tabs: tabs, selectedTab: 1, folders: folders)])
    let decoded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    let resolved = decoded.windows[0].resolved
    #expect(resolved.folders == folders)
    #expect(resolved.tabs.map(\.folder) == ["f1", "f2"])
}

@Test func workspaceSavedBeforeFoldersPutsEveryTabInOne() throws {
    let json = #"{"version":1,"windows":[{"frame":{"x":0,"y":0,"width":800,"height":600},"selectedTab":0,"tabs":[{"session":"a"},{"session":"b"}]}]}"#
    let window = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8)).windows[0]
    let resolved = window.resolved
    #expect(resolved.folders.count == 1)
    #expect(resolved.folders[0].name == FolderLayout.defaultName)
    #expect(resolved.tabs.allSatisfy { $0.folder == resolved.folders[0].id })
}

@Test func emptyFoldersAreDroppedAndStrayTabsGoInTheFirst() {
    let window = WindowLayout(frame: Frame(x: 0, y: 0, width: 1, height: 1),
                              tabs: [TabLayout(session: "a", workingDirectory: nil, title: nil, folder: "gone"),
                                     TabLayout(session: "b", workingDirectory: nil, title: nil, folder: "f2")],
                              selectedTab: 0,
                              folders: [FolderLayout(id: "f1", name: "apps"), FolderLayout(id: "f2", name: "web"),
                                        FolderLayout(id: "f3", name: "empty")])
    let resolved = window.resolved
    #expect(resolved.folders.map(\.name) == ["apps", "web"])
    #expect(resolved.tabs.map(\.folder) == ["f1", "f2"])
}

@Test func newFolderNamesDontRepeat() {
    #expect(FolderLayout.freshName(among: ["Default"]) == "Folder 2")
    #expect(FolderLayout.freshName(among: ["Default", "Folder 2"]) == "Folder 3")
}
