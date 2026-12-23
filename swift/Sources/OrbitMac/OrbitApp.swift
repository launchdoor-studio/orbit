import AppKit
import OrbitCore

/// The app: menus, the About panel, and its windows.
///
/// Each window draws its own tabs (on top, or down either side), and each
/// tab is a terminal whose shell lives in the session service. Quitting only detaches the
/// terminals; the layout is saved and comes back on the next launch.
@MainActor
public final class OrbitApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let store = WorkspaceStore()
    /// Set while quitting, so closing windows doesn't end their sessions.
    private var terminating = false
    private var pendingSave: DispatchWorkItem?

    public static func run() {
        let app = NSApplication.shared
        let delegate = OrbitApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppIcon.applyIfUnbundled()
        NSApp.mainMenu = makeMainMenu()
        applyLook(AppSettings.shared.current)
        AppSettings.shared.observe { [weak self] settings in self?.applyLook(settings) }
        if !restoreWorkspace() { newWindow(nil) }
        NSApp.activate()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { newWindow(nil) }
        return true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        saveWorkspace()
        terminating = true
        controllers.forEach { $0.isTerminating = true }
        // What you closed just now ends now, not in a few seconds.
        Self.endSessions(closed.flatMap(\.sessions), wait: true)
        closed.removeAll()
        return .terminateNow
    }

    // MARK: Reopening what you closed

    /// Something closed in the last few seconds: its sessions still run in
    /// the service, so ⌘Z can bring it back with its scrollback.
    private struct Closed {
        let id = UUID()
        let what: String
        let sessions: [String]
        let reopen: () -> Void
    }
    private var closed: [Closed] = []
    private static let reopenWindow: TimeInterval = 5

    private func remember(_ what: String, sessions: [String], reopen: @escaping () -> Void) {
        let item = Closed(what: what, sessions: sessions, reopen: reopen)
        closed.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reopenWindow) { [weak self] in
            guard let self, let index = closed.firstIndex(where: { $0.id == item.id }) else { return }
            closed.remove(at: index)
            Self.endSessions(item.sessions)
        }
    }

    /// The text being typed into, if a text field has focus (the find bar,
    /// Settings): there ⌘Z undoes typing, not a close.
    private var editingText: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    @objc func reopenClosed(_ sender: Any?) {
        if let undo = editingText?.undoManager {
            if undo.canUndo { undo.undo() }
            return
        }
        guard let item = closed.popLast() else { return }
        item.reopen()
        scheduleSave()
    }

    // MARK: Windows and tabs

    private var controllers: [TerminalWindowController] = []

    private var current: TerminalWindowController? {
        controllers.first { $0.window === NSApp.keyWindow } ?? controllers.first { $0.window?.isMainWindow == true }
            ?? controllers.first
    }

    @objc func newTab(_ sender: Any?) {
        guard let current else { return newWindow(sender) }
        current.newTab()
    }

    @objc func newWindow(_ sender: Any?) {
        let tab = TabLayout(session: WorkspaceStore.newSessionID(),
                            workingDirectory: current?.selectedTerminal?.workingDirectory, title: nil)
        guard let controller = makeWindow(frame: nil, tabs: [tab], selected: 0) else { return }
        // Each new window steps out from the last instead of landing on top of it.
        if let last = controllers.last(where: { $0 !== controller && $0.window?.isVisible == true })?.window,
           let window = controller.window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        } else {
            controller.window?.center()
        }
        controller.showWindow(nil)
    }

    @discardableResult
    private func makeWindow(frame: NSRect?, tabs: [TabLayout], selected: Int,
                            folders: [FolderLayout]? = nil) -> TerminalWindowController? {
        guard TerminalEngine.shared != nil else {
            // The engine failed to start; show the logo rather than nothing.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 580),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.contentView = TerminalPlaceholderView()
            window.isReleasedWhenClosed = false
            window.center()
            window.makeKeyAndOrderFront(nil)
            return nil
        }
        let controller = TerminalWindowController(frame: frame)
        controller.onChange = { [weak self] in self?.scheduleSave() }
        controller.onTabClosed = { [weak self, weak controller] layout, index in
            self?.remember("Tab", sessions: layout.tree.sessions) {
                if let controller, controller.isOpen {
                    controller.reopenTab(layout, at: index)
                } else {
                    self?.makeWindow(frame: nil, tabs: [layout], selected: 0)?.showWindow(nil)
                }
            }
        }
        controller.onFolderClosed = { [weak self, weak controller] folder, layouts in
            self?.remember("Folder", sessions: layouts.flatMap(\.tree.sessions)) {
                if let controller, controller.isOpen {
                    controller.reopenFolder(folder, tabs: layouts)
                } else {
                    self?.makeWindow(frame: nil, tabs: layouts, selected: 0, folders: [folder])?.showWindow(nil)
                }
            }
        }
        controller.onPaneClosed = { [weak self, weak controller] tabID, before, session in
            self?.remember("Pane", sessions: [session]) {
                if controller?.reopenPane(session, in: tabID, as: before) == true { return }
                let pane = before.pane(session)
                let layout = TabLayout(session: session, workingDirectory: pane?.workingDirectory, title: pane?.title)
                self?.makeWindow(frame: nil, tabs: [layout], selected: 0)?.showWindow(nil)
            }
        }
        controller.onWindowClosed = { [weak self] layout, sessions in
            self?.remember("Window", sessions: sessions) {
                let frame = layout.frame
                self?.makeWindow(frame: NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                                 tabs: layout.tabs, selected: layout.selectedTab, folders: layout.folders)?.showWindow(nil)
            }
        }
        controller.onClose = { [weak self] closed in
            self?.controllers.removeAll { $0 === closed }
            self?.scheduleSave()
        }
        // A layout saved before folders puts its tabs in one.
        let resolved = WindowLayout(frame: Frame(x: 0, y: 0, width: 0, height: 0), tabs: tabs,
                                    selectedTab: selected, folders: folders).resolved
        controller.setFolders(resolved.folders)
        for tab in resolved.tabs { controller.addTab(tab, select: false, at: controller.tabs.count) }
        guard !controller.tabs.isEmpty else { return nil }
        controller.selectSavedTab(at: selected)
        controllers.append(controller)
        return controller
    }

    /// ⌘W, as in iTerm2: the focused pane, then the tab, then the window.
    @objc func closePane(_ sender: Any?) {
        if let current { current.closeFocusedPane() } else { NSApp.keyWindow?.performClose(sender) }
    }

    @objc func closeTab(_ sender: Any?) {
        guard let current, let id = current.strip.selected else { return }
        current.closeTab(id)
    }

    // MARK: Panes

    @objc func splitSideBySide(_ sender: Any?) { current?.split(.row) }
    @objc func splitStacked(_ sender: Any?) { current?.split(.column) }
    @objc func selectPaneInDirection(_ sender: NSMenuItem) {
        guard let direction = Self.direction(sender.tag) else { return }
        current?.selectedTab?.focusPane(toward: direction)
    }
    @objc func nextPane(_ sender: Any?) { current?.selectedTab?.focusPane(offset: 1) }
    @objc func previousPane(_ sender: Any?) { current?.selectedTab?.focusPane(offset: -1) }
    @objc func toggleZoom(_ sender: Any?) { current?.selectedTab?.toggleZoom() }
    @objc func moveDivider(_ sender: NSMenuItem) {
        guard let direction = Self.direction(sender.tag) else { return }
        current?.selectedTab?.moveDivider(toward: direction)
    }
    @objc func equalizePanes(_ sender: Any?) { current?.selectedTab?.equalize() }

    private static func direction(_ tag: Int) -> PaneTree.Direction? {
        [PaneTree.Direction.left, .right, .up, .down].indices.contains(tag)
            ? [PaneTree.Direction.left, .right, .up, .down][tag] : nil
    }

    @objc func closeWindow(_ sender: Any?) {
        NSApp.keyWindow?.performClose(sender)
    }

    @objc func nextTab(_ sender: Any?) { current?.selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { current?.selectTab(offset: -1) }
    @objc func selectNumberedTab(_ sender: NSMenuItem) {
        guard let current else { return }
        // ⌘9 is always the last tab, as in browsers and iTerm2.
        current.selectTab(at: sender.tag == 9 ? current.strip.visibleItems.count - 1 : sender.tag - 1)
    }

    @objc func renameTab(_ sender: Any?) { current?.beginRenaming() }

    // MARK: Folders

    @objc func showFolders(_ sender: Any?) { current?.showFolders() }
    @objc func newFolder(_ sender: Any?) {
        guard let current else { return newWindow(sender) }
        current.newFolder()
    }
    @objc func nextFolder(_ sender: Any?) { current?.selectFolder(offset: 1) }
    @objc func previousFolder(_ sender: Any?) { current?.selectFolder(offset: -1) }
    @objc func renameFolder(_ sender: Any?) { current?.beginRenamingFolder() }
    @objc func closeFolder(_ sender: Any?) { current?.requestCloseFolder() }

    // MARK: Command palette

    @objc func showCommandPalette(_ sender: Any?) {
        guard let window = current?.window ?? NSApp.mainWindow else { return }
        CommandPalette.shared.toggle(over: window, items: paletteItems(), palette: AppSettings.shared.current.palette)
    }

    /// Everything the palette lists: the commands, then every setting.
    private func paletteItems() -> [PaletteItem] {
        let settings = AppSettings.shared.current
        let split = current?.selectedTab?.isSplit ?? false
        let manyTabs = (current?.strip.visibleItems.count ?? 0) > 1
        let folders = current?.strip.folders ?? []
        let currentFolder = current?.strip.currentFolder
        let selectedTabID = current?.strip.selected
        /// Sends an action down the responder chain, to the focused terminal.
        func send(_ action: Selector) -> () -> Void { { NSApp.sendAction(action, to: nil, from: nil) } }
        func command(_ category: String, _ title: String, _ shortcut: String?, keywords: String = "",
                     _ run: @escaping () -> Void) -> PaletteItem {
            PaletteItem(id: "\(category).\(title)", category: category, title: title, shortcut: shortcut,
                        keywords: keywords, action: .run(run))
        }
        func toggle(_ title: String, _ key: WritableKeyPath<OrbitCore.Settings, Bool>, keywords: String = "",
                    enabled: Bool = true) -> PaletteItem? {
            guard enabled else { return nil }
            return PaletteItem(id: "setting.\(title)", category: "Setting", title: title,
                               detail: settings[keyPath: key] ? "On" : "Off", keywords: keywords + " toggle",
                               action: .run { AppSettings.shared.update { $0[keyPath: key].toggle() } })
        }
        func choice<Value: Equatable>(_ title: String, _ key: WritableKeyPath<OrbitCore.Settings, Value>,
                                      _ values: [(String, Value)], keywords: String = "", preview: Bool = true) -> PaletteItem {
            let current = settings[keyPath: key]
            return PaletteItem(id: "setting.\(title)", category: "Setting", title: title,
                               detail: values.first { $0.1 == current }?.0, keywords: keywords,
                               action: .choose(preview: preview) {
                                   values.map { name, value in
                                       PaletteOption(title: name, isCurrent: value == current,
                                                     apply: { AppSettings.shared.update { $0[keyPath: key] = value } })
                                   }
                               })
        }

        let items: [PaletteItem?] = [
            command("Tab", "New Tab", "⌘T") { [weak self] in self?.newTab(nil) },
            command("Window", "New Window", "⌘N") { [weak self] in self?.newWindow(nil) },
            command("Tab", "Rename Tab…", "⇧⌘I", keywords: "title name") { [weak self] in self?.renameTab(nil) },
            manyTabs ? command("Tab", "Show Next Tab", "⇧⌘]") { [weak self] in self?.nextTab(nil) } : nil,
            manyTabs ? command("Tab", "Show Previous Tab", "⇧⌘[") { [weak self] in self?.previousTab(nil) } : nil,
            command("Tab", "Close Tab", nil) { [weak self] in self?.closeTab(nil) },
            closed.isEmpty ? nil : command("Tab", "Undo Close \(closed.last?.what ?? "")", "⌘Z", keywords: "reopen") {
                [weak self] in self?.reopenClosed(nil)
            },
            command("Folder", "Show Folders…", "⇧⌘O", keywords: "projects groups sessions switch") {
                [weak self] in self?.showFolders(nil)
            },
            command("Folder", "New Folder", "⇧⌘N", keywords: "project group session") { [weak self] in self?.newFolder(nil) },
            folders.count > 1
                ? PaletteItem(id: "folder.switch", category: "Folder", title: "Switch to Folder",
                              detail: folders.first { $0.id == currentFolder }?.name,
                              keywords: "go open project group session",
                              action: .choose(preview: false) { [weak self] in
                                  folders.map { folder in
                                      PaletteOption(title: folder.name, isCurrent: folder.id == currentFolder,
                                                    apply: { self?.current?.selectFolder(folder.id) })
                                  }
                              })
                : nil,
            folders.count > 1 ? command("Folder", "Next Folder", "⌃⌘]") { [weak self] in self?.nextFolder(nil) } : nil,
            folders.count > 1 ? command("Folder", "Previous Folder", "⌃⌘[") { [weak self] in self?.previousFolder(nil) } : nil,
            command("Folder", "Rename Folder…", nil, keywords: "name title") { [weak self] in self?.renameFolder(nil) },
            selectedTabID.map { tab in
                PaletteItem(id: "folder.move", category: "Tab", title: "Move Tab to Folder",
                            keywords: "folder project group",
                            action: .choose(preview: false) { [weak self] in
                                folders.filter { $0.id != currentFolder }.map { folder in
                                    PaletteOption(title: folder.name, isCurrent: false,
                                                  apply: { self?.current?.moveTab(tab, toFolder: folder.id) })
                                } + [PaletteOption(title: "New Folder", isCurrent: false,
                                                   apply: { self?.current?.newFolder(moving: tab) })]
                            })
            },
            command("Folder", "Close Folder", nil, keywords: "project group") { [weak self] in self?.closeFolder(nil) },
            command("Pane", "Split Side by Side", "⌘D", keywords: "vertical") { [weak self] in self?.splitSideBySide(nil) },
            command("Pane", "Split Top and Bottom", "⇧⌘D", keywords: "horizontal") { [weak self] in self?.splitStacked(nil) },
            split ? command("Pane", "Next Pane", "⌘]") { [weak self] in self?.nextPane(nil) } : nil,
            split ? command("Pane", "Previous Pane", "⌘[") { [weak self] in self?.previousPane(nil) } : nil,
            split ? command("Pane", "Maximize Pane", "⇧⌘↩", keywords: "zoom") { [weak self] in self?.toggleZoom(nil) } : nil,
            split ? command("Pane", "Make Panes Equal", "⌃⌘=") { [weak self] in self?.equalizePanes(nil) } : nil,
            command("Pane", "Close Pane", "⌘W") { [weak self] in self?.closePane(nil) },
            command("Terminal", "Find…", "⌘F", keywords: "search", send(#selector(TerminalView.showFind(_:)))),
            command("Terminal", "Clear Buffer", "⌘K", keywords: "scrollback reset", send(#selector(TerminalView.clearBuffer(_:)))),
            command("Terminal", "Make Text Bigger", "⌘+", keywords: "zoom font size", send(#selector(TerminalView.makeTextBigger(_:)))),
            command("Terminal", "Make Text Smaller", "⌘-", keywords: "zoom font size", send(#selector(TerminalView.makeTextSmaller(_:)))),
            command("Terminal", "Actual Size", "⌘0", keywords: "zoom font size reset", send(#selector(TerminalView.makeTextActualSize(_:)))),

            PaletteItem(id: "setting.Theme", category: "Setting", title: "Theme", detail: settings.theme,
                        keywords: "colors colours dark light appearance",
                        action: .choose(preview: true) {
                            Palette.all.map { palette in
                                PaletteOption(title: palette.name, detail: palette.appearance == .dark ? "Dark" : "Light",
                                              isCurrent: palette.name == settings.theme,
                                              apply: { AppSettings.shared.update { $0.choose(theme: palette.name) } })
                            }
                        }),
            // Today's opacity is listed too, in its place, if it isn't a preset.
            choice("Opacity", \.opacity, Set(OrbitCore.Settings.opacityPresets + [settings.opacity]).sorted(by: >)
                       .map { ("\(Int(($0 * 100).rounded()))%", $0) },
                   keywords: "transparency transparent see-through window"),
            toggle("Blur Behind the Window", \.blur, keywords: "transparency", enabled: settings.opacity < 1),
            settings.opacity < 1 && settings.blur
                ? choice("Blur Strength", \.blurStrength,
                         Set([10.0, 20, 30, 40, 50, 60, 70, 80, 100] + [settings.blurStrength]).sorted()
                             .map { ("\(Int($0.rounded()))", $0) },
                         keywords: "frosted glass radius transparency")
                : nil,
            settings.background == nil ? nil :
                PaletteItem(id: "setting.background", category: "Setting", title: "Use the Theme's Background",
                            detail: settings.background, keywords: "custom colour color",
                            action: .run { AppSettings.shared.update { $0.background = nil } }),
            PaletteItem(id: "setting.Font", category: "Setting", title: "Font", detail: settings.fontFamily ?? "JetBrains Mono",
                        keywords: "family typeface",
                        action: .choose(preview: true) {
                            ([nil] + Fonts.monospacedFamilies().map(Optional.some)).map { family in
                                PaletteOption(title: family ?? Fonts.builtIn, isCurrent: family == settings.fontFamily,
                                              apply: { AppSettings.shared.update { $0.fontFamily = family } })
                            }
                        }),
            choice("Font Size", \.fontSize, (9...28).map { ("\($0) pt", Double($0)) }, keywords: "text"),
            choice("Line Height", \.lineHeight, stride(from: 1.0, through: 2.0, by: 0.1).map { (String(format: "%.1f", $0), ($0 * 10).rounded() / 10) },
                   keywords: "spacing row"),
            toggle("Thicker Text", \.thickerText, keywords: "font bold weight strokes"),
            toggle("Ligatures", \.ligatures, keywords: "font"),
            choice("Cursor Shape", \.cursorShape, [("Block", .block), ("Bar", .bar), ("Underline", .underline)]),
            choice("Tab Position", \.tabPlacement, [("Top", .top), ("Left", .left), ("Right", .right)],
                   keywords: "tabs sidebar placement", preview: false),
            toggle(settings.sidebarCollapsed ? "Show Tab List" : "Hide Tab List", \.sidebarCollapsed,
                   keywords: "sidebar tabs", enabled: settings.tabPlacement != .top),
            toggle("Dim Panes Without Focus", \.dimInactivePanes, keywords: "inactive split fade"),
            toggle("Copy on Select", \.copyOnSelect, keywords: "clipboard selection"),
            toggle("Paste Images as File Paths", \.pasteImages, keywords: "clipboard screenshot"),
            toggle("Shift-Return Types a Newline", \.shiftEnterNewline, keywords: "enter"),
            toggle("Ask Before Closing Something Running", \.confirmClosingRunning, keywords: "confirm"),
            toggle("Ask Before Ending All Sessions", \.confirmEndingAll, keywords: "confirm quit"),
            command("Setting", "Open Settings…", "⌘,", keywords: "preferences") { [weak self] in self?.showSettings(nil) },
        ]
        return items.compactMap { $0 }
    }

    @objc func placeTabs(_ sender: NSMenuItem) {
        guard let placement = sender.representedObject as? String,
              let value = OrbitCore.Settings.TabPlacement(rawValue: placement) else { return }
        AppSettings.shared.update {
            $0.tabPlacement = value
            $0.sidebarCollapsed = false
        }
    }

    @objc func toggleTabSidebar(_ sender: Any?) {
        AppSettings.shared.update { $0.sidebarCollapsed.toggle() }
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(reopenClosed(_:)):
            if let text = editingText {
                item.title = "Undo"
                return text.undoManager?.canUndo ?? false
            }
            item.title = closed.last.map { "Undo Close \($0.what)" } ?? "Undo Close"
            return !closed.isEmpty
        case #selector(toggleTabSidebar(_:)):
            let settings = AppSettings.shared.current
            item.title = settings.sidebarCollapsed ? "Show Tabs" : "Hide Tabs"
            return settings.tabPlacement != .top
        case #selector(nextTab(_:)), #selector(previousTab(_:)), #selector(selectNumberedTab(_:)):
            return (current?.strip.visibleItems.count ?? 0) > 1
        case #selector(nextFolder(_:)), #selector(previousFolder(_:)):
            return (current?.strip.folders.count ?? 0) > 1
        case #selector(showFolders(_:)), #selector(renameFolder(_:)), #selector(closeFolder(_:)):
            return current != nil
        case #selector(selectPaneInDirection(_:)), #selector(nextPane(_:)), #selector(previousPane(_:)),
             #selector(moveDivider(_:)), #selector(equalizePanes(_:)):
            return current?.selectedTab?.isSplit ?? false
        case #selector(toggleZoom(_:)):
            item.state = current?.selectedTab?.zoomed == true ? .on : .off
            return current?.selectedTab?.isSplit ?? false
        default:
            return true
        }
    }

    @objc func quitAndEndAllSessions(_ sender: Any?) {
        let ids = controllers.flatMap(\.sessions)
        CloseGuard.confirmEndingAll(ids) { [weak self] in
            guard let self else { return }
            saveWorkspace()
            terminating = true
            controllers.forEach { $0.isTerminating = true }
            Self.endSessions(ids + closed.flatMap(\.sessions), wait: true)
            closed.removeAll()
            NSApp.terminate(sender)
        }
    }

    private static func endSessions(_ ids: [String], wait: Bool = false) {
        guard !ids.isEmpty, let executable = Bundle.main.executablePath else { return }
        let work: @Sendable () -> Void = {
            do {
                try SessionClient(executable: executable).terminate(ids)
            } catch {
                NSLog("orbit: could not end sessions: %@", "\(error)")
            }
        }
        if wait { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    // MARK: Look

    /// The theme reaches past the terminal: the tabs, the window ground and
    /// the light or dark title bar.
    private func applyLook(_ settings: OrbitCore.Settings) {
        let palette = settings.palette
        NSApp.appearance = NSAppearance(named: palette.appearanceName)
        for controller in controllers { controller.apply(settings) }
        themeMenu?.items.forEach { $0.state = $0.title == palette.name ? .on : .off }
        placementItems.forEach { $0.state = $0.representedObject as? String == settings.tabPlacement.rawValue ? .on : .off }
    }

    private var themeMenu: NSMenu?
    private var placementItems: [NSMenuItem] = []

    @objc func chooseTheme(_ sender: NSMenuItem) {
        AppSettings.shared.update { $0.choose(theme: sender.title) }
    }

    // MARK: Workspace

    /// Saves soon, once a burst of changes (a drag, a resize) settles.
    private func scheduleSave() {
        guard !terminating else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveWorkspace() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func saveWorkspace() {
        pendingSave?.cancel()
        pendingSave = nil
        do {
            try store.save(Workspace(windows: controllers.map(\.layout).filter { !$0.tabs.isEmpty }))
        } catch {
            NSLog("orbit: could not save the workspace: %@", "\(error)")
        }
    }

    /// Reopens the saved windows and tabs. False if there was nothing to open.
    private func restoreWorkspace() -> Bool {
        guard let workspace = store.load(), !workspace.windows.isEmpty else { return false }
        for layout in workspace.windows {
            let frame = layout.frame
            makeWindow(frame: NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                       tabs: layout.tabs, selected: layout.selectedTab, folders: layout.folders)?.showWindow(nil)
        }
        return !controllers.isEmpty
    }

    @objc func showSettings(_ sender: Any?) {
        PreferencesWindowController.shared.showWindow(sender)
        PreferencesWindowController.shared.window?.makeKeyAndOrderFront(sender)
    }

    @objc func showAbout(_ sender: Any?) {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: Identity.name,
            .applicationVersion: Identity.version,
        ]
        if let icon = AppIcon.image { options[.applicationIcon] = icon }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let name = Identity.name

        let app = NSMenu(title: name)
        app.addItem(withTitle: "About \(name)", action: #selector(showAbout(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.addItem(withTitle: "Quit and End All Sessions…", action: #selector(quitAndEndAllSessions(_:)),
                    keyEquivalent: "")

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "New Tab", action: #selector(newTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: "New Folder", action: #selector(newFolder(_:)), keyEquivalent: "N")
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(closePane(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Close Tab", action: #selector(closeTab(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Close Window", action: #selector(closeWindow(_:)), keyEquivalent: "W")

        let shell = NSMenu(title: "Shell")
        shell.addItem(withTitle: "Split Side by Side", action: #selector(splitSideBySide(_:)), keyEquivalent: "d")
        // Shifted shortcuts are written as the shifted character.
        shell.addItem(withTitle: "Split Top and Bottom", action: #selector(splitStacked(_:)), keyEquivalent: "D")
        shell.addItem(.separator())
        let arrows: [(String, String)] = [("Left", "\u{F702}"), ("Right", "\u{F703}"), ("Above", "\u{F700}"), ("Below", "\u{F701}")]
        for (index, (name, key)) in arrows.enumerated() {
            let item = shell.addItem(withTitle: "Select Pane \(name)", action: #selector(selectPaneInDirection(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = [.command, .option]
            item.tag = index
        }
        shell.addItem(withTitle: "Next Pane", action: #selector(nextPane(_:)), keyEquivalent: "]")
        shell.addItem(withTitle: "Previous Pane", action: #selector(previousPane(_:)), keyEquivalent: "[")
        shell.addItem(.separator())
        let zoom = shell.addItem(withTitle: "Maximize Pane", action: #selector(toggleZoom(_:)), keyEquivalent: "\r")
        zoom.keyEquivalentModifierMask = [.command, .shift]
        let resize = NSMenu(title: "Move Divider")
        let moves: [(String, String)] = [("Left", "\u{F702}"), ("Right", "\u{F703}"), ("Up", "\u{F700}"), ("Down", "\u{F701}")]
        for (index, (name, key)) in moves.enumerated() {
            let item = resize.addItem(withTitle: "Move Divider \(name)", action: #selector(moveDivider(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = [.command, .control]
            item.tag = index
        }
        shell.addItem(withTitle: "Move Divider", action: nil, keyEquivalent: "").submenu = resize
        let equal = shell.addItem(withTitle: "Make Panes Equal", action: #selector(equalizePanes(_:)), keyEquivalent: "=")
        equal.keyEquivalentModifierMask = [.command, .control]

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo Close", action: #selector(reopenClosed(_:)), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        // These go to the focused terminal through the responder chain.
        let find = NSMenu(title: "Find")
        find.addItem(withTitle: "Find…", action: #selector(TerminalView.showFind(_:)), keyEquivalent: "f")
        find.addItem(withTitle: "Find Next", action: #selector(TerminalView.findNextMatch(_:)), keyEquivalent: "g")
        find.addItem(withTitle: "Find Previous", action: #selector(TerminalView.findPreviousMatch(_:)), keyEquivalent: "G")
        find.addItem(withTitle: "Use Selection for Find", action: #selector(TerminalView.findSelection(_:)), keyEquivalent: "e")
        edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "").submenu = find
        edit.addItem(.separator())
        edit.addItem(withTitle: "Clear Buffer", action: #selector(TerminalView.clearBuffer(_:)), keyEquivalent: "k")

        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Command Palette…", action: #selector(showCommandPalette(_:)), keyEquivalent: "P")
        view.addItem(.separator())
        let themes = NSMenu(title: "Theme")
        for palette in Palette.all {
            themes.addItem(withTitle: palette.name, action: #selector(chooseTheme(_:)), keyEquivalent: "")
        }
        themeMenu = themes
        view.addItem(withTitle: "Theme", action: nil, keyEquivalent: "").submenu = themes
        view.addItem(.separator())
        placementItems = OrbitCore.Settings.TabPlacement.allCases.map { placement in
            let item = view.addItem(withTitle: placement.title, action: #selector(placeTabs(_:)), keyEquivalent: "")
            item.representedObject = placement.rawValue
            return item
        }
        let toggle = view.addItem(withTitle: "Hide Tabs", action: #selector(toggleTabSidebar(_:)), keyEquivalent: "s")
        toggle.keyEquivalentModifierMask = [.control, .command]
        view.addItem(.separator())
        view.addItem(withTitle: "Bigger", action: #selector(TerminalView.makeTextBigger(_:)), keyEquivalent: "+")
        // ⌘= as well, since + needs Shift on most keyboards.
        let bigger = view.addItem(withTitle: "Bigger", action: #selector(TerminalView.makeTextBigger(_:)), keyEquivalent: "=")
        bigger.isHidden = true
        bigger.allowsKeyEquivalentWhenHidden = true
        view.addItem(withTitle: "Smaller", action: #selector(TerminalView.makeTextSmaller(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Actual Size", action: #selector(TerminalView.makeTextActualSize(_:)), keyEquivalent: "0")

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Show Next Tab", action: #selector(nextTab(_:)), keyEquivalent: "}")
        window.addItem(withTitle: "Show Previous Tab", action: #selector(previousTab(_:)), keyEquivalent: "{")
        let controlTab = window.addItem(withTitle: "Next Tab", action: #selector(nextTab(_:)), keyEquivalent: "\t")
        controlTab.keyEquivalentModifierMask = [.control]
        controlTab.isAlternate = false
        controlTab.isHidden = true
        controlTab.allowsKeyEquivalentWhenHidden = true
        let controlShiftTab = window.addItem(withTitle: "Previous Tab", action: #selector(previousTab(_:)), keyEquivalent: "\t")
        controlShiftTab.keyEquivalentModifierMask = [.control, .shift]
        controlShiftTab.isHidden = true
        controlShiftTab.allowsKeyEquivalentWhenHidden = true
        window.addItem(withTitle: "Rename Tab…", action: #selector(renameTab(_:)), keyEquivalent: "I")
        window.addItem(.separator())
        window.addItem(withTitle: "Show Folders…", action: #selector(showFolders(_:)), keyEquivalent: "O")
        let nextFolder = window.addItem(withTitle: "Next Folder", action: #selector(nextFolder(_:)), keyEquivalent: "]")
        nextFolder.keyEquivalentModifierMask = [.control, .command]
        let previousFolder = window.addItem(withTitle: "Previous Folder", action: #selector(previousFolder(_:)), keyEquivalent: "[")
        previousFolder.keyEquivalentModifierMask = [.control, .command]
        window.addItem(withTitle: "Rename Folder…", action: #selector(renameFolder(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Close Folder", action: #selector(closeFolder(_:)), keyEquivalent: "")
        window.addItem(.separator())
        for number in 1...9 {
            let item = window.addItem(withTitle: number == 9 ? "Select Last Tab" : "Select Tab \(number)",
                                      action: #selector(selectNumberedTab(_:)), keyEquivalent: "\(number)")
            item.tag = number
        }
        NSApp.windowsMenu = window

        for submenu in [app, file, edit, shell, view, window] {
            main.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        return main
    }
}

/// Stands where the terminal will go: the logo, small, on the window ground.
final class TerminalPlaceholderView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = AppSettings.shared.current.palette.groundColor.cgColor

        let logo = NSImageView(image: AppIcon.logo ?? NSImage())
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(logo)
        NSLayoutConstraint.activate([
            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: 160),
            logo.heightAnchor.constraint(equalToConstant: 160),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
