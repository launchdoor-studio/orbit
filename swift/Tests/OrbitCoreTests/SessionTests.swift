import Foundation
import Testing
@testable import OrbitCore

@Test func everyMessageSurvivesARoundTrip() throws {
    let messages: [SessionMessage] = [
        .hello(version: 1),
        .attach(AttachRequest(id: "a1", workingDirectory: "/tmp", size: .init(columns: 120, rows: 40),
                              environment: ["TERM": "xterm-ghostty"])),
        .input(Data([0x1b, 0x5b, 0x41])),
        .resize(.init(columns: 80, rows: 24)),
        .terminate(ids: ["a1", "b2"]),
        .list,
        .welcome(version: 1),
        .attached(AttachReply(created: true)),
        .output(Data("héllo\r\n".utf8)),
        .replayDone,
        .exited(code: -1),
        .sessions([SessionInfo(id: "a1", pid: 42, attached: false)]),
        .ok,
        .error("nope"),
    ]
    var reader = FrameReader()
    for message in messages { reader.append(message.encoded()) }
    for message in messages { #expect(try reader.next() == message) }
    #expect(try reader.next() == nil)
}

@Test func framesArriveInPieces() throws {
    let frame = SessionMessage.output(Data(repeating: 7, count: 1000)).encoded()
    var reader = FrameReader()
    for byte in frame.dropLast() {
        reader.append(Data([byte]))
        #expect(try reader.next() == nil)
    }
    reader.append(Data([frame.last!]))
    #expect(try reader.next() == .output(Data(repeating: 7, count: 1000)))
}

@Test func oversizedAndUnknownFramesAreRejected() {
    var huge = FrameReader()
    huge.append(Data([66, 0x7f, 0xff, 0xff, 0xff]))
    #expect(throws: SessionError.self) { try huge.next() }

    var unknown = FrameReader()
    unknown.append(Data([200, 0, 0, 0, 0]))
    #expect(throws: SessionError.self) { try unknown.next() }
}

@Test func replayBufferKeepsTheNewestWholeLines() {
    var buffer = ReplayBuffer(capacity: 100)
    for index in 0..<50 { buffer.append(Data("line \(index)\n".utf8)) }
    let text = String(decoding: buffer.contents, as: UTF8.self)
    #expect(buffer.count <= 100)
    #expect(buffer.truncated)
    #expect(text.hasPrefix("line "))
    #expect(text.hasSuffix("line 49\n"))
}

@Test func replayBufferUnderCapacityKeepsEverything() {
    var buffer = ReplayBuffer(capacity: 100)
    buffer.append(Data("\u{1b}[31mred\u{1b}[0m".utf8))
    #expect(String(decoding: buffer.contents, as: UTF8.self) == "\u{1b}[31mred\u{1b}[0m")
    #expect(!buffer.truncated)
}

@Test func fishGetsShellIntegrationThroughXDGDataDirs() {
    let shell = LoginShell.make(
        shell: "/opt/homebrew/bin/fish", user: "someone",
        environment: ["GHOSTTY_RESOURCES_DIR": "/R", "PWD": "/old", "SHLVL": "3"],
        sessionID: "s1", runtimeDirectory: "/tmp/orbit-501")
    #expect(shell.environment["XDG_DATA_DIRS"] == "/R/shell-integration:/usr/local/share:/usr/share")
    #expect(shell.environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] == "/R/shell-integration")
    #expect(shell.environment["ORBIT_SESSION"] == "s1")
    // Programs such as Codex learn from TERM_PROGRAM that images work.
    #expect(shell.environment["TERM_PROGRAM"] == "ghostty")
    #expect(shell.environment["TERM_PROGRAM_VERSION"] == Identity.ghosttyVersion)
    #expect(shell.environment["ORBIT_CONTROL_SOCKET"] == "/tmp/orbit-501/control.sock")
    #expect(shell.environment["PWD"] == nil)
    #expect(shell.environment["SHLVL"] == nil)
    #expect(shell.path == "/usr/bin/login")
    #expect(shell.arguments.last == "exec -l '/opt/homebrew/bin/fish'")
}

@Test func zshKeepsItsOwnZDOTDIR() {
    let shell = LoginShell.make(
        shell: "/bin/zsh", user: "someone",
        environment: ["GHOSTTY_RESOURCES_DIR": "/R", "ZDOTDIR": "/home/z"],
        sessionID: "s1", runtimeDirectory: nil)
    #expect(shell.environment["ZDOTDIR"] == "/R/shell-integration/zsh")
    #expect(shell.environment["GHOSTTY_ZSH_ZDOTDIR"] == "/home/z")
}

@Test func shellPathsAreQuotedForBash() {
    #expect(LoginShell.quote("/odd path/it's") == "'/odd path/it'\\''s'")
}

@Test func workspaceSavesAndFallsBackToItsBackup() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkspaceStore(file: directory.appendingPathComponent("workspace.json"))
    #expect(store.load() == nil)

    let first = Workspace(windows: [WindowLayout(
        frame: Frame(x: 1, y: 2, width: 800, height: 600),
        tabs: [TabLayout(session: "a", workingDirectory: "/tmp", title: "~")], selectedTab: 0)])
    try store.save(first)
    #expect(store.load() == first)

    var second = first
    second.windows[0].tabs.append(TabLayout(session: "b", workingDirectory: nil, title: nil))
    try store.save(second)
    #expect(store.load()?.sessionIDs == ["a", "b"])

    // A damaged file falls back to the previous good one.
    try Data("{".utf8).write(to: store.file)
    #expect(store.load() == first)
}

@Test func sessionIDsAreRandomHex() {
    let id = WorkspaceStore.newSessionID()
    #expect(id.count == 32)
    #expect(id.allSatisfy { $0.isHexDigit })
    #expect(id != WorkspaceStore.newSessionID())
}

@Test func shellsInFrontMeanNothingIsRunning() throws {
    #expect(ForegroundProgram.isShell("-fish"))
    #expect(ForegroundProgram.isShell("/bin/zsh"))
    #expect(!ForegroundProgram.isShell("vim"))
    var reader = FrameReader()
    reader.append(SessionMessage.foreground(ids: ["a", "b"]).encoded())
    reader.append(SessionMessage.running(["a": "npm"]).encoded())
    #expect(try reader.next() == .foreground(ids: ["a", "b"]))
    #expect(try reader.next() == .running(["a": "npm"]))
}
