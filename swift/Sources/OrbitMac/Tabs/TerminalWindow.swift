import AppKit
import GhosttyKit
import OrbitCore
import SwiftUI

/// A window and its tabs. orbit draws its own tabs (AppKit's can't go down
/// a side or be styled), so a window holds every tab's panes and shows the
/// selected tab.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    let strip = TabStrip()
    private let content: WindowContentView
    /// Called when tabs change in a way the saved layout should follow.
    var onChange: () -> Void = {}
    /// You closed a tab (index, as it was) or a pane (the tab's panes as
    /// they were): its sessions should end, unless you reopen it soon.
    var onTabClosed: (TabLayout, Int) -> Void = { _, _ in }
    /// You closed a folder: its tabs as they were.
    var onFolderClosed: (FolderLayout, [TabLayout]) -> Void = { _, _ in }
    var onPaneClosed: (String, PaneTree, String) -> Void = { _, _, _ in }
    /// You closed the window with its tabs still in it.
    var onWindowClosed: (WindowLayout, [String]) -> Void = { _, _ in }
    /// Set once closing the window has been agreed to.
    private var closeConfirmed = false
    var onClose: (TerminalWindowController) -> Void = { _ in }
    var isTerminating = false

    init(frame: NSRect?) {
        content = WindowContentView(strip: strip)
        let window = NSWindow(
            contentRect: frame ?? NSRect(x: 0, y: 0, width: 960, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        if let frame { window.setFrame(frame, display: false) }
        // An empty compact toolbar makes the title bar a little taller and
        // centres the traffic lights in it; the tabs are drawn underneath.
        let toolbar = NSToolbar(identifier: "orbit.window")
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 240)
        window.contentView = content
        super.init(window: window)
        window.delegate = self

        strip.select = { [weak self] id in self?.select(id) }
        strip.close = { [weak self] id in self?.requestCloseTab(id) }
        strip.newTab = { [weak self] in self?.newTab() }
        strip.move = { [weak self] id, target in self?.move(id, before: target) }
        strip.rename = { [weak self] id, name in self?.rename(id, to: name) }
        strip.beginRenaming = { [weak self] id in self?.beginRenaming(id) }
        strip.toggleSidebar = { AppSettings.shared.update { $0.sidebarCollapsed.toggle() } }
        strip.selectFolder = { [weak self] id in self?.selectFolder(id) }
        strip.newFolder = { [weak self] name, tab in self?.newFolder(named: name, moving: tab) }
        strip.renameFolder = { [weak self] id, name in self?.renameFolder(id, to: name) }
        strip.beginRenamingFolder = { [weak self] id in self?.beginRenamingFolder(id) }
        strip.closeFolder = { [weak self] id in self?.requestCloseFolder(id) }
        strip.moveToFolder = { [weak self] tab, folder in self?.moveTab(tab, toFolder: folder) }
        strip.foldersClosed = { [weak self] in self?.focusTerminal() }
        apply(AppSettings.shared.current)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private(set) var tabs: [TerminalTab] = []
    var selectedTab: TerminalTab? { tabs.first { $0.id == strip.selected } }
    var selectedTerminal: TerminalView? { selectedTab?.focusedView }
    /// Every session in the window, for ending them all.
    var sessions: [String] { tabs.flatMap(\.sessions) }

    // MARK: Tabs

    /// Adds a tab for `layout`'s panes, after the selected tab.
    @discardableResult
    func addTab(_ layout: TabLayout, select: Bool = true, at index: Int? = nil) -> Bool {
        guard let tab = TerminalTab(layout) else { return false }
        let id = tab.id
        tab.folder = folder(for: layout.folder)
        tab.onTitle = { [weak self] in self?.retitle(id) }
        tab.onChange = { [weak self] in self?.onChange() }
        tab.onPaneExit = { [weak self] session in self?.closePane(session, in: id, sessionEnded: true) }
        tab.container.palette = strip.palette
        tab.container.opacity = strip.opacity
        tab.container.dimsInactive = AppSettings.shared.current.dimInactivePanes
        let position = index.map { min($0, tabs.count) } ?? insertionPoint(in: tab.folder)
        tabs.insert(tab, at: position)
        strip.items.insert(TabStrip.Item(id: id, title: tab.title, automaticTitle: tab.automaticTitle,
                                         folder: tab.folder), at: position)
        content.add(tab.container)
        if select || strip.selected == nil { self.select(id) }
        onChange()
        return true
    }

    /// Where a new tab in `folder` goes: after the selected tab when it is
    /// in that folder, else after the folder's last tab.
    private func insertionPoint(in folder: String) -> Int {
        if let selected = tabs.firstIndex(where: { $0.id == strip.selected }), tabs[selected].folder == folder {
            return selected + 1
        }
        return tabs.lastIndex { $0.folder == folder }.map { $0 + 1 } ?? tabs.count
    }

    func newTab() {
        addTab(TabLayout(session: WorkspaceStore.newSessionID(),
                         workingDirectory: selectedTerminal?.workingDirectory, title: nil))
    }

    func select(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        strip.selected = id
        strip.currentFolder = tab.folder
        lastSelected[tab.folder] = id
        for other in tabs { other.container.isHidden = other.id != id }
        if let view = tab.focusedView { window?.makeFirstResponder(view) }
        window?.title = tab.title.isEmpty ? Identity.name : tab.title
        onChange()
    }

    /// ⌘1 to ⌘9: a tab in the current folder.
    func selectTab(at index: Int) {
        let items = strip.visibleItems
        guard items.indices.contains(index) else { return }
        select(items[index].id)
    }

    /// The tab at `index` among all the window's tabs, as a saved layout
    /// counts them.
    func selectSavedTab(at index: Int) {
        guard !tabs.isEmpty else { return }
        select(tabs[min(max(index, 0), tabs.count - 1)].id)
    }

    /// The next or previous tab in the current folder, wrapping around.
    func selectTab(offset: Int) {
        let items = strip.visibleItems
        guard let current = items.firstIndex(where: { $0.id == strip.selected }) else { return }
        select(items[(current + offset + items.count) % items.count].id)
    }

    /// Closes a tab and every pane in it, ending their sessions. The window
    /// goes with its last tab.
    /// A folder goes with its last tab. `remembering` false leaves the
    /// tab out of Undo Close, for a folder closed as a whole.
    func closeTab(_ id: String, sessionEnded: Bool = false, remembering: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let folder = tabs[index].folder
        let place = strip.items(in: folder).firstIndex { $0.id == id } ?? 0
        let folderPlace = strip.folders.firstIndex { $0.id == folder } ?? 0
        let tab = tabs.remove(at: index)
        strip.items.removeAll { $0.id == id }
        tab.container.removeFromSuperview()
        if !sessionEnded && remembering { onTabClosed(tab.layout, index) }
        if tabs.isEmpty {
            window?.close()
            return
        }
        let rest = strip.items(in: folder)
        if rest.isEmpty { retireFolder(folder) }
        if strip.selected == id {
            if !rest.isEmpty {
                // Like a browser: the tab that slid into its place.
                select(rest[min(place, rest.count - 1)].id)
            } else {
                // The folder went with it: the one that took its place.
                selectFolder(strip.folders[min(folderPlace, strip.folders.count - 1)].id)
            }
        }
        onChange()
    }

    /// Dragging a tab onto another: it takes that tab's place, and its
    /// folder.
    private func move(_ id: String, before target: String) {
        guard let from = strip.items.firstIndex(where: { $0.id == id }),
              let to = strip.items.firstIndex(where: { $0.id == target }) else { return }
        let source = tabs[from].folder
        let folder = tabs[to].folder
        var item = strip.items.remove(at: from)
        item.folder = folder
        strip.items.insert(item, at: to)
        let tab = tabs.remove(at: from)
        tab.folder = folder
        tabs.insert(tab, at: to)
        followMove(of: id, from: source)
        onChange()
    }

    // MARK: Folders

    /// The tab chosen last in each folder, to come back to.
    private var lastSelected: [String: String] = [:]
    /// Folders that went with their last tab, by id, so reopening a tab
    /// brings its folder back by name.
    private var retiredFolders: [String: String] = [:]

    var folders: [FolderLayout] { strip.folders.map { FolderLayout(id: $0.id, name: $0.name) } }

    /// The window's folders, before its tabs are added.
    func setFolders(_ folders: [FolderLayout]) {
        strip.folders = folders.map { TabStrip.Folder(id: $0.id, name: $0.name) }
    }

    /// The folder a tab goes in: the one it names, back if it had gone;
    /// with none named, the current folder (or a first one).
    private func folder(for id: String?) -> String {
        if let id, strip.folders.contains(where: { $0.id == id }) { return id }
        if let id, let name = retiredFolders.removeValue(forKey: id) {
            strip.folders.append(TabStrip.Folder(id: id, name: name))
            return id
        }
        if id == nil, let current = strip.currentFolder ?? strip.folders.first?.id { return current }
        let name = strip.folders.isEmpty ? FolderLayout.defaultName : FolderLayout.freshName(among: strip.folders.map(\.name))
        let folder = TabStrip.Folder(id: id ?? FolderLayout.newID(), name: name)
        strip.folders.append(folder)
        return folder.id
    }

    private func retireFolder(_ id: String) {
        guard let index = strip.folders.firstIndex(where: { $0.id == id }) else { return }
        retiredFolders[id] = strip.folders.remove(at: index).name
        lastSelected[id] = nil
        if strip.renamingFolder == id { strip.renamingFolder = nil }
    }

    /// After a tab changed folder: the folder it left goes if now empty,
    /// and the current folder follows the selected tab.
    private func followMove(of id: String, from source: String) {
        if !tabs.contains(where: { $0.folder == source }) { retireFolder(source) }
        if strip.selected == id { select(id) }
    }

    /// Shows a folder: its tab chosen last, or its first.
    func selectFolder(_ id: String) {
        let inFolder = tabs.filter { $0.folder == id }
        guard let first = inFolder.first else { return }
        let last = lastSelected[id].flatMap { saved in inFolder.first { $0.id == saved } }
        select((last ?? first).id)
    }

    /// The next or previous folder, wrapping around.
    func selectFolder(offset: Int) {
        guard let current = strip.folders.firstIndex(where: { $0.id == strip.currentFolder }),
              strip.folders.count > 1 else { return }
        selectFolder(strip.folders[(current + offset + strip.folders.count) % strip.folders.count].id)
    }

    /// A new folder, with a new tab in it (or `moving` a tab into it).
    /// Without a name it gets one to start from, ready to rename.
    func newFolder(named name: String? = nil, moving tabID: String? = nil) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = TabStrip.Folder(
            id: FolderLayout.newID(),
            name: trimmed?.isEmpty == false ? trimmed! : FolderLayout.freshName(among: strip.folders.map(\.name)))
        strip.folders.append(folder)
        if let tabID, tabs.contains(where: { $0.id == tabID }) {
            moveTab(tabID, toFolder: folder.id)
            select(tabID)
        } else if !addTab(TabLayout(session: WorkspaceStore.newSessionID(),
                                    workingDirectory: selectedTerminal?.workingDirectory, title: nil,
                                    folder: folder.id)) {
            strip.folders.removeAll { $0.id == folder.id }
            return
        }
        if trimmed?.isEmpty != false { beginRenamingFolder(folder.id) }
        onChange()
    }

    /// Moves a tab to the end of another folder. The selected tab takes
    /// the view with it.
    func moveTab(_ id: String, toFolder folder: String) {
        guard let from = tabs.firstIndex(where: { $0.id == id }), tabs[from].folder != folder,
              strip.folders.contains(where: { $0.id == folder }) else { return }
        let source = tabs[from].folder
        let tab = tabs.remove(at: from)
        var item = strip.items.remove(at: from)
        tab.folder = folder
        item.folder = folder
        let to = tabs.lastIndex { $0.folder == folder }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: to)
        strip.items.insert(item, at: to)
        lastSelected[folder] = id
        followMove(of: id, from: source)
        onChange()
    }

    /// Shows the list of folders, from the folder button.
    func showFolders() {
        strip.renamingFolder = nil
        strip.showingFolders = true
    }

    /// Starts renaming a folder: in the folder button for the current one
    /// with tabs on top, in its heading with tabs on a side.
    func beginRenamingFolder(_ id: String? = nil) {
        guard let id = id ?? strip.currentFolder, strip.folders.contains(where: { $0.id == id }) else { return }
        strip.showingFolders = false
        if strip.placement == .top || strip.collapsed, id != strip.currentFolder { selectFolder(id) }
        strip.renamingFolder = id
    }

    /// Ends renaming: nil or an empty name keeps the name it had.
    private func renameFolder(_ id: String, to name: String?) {
        strip.renamingFolder = nil
        if let name, let index = strip.folders.firstIndex(where: { $0.id == id }) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != strip.folders[index].name {
                strip.folders[index].name = trimmed
                onChange()
            }
        }
        focusTerminal()
    }

    /// Closes a folder's tabs, asking first if something runs in them.
    /// The window goes with its last folder.
    func requestCloseFolder(_ id: String? = nil) {
        guard let id = id ?? strip.currentFolder,
              let folder = folders.first(where: { $0.id == id }) else { return }
        strip.showingFolders = false
        let sessions = tabs.filter { $0.folder == id }.flatMap(\.sessions)
        CloseGuard.confirm(sessions, closing: "folder", window: window) { [weak self] in
            guard let self else { return }
            let closing = tabs.filter { $0.folder == id }
            let layouts = closing.map(\.layout)
            for tab in closing { closeTab(tab.id, remembering: false) }
            onFolderClosed(folder, layouts)
        }
    }

    /// Puts a closed folder and its tabs back.
    func reopenFolder(_ folder: FolderLayout, tabs layouts: [TabLayout]) {
        retiredFolders[folder.id] = folder.name
        let first = tabs.count
        for layout in layouts { addTab(layout, select: false, at: tabs.count) }
        if tabs.count > first { select(tabs[first].id) }
        window?.makeKeyAndOrderFront(nil)
    }

    private func focusTerminal() {
        if let terminal = selectedTerminal { window?.makeFirstResponder(terminal) }
    }

    private func retitle(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }),
              let index = strip.items.firstIndex(where: { $0.id == id }) else { return }
        strip.items[index].title = tab.title
        strip.items[index].automaticTitle = tab.automaticTitle
        if id == strip.selected { window?.title = tab.title.isEmpty ? Identity.name : tab.title }
    }

    /// Starts renaming a tab, in its chip (or the header over the terminal
    /// when the side list is folded away).
    func beginRenaming(_ id: String? = nil) {
        guard let id = id ?? strip.selected, tabs.contains(where: { $0.id == id }) else { return }
        if id != strip.selected { select(id) }
        strip.renaming = id
    }

    /// Ends renaming: nil keeps the name as it was, an empty name goes back
    /// to the shell's title. The terminal gets the keyboard back.
    private func rename(_ id: String, to name: String?) {
        strip.renaming = nil
        if let name, let tab = tabs.first(where: { $0.id == id }) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            tab.name = trimmed.isEmpty ? nil : trimmed
        }
        focusTerminal()
    }

    // MARK: Panes

    func split(_ axis: PaneTree.Axis) { selectedTab?.split(axis) }

    /// ⌘W: the focused pane, or the tab when it has only one; first asking,
    /// if its program is still running.
    func closeFocusedPane() {
        guard let tab = selectedTab else { return }
        let session = tab.focused
        let tabID = tab.id
        CloseGuard.confirm(tab.isSplit ? [session] : tab.sessions, closing: tab.isSplit ? "pane" : "tab",
                           window: window) { [weak self] in self?.closePane(session, in: tabID) }
    }

    /// A tab's close button, or Close Tab: asks first if something runs.
    func requestCloseTab(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        CloseGuard.confirm(tab.sessions, closing: "tab", window: window) { [weak self] in self?.closeTab(id) }
    }

    private func closePane(_ session: String, in tabID: String, sessionEnded: Bool = false) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard tab.isSplit else { return closeTab(tabID, sessionEnded: sessionEnded) }
        let before = tab.layout.tree
        _ = tab.remove(session)
        if !sessionEnded { onPaneClosed(tabID, before, session) }
    }

    // MARK: Reopening

    var isOpen: Bool { window?.isVisible == true && !tabs.isEmpty }

    func reopenTab(_ layout: TabLayout, at index: Int) {
        addTab(layout, at: index)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Puts a closed pane back in its tab. False if the tab is gone.
    func reopenPane(_ session: String, in tabID: String, as before: PaneTree) -> Bool {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return false }
        tab.restore(session, from: before)
        select(tabID)
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    // MARK: Look

    func apply(_ settings: OrbitCore.Settings) {
        strip.palette = settings.palette
        strip.placement = settings.tabPlacement
        strip.collapsed = settings.sidebarCollapsed
        strip.opacity = settings.opacity
        applyTransparency(settings)
        for tab in tabs {
            tab.container.palette = settings.palette
            tab.container.opacity = settings.opacity
            tab.container.dimsInactive = settings.dimInactivePanes
        }
        content.sidebarWidth = settings.sidebarWidth
        content.needsLayout = true
    }

    /// Below full opacity the window lets the desktop through, blurred if
    /// asked: libghostty draws the terminal see-through, the window must
    /// not paint over it.
    private func applyTransparency(_ settings: OrbitCore.Settings) {
        guard let window else { return }
        if settings.opacity < 1 {
            window.isOpaque = false
            window.backgroundColor = NSColor.white.withAlphaComponent(0.001)
            if let app = TerminalEngine.shared?.app {
                ghostty_set_window_background_blur(app, Unmanaged.passUnretained(window).toOpaque())
            }
        } else {
            window.isOpaque = true
            window.backgroundColor = settings.palette.groundColor
        }
    }

    // MARK: Saving

    var layout: WindowLayout {
        let frame = window?.frame ?? .zero
        return WindowLayout(
            frame: Frame(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
            tabs: tabs.map(\.layout), selectedTab: tabs.firstIndex { $0.id == strip.selected } ?? 0,
            folders: folders)
    }

    // MARK: Window

    /// The close button and ⌘⇧W ask first when something still runs.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closeConfirmed || isTerminating || sessions.isEmpty { return true }
        CloseGuard.confirm(sessions, closing: "window", window: sender) { [weak self] in
            self?.closeConfirmed = true
            sender.close()
        }
        return false
    }

    /// Closing a window ends its tabs' sessions (after a moment, in case you
    /// reopen it). Quitting doesn't.
    func windowWillClose(_ notification: Notification) {
        if !isTerminating, !sessions.isEmpty { onWindowClosed(layout, sessions) }
        onClose(self)
    }

    func windowDidMove(_ notification: Notification) { onChange() }
    func windowDidResize(_ notification: Notification) { onChange() }

    func windowDidBecomeKey(_ notification: Notification) {
        if let terminal = selectedTerminal, window?.firstResponder !== terminal {
            window?.makeFirstResponder(terminal)
        }
    }
}

