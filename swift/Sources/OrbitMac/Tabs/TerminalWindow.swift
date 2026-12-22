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
        tab.onTitle = { [weak self] in self?.retitle(id) }
        tab.onChange = { [weak self] in self?.onChange() }
        tab.onPaneExit = { [weak self] session in self?.closePane(session, in: id, sessionEnded: true) }
        tab.container.palette = strip.palette
        tab.container.opacity = strip.opacity
        tab.container.dimsInactive = AppSettings.shared.current.dimInactivePanes
        let position = index ?? tabs.firstIndex { $0.id == strip.selected }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: position)
        strip.items.insert(TabStrip.Item(id: id, title: tab.title, automaticTitle: tab.automaticTitle), at: position)
        content.add(tab.container)
        if select || strip.selected == nil { self.select(id) }
        onChange()
        return true
    }

    func newTab() {
        addTab(TabLayout(session: WorkspaceStore.newSessionID(),
                         workingDirectory: selectedTerminal?.workingDirectory, title: nil))
    }

    func select(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        strip.selected = id
        for other in tabs { other.container.isHidden = other.id != id }
        if let view = tab.focusedView { window?.makeFirstResponder(view) }
        window?.title = tab.title.isEmpty ? Identity.name : tab.title
        onChange()
    }

    func selectTab(at index: Int) {
        guard strip.items.indices.contains(index) else { return }
        select(strip.items[index].id)
    }

    /// The next or previous tab, wrapping around.
    func selectTab(offset: Int) {
        guard let current = strip.items.firstIndex(where: { $0.id == strip.selected }), !strip.items.isEmpty else { return }
        selectTab(at: (current + offset + strip.items.count) % strip.items.count)
    }

    /// Closes a tab and every pane in it, ending their sessions. The window
    /// goes with its last tab.
    func closeTab(_ id: String, sessionEnded: Bool = false) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: index)
        strip.items.removeAll { $0.id == id }
        tab.container.removeFromSuperview()
        if !sessionEnded { onTabClosed(tab.layout, index) }
        if tabs.isEmpty {
            window?.close()
            return
        }
        if strip.selected == id {
            // Like a browser: the tab that slid into its place.
            select(strip.items[min(index, strip.items.count - 1)].id)
        }
        onChange()
    }

    private func move(_ id: String, before target: String) {
        guard let from = strip.items.firstIndex(where: { $0.id == id }),
              let to = strip.items.firstIndex(where: { $0.id == target }) else { return }
        let item = strip.items.remove(at: from)
        strip.items.insert(item, at: to)
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
        onChange()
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
        if let terminal = selectedTerminal { window?.makeFirstResponder(terminal) }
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
        addTab(layout, at: min(index, tabs.count))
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
            tabs: tabs.map(\.layout), selectedTab: tabs.firstIndex { $0.id == strip.selected } ?? 0)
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
