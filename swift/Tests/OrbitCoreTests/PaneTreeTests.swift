import Foundation
import Testing
@testable import OrbitCore

private func pane(_ id: String) -> PaneTree.Pane { .init(session: id) }
private let window = Frame(x: 0, y: 0, width: 1000, height: 600)

/// a | b, with b split into b over c.
private let tree = PaneTree.pane(pane("a"))
    .splitting("a", axis: .row, with: pane("b"))
    .splitting("b", axis: .column, with: pane("c"))

@Test func splitsNestAndKeepOrder() {
    #expect(tree.sessions == ["a", "b", "c"])
    let frames = tree.frames(in: window)
    #expect(frames["a"] == Frame(x: 0, y: 0, width: 500, height: 600))
    #expect(frames["b"] == Frame(x: 500, y: 0, width: 500, height: 300))
    #expect(frames["c"] == Frame(x: 500, y: 300, width: 500, height: 300))
}

@Test func gapsSitBetweenPanes() {
    let frames = tree.frames(in: window, gap: 1)
    #expect(frames["a"]!.width + 1 + frames["b"]!.width == 1000)
    #expect(frames["b"]!.x == frames["a"]!.width + 1)
    let dividers = tree.dividers(in: window, gap: 1)
    #expect(dividers.count == 2)
    #expect(dividers[0].axis == .row && dividers[0].path == [])
    #expect(dividers[1].axis == .column && dividers[1].path == [true])
}

@Test func closingAPaneGivesItsSpaceToItsSibling() {
    #expect(tree.removing("c") == PaneTree.pane(pane("a")).splitting("a", axis: .row, with: pane("b")))
    #expect(tree.removing("a")?.sessions == ["b", "c"])
    #expect(PaneTree.pane(pane("a")).removing("a") == nil)
    #expect(tree.removing("nope") == tree)
}

@Test func arrowsFindTheNeighbouringPane() {
    #expect(tree.neighbor(of: "a", toward: .right, in: window) == "b")  // nearest, then most overlap: a tie, top wins
    #expect(tree.neighbor(of: "c", toward: .left, in: window) == "a")
    #expect(tree.neighbor(of: "b", toward: .down, in: window) == "c")
    #expect(tree.neighbor(of: "c", toward: .up, in: window) == "b")
    #expect(tree.neighbor(of: "a", toward: .left, in: window) == nil)
    #expect(tree.neighbor(of: "b", toward: .up, in: window) == nil)
}

@Test func dividersMoveFromTheKeyboardAndByDrag() {
    // c's nearest row split is the root: right grows a.
    let wider = tree.movingDivider(near: "c", toward: .right, by: 100, in: window)
    #expect(wider.frames(in: window)["a"]!.width == 600)
    // b's column split: down grows b.
    let taller = tree.movingDivider(near: "b", toward: .down, by: 60, in: window)
    #expect(taller.frames(in: window)["b"]!.height == 360)
    // a has no column split around it.
    #expect(tree.movingDivider(near: "a", toward: .down, by: 60, in: window) == tree)
    // Never past 10%.
    let squeezed = tree.withRatio(0.01, at: [])
    #expect(squeezed.frames(in: window)["a"]!.width == 100)
    #expect(squeezed.equalized == tree)
}

@Test func panesAreSavedAndOldLayoutsStillLoad() throws {
    let named = tree.updating("b") { $0.workingDirectory = "/tmp"; $0.title = "logs" }
    let layout = TabLayout(session: "b", workingDirectory: "/tmp", title: "logs", panes: named)
    let decoded = try JSONDecoder().decode(TabLayout.self, from: JSONEncoder().encode(layout))
    #expect(decoded == layout)
    #expect(decoded.tree.pane("b")?.title == "logs")
    let old = try JSONDecoder().decode(TabLayout.self, from: Data(#"{"session":"x","workingDirectory":"/u"}"#.utf8))
    #expect(old.tree == .pane(.init(session: "x", workingDirectory: "/u")))
    #expect(Workspace(windows: [WindowLayout(frame: Frame(x: 0, y: 0, width: 1, height: 1), tabs: [layout], selectedTab: 0)])
        .sessionIDs == ["a", "b", "c"])
}

@Test func panesKnowWhichSideOfTheirSplitTheyAreOn() {
    #expect(tree.side(of: "a")! == (.row, false))
    #expect(tree.side(of: "b")! == (.column, false))
    #expect(tree.side(of: "c")! == (.column, true))
    #expect(PaneTree.pane(pane("a")).side(of: "a") == nil)
}