/// Lays out a window: the tabs (top bar or side list), the header row over
/// the terminal when tabs are on a side, and the terminals.
@MainActor
final class WindowContentView: NSView {
    private let strip: TabStrip
    private let topBar: TabHostingView
    private let sideList: TabHostingView
    private let header: TabHostingView
    private let terminals = NSView()
    private let divider = SidebarDivider()
    var sidebarWidth: CGFloat = 230

    init(strip: TabStrip) {
        self.strip = strip
        topBar = TabHostingView(rootView: AnyView(TopTabBar(strip: strip).background(WindowDragArea()).ignoresSafeArea()))
        sideList = TabHostingView(rootView: AnyView(SideTabList(strip: strip).background(WindowDragArea()).ignoresSafeArea()))
        header = TabHostingView(rootView: AnyView(TerminalHeader(strip: strip).background(WindowDragArea()).ignoresSafeArea()))
        super.init(frame: .zero)
        for host in [topBar, sideList, header] { host.safeAreaRegions = [] }
        for view in [terminals, topBar, sideList, header, divider] as [NSView] { addSubview(view) }
        divider.onDrag = { [weak self] x in self?.dragDivider(to: x) }
        divider.onEnd = { [weak self] in
            guard let self else { return }
            let width = Double(sidebarWidth)
            AppSettings.shared.update { $0.sidebarWidth = width }
        }
        // Re-lay out when the placement or folding changes.
        lastCollapsed = strip.collapsed
        observeStrip()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func add(_ container: PaneContainerView) {
        terminals.addSubview(container)
        container.frame = terminals.bounds
        container.autoresizingMask = [.width, .height]
    }

    /// Set when the list is folded away or brought back, so the next
    /// layout slides it rather than snapping.
    private var slideSideList = false
    private var lastCollapsed: Bool?

    private func observeStrip() {
        withObservationTracking({ _ = (strip.placement, strip.collapsed) }, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.lastCollapsed != nil, self.lastCollapsed != self.strip.collapsed { self.slideSideList = true }
                    self.lastCollapsed = self.strip.collapsed
                    self.needsLayout = true
                    self.observeStrip()
                }
            }
        })
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        // The title bar's height, as AppKit made it, and the room its
        // traffic lights take.
        let barHeight = window.map { max($0.frame.height - $0.contentLayoutRect.height, 28) } ?? 38
        if let zoom = window?.standardWindowButton(.zoomButton) {
            strip.trafficLightInset = zoom.frame.maxX + 16
        }
        if strip.barHeight != barHeight { strip.barHeight = barHeight }
        let side = strip.placement != .top && !strip.collapsed
        let width = side ? min(sidebarWidth, bounds.width - 200) : 0

        let wasShown = !sideList.isHidden
        let slide = slideSideList && strip.placement != .top && side != wasShown && Motion.enabled
        slideSideList = false
        topBar.isHidden = strip.placement != .top
        sideList.isHidden = !side && !slide
        header.isHidden = strip.placement == .top
        divider.isHidden = !side

        var main = bounds
        if side {
            if strip.placement == .left {
                sideList.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
                main = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
                divider.frame = NSRect(x: width - 3, y: 0, width: 6, height: bounds.height)
            } else {
                sideList.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
                main = NSRect(x: 0, y: 0, width: bounds.width - width, height: bounds.height)
                divider.frame = NSRect(x: bounds.width - width - 3, y: 0, width: 6, height: bounds.height)
            }
        }
        if slide {
            // The list slides over the terminal, which took its size at once.
            let listWidth = min(sidebarWidth, bounds.width - 200)
            let open = strip.placement == .left
                ? NSRect(x: 0, y: 0, width: listWidth, height: bounds.height)
                : NSRect(x: bounds.width - listWidth, y: 0, width: listWidth, height: bounds.height)
            let closed = strip.placement == .left ? open.offsetBy(dx: -listWidth, dy: 0)
                                                  : open.offsetBy(dx: listWidth, dy: 0)
            sideList.frame = side ? closed : open
            Motion.animate({ sideList.animator().frame = side ? open : closed }, completion: { [weak self] in
                guard let self else { return }
                if strip.collapsed || strip.placement == .top { sideList.isHidden = true }
            })
        }
        let bar = NSRect(x: main.minX, y: 0, width: main.width, height: barHeight)
        if strip.placement == .top { topBar.frame = bar } else { header.frame = bar }
        terminals.frame = NSRect(x: main.minX, y: barHeight, width: main.width, height: main.height - barHeight)
    }

    private func dragDivider(to x: CGFloat) {
        let proposed = strip.placement == .left ? x : bounds.width - x
        let range = OrbitCore.Settings.sidebarWidths
        sidebarWidth = min(max(proposed, CGFloat(range.lowerBound)), CGFloat(range.upperBound))
        needsLayout = true
    }
}

/// The edge of the side list, dragged to resize it.
final class SidebarDivider: NSView {
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag(superview.convert(event.locationInWindow, from: nil).x)
    }
    override func mouseUp(with event: NSEvent) { onEnd() }
    override func mouseDown(with event: NSEvent) {}
}

/// Empty space in the tab bar and side list moves the window, and a double
/// click zooms it, as a title bar does.
struct WindowDragArea: NSViewRepresentable {
    final class View: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ nsView: View, context: Context) {}
}

/// Tabs answer the first click even in a window that isn't in front, as a
/// browser's do.
final class TabHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
