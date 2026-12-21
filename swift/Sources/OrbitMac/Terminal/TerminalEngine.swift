import AppKit
import GhosttyKit
import OrbitCore

/// orbit's one libghostty app: the terminal engine every `TerminalView` draws
/// with. This file and `TerminalView` are the only places that call
/// libghostty, so its young API stays behind a small interface.
@MainActor
final class TerminalEngine {
    static let shared: TerminalEngine? = TerminalEngine(settings: AppSettings.shared.current)

    let app: ghostty_app_t
    /// Kept alive while libghostty uses it; replaced by `apply`.
    private var config: ghostty_config_t

    private init?(settings: Settings) {
        Self.pointAtResources()
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            NSLog("orbit: ghostty_init failed")
            return nil
        }
        guard let config = Self.makeConfig(settings) else { return nil }

        var runtime = Self.runtimeConfig()
        guard let app = ghostty_app_new(&runtime, config) else {
            ghostty_config_free(config)
            return nil
        }
        self.app = app
        self.config = config
        ghostty_app_set_focus(app, NSApp.isActive)

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TerminalEngine.shared?.setFocus(true) }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TerminalEngine.shared?.setFocus(false) }
        }
        center.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { TerminalEngine.shared?.keyboardChanged() }
        }
    }

    /// The callbacks libghostty calls, from its own threads as well as the
    /// main one. Built outside the main actor so Swift doesn't assume they run
    /// on it: each one hops to the main thread itself where it must.
    nonisolated private static func runtimeConfig() -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in onMain { TerminalEngine.shared?.tick() } },
            action_cb: { _, target, action in TerminalEngine.handle(target: target, action: action) },
            read_clipboard_cb: { userdata, location, state in
                TerminalEngine.readClipboard(userdata, location: location, state: state)
            },
            confirm_read_clipboard_cb: { _, _, _, _ in
                // A program asked to read the clipboard (OSC 52). Not answered
                // until there is a sheet to ask the user with.
            },
            write_clipboard_cb: { _, location, content, count, confirm in
                TerminalEngine.writeClipboard(location: location, content: content, count: count, confirm: confirm)
            },
            close_surface_cb: { userdata, _ in
                guard let userdata else { return }
                let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
                onMain { view.processDidExit() }
            }
        )
    }

    func tick() { ghostty_app_tick(app) }

    /// Applies new settings to every open terminal at once.
    func apply(_ settings: Settings) {
        guard let next = Self.makeConfig(settings) else { return }
        ghostty_app_update_config(app, next)
        let previous = config
        config = next
        ghostty_config_free(previous)
    }

    private static func makeConfig(_ settings: Settings) -> ghostty_config_t? {
        var terminalConfig = settings.terminalConfig
        // Every surface runs the relay to its session; see AttachRelay.
        terminalConfig.command = Bundle.main.executablePath.map { [$0, "attach"] }
        guard let config = ghostty_config_new() else { return nil }
        load(terminalConfig, into: config)
        ghostty_config_finalize(config)
        for index in 0..<ghostty_config_diagnostics_count(config) {
            let diagnostic = ghostty_config_get_diagnostic(config, index)
            NSLog("orbit: terminal config: %@", String(cString: diagnostic.message))
        }
        return config
    }
    func setFocus(_ focused: Bool) { ghostty_app_set_focus(app, focused) }
    func keyboardChanged() { ghostty_app_keyboard_changed(app) }

    /// libghostty finds terminfo and shell integration through
    /// `GHOSTTY_RESOURCES_DIR`. In the bundle they sit in Contents/Resources;
    /// run from the package they sit in swift/Vendor/ghostty-resources.
    private static func pointAtResources() {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("ghostty"))
        }
        var directory = Bundle.main.executableURL?.deletingLastPathComponent()
        while let current = directory, current.path != "/" {
            candidates.append(current.appendingPathComponent("Vendor/ghostty-resources/ghostty"))
            directory = current.deletingLastPathComponent()
        }
        if let found = candidates.first(where: { fileManager.fileExists(atPath: $0.path) }) {
            setenv("GHOSTTY_RESOURCES_DIR", found.path, 1)
        }
    }

    /// Writes orbit's settings where libghostty can read them. The user's own
    /// Ghostty config is deliberately not loaded.
    private static func load(_ terminalConfig: TerminalConfig, into config: ghostty_config_t) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-\(getpid())", isDirectory: true)
        let file = directory.appendingPathComponent("terminal.conf")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try terminalConfig.ghosttyConfig.write(to: file, atomically: true, encoding: .utf8)
            ghostty_config_load_file(config, file.path)
            try? FileManager.default.removeItem(at: directory)
        } catch {
            NSLog("orbit: could not write the terminal config: %@", error.localizedDescription)
        }
    }

    // MARK: Callbacks from libghostty

    nonisolated private static func handle(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let surface = target.target.surface,
              let userdata = ghostty_surface_userdata(surface)
        else { return false }
        let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let title = action.action.set_title.title.map({ String(cString: $0) }) else { return false }
            onMain { view.titleDidChange(title) }
            return true
        case GHOSTTY_ACTION_PWD:
            guard let pwd = action.action.pwd.pwd.map({ String(cString: $0) }) else { return false }
            // OSC 7 sends a file URL; older shells send a bare path.
            let path = URL(string: pwd).flatMap { $0.isFileURL ? $0.path : nil } ?? pwd
            onMain { view.workingDirectoryDidChange(path) }
            return true
        case GHOSTTY_ACTION_OPEN_URL:
            let payload = action.action.open_url
            guard let pointer = payload.url else { return false }
            let target = String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(payload.len)), as: UTF8.self)
            onMain { view.open(target) }
            return true
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            onMain { view.setPointer(shape) }
            return true
        case GHOSTTY_ACTION_START_SEARCH:
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            onMain { view.searchStarted(needle: needle) }
            return true
        case GHOSTTY_ACTION_END_SEARCH:
            onMain { view.searchEnded() }
            return true
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let total = action.action.search_total.total
            onMain { view.searchCounted(total: total >= 0 ? Int(total) : nil) }
            return true
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let selected = action.action.search_selected.selected
            onMain { view.searchSelected(selected >= 0 ? Int(selected) : nil) }
            return true
        case GHOSTTY_ACTION_RING_BELL:
            onMain { NSSound.beep() }
            return true
        default:
            return false
        }
    }

    nonisolated private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?
    ) -> Bool {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let userdata else { return false }
        let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
        let address = state.map { UInt(bitPattern: $0) }
        onMain {
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            view.completeClipboardRequest(text, state: address.flatMap(UnsafeMutableRawPointer.init(bitPattern:)))
        }
        return true
    }

    nonisolated private static func writeClipboard(
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        confirm: Bool
    ) {
        // A write that needs confirming comes from a program (OSC 52); it
        // waits for the same sheet as reads do.
        guard location == GHOSTTY_CLIPBOARD_STANDARD, !confirm, let content else { return }
        let items = UnsafeBufferPointer(start: content, count: count)
        guard let plain = items.first(where: { $0.mime.map { String(cString: $0) } == "text/plain" }),
              let data = plain.data
        else { return }
        let text = String(cString: data)
        onMain {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// Runs `body` on the main thread: now if already there, otherwise soon.
/// libghostty calls back from its own threads as well as from the main one.
nonisolated func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(body)
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }
}
