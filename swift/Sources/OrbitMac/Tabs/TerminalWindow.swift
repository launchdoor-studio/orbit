import AppKit
import OrbitCore
import SwiftUI

/// A window and its tabs. orbit draws its own tabs (AppKit's can't go down
/// a side or be styled), so a window holds every tab's terminal and shows
/// the selected one.
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    let strip = TabStrip()
    private(set) var terminals: [TerminalView] = []
    private let content: WindowContentView
    /// Called when tabs change in a way the saved layout should follow.
    var onChange: () -> Void = {}
    /// Called when a tab closes on its own or is closed (not on quit):
    /// its session should end.
    var onSessionsEnded: ([String]) -> Void = { _ in }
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
        strip.close = { [weak self] id in self?.closeTab(id) }
        strip.newTab = { [weak self] in self?.newTab() }
        strip.move = { [weak self] id, target in self?.move(id, before: target) }
        strip.toggleSidebar = { AppSettings.shared.update { $0.sidebarCollapsed.toggle() } }
        apply(AppSettings.shared.current)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var selectedTerminal: TerminalView? { terminals.first { $0.sessionID == strip.selected } }

    // MARK: Tabs

    /// Adds a tab for `layout`'s session, after the selected one.
    @discardableResult
    func addTab(_ layout: TabLayout, select: Bool = true, at index: Int? = nil) -> Bool {
        guard let engine = TerminalEngine.shared,
              let terminal = TerminalView(engine: engine, sessionID: layout.session,
                                          workingDirectory: layout.workingDirectory)
        else { return false }
        let id = layout.session
        terminal.onTitleChange = { [weak self] title in self?.retitle(id, title) }
        terminal.onWorkingDirectoryChange = { [weak self] _ in self?.onChange() }
        terminal.onExit = { [weak self] in self?.closeTab(id, sessionEnded: true) }
        let position = index ?? terminals.firstIndex { $0.sessionID == strip.selected }.map { $0 + 1 } ?? terminals.count
        terminals.insert(terminal, at: position)
        strip.items.insert(TabStrip.Item(id: id, title: layout.title ?? ""), at: position)
        content.add(terminal)
        if select || strip.selected == nil { self.select(id) }
        onChange()
        return true
    }

    func newTab() {
        addTab(TabLayout(session: WorkspaceStore.newSessionID(),
                         workingDirectory: selectedTerminal?.workingDirectory, title: nil))
    }

    func select(_ id: String) {
        guard terminals.contains(where: { $0.sessionID == id }) else { return }
        strip.selected = id
        for terminal in terminals { terminal.isHidden = terminal.sessionID != id }
        if let terminal = selectedTerminal { window?.makeFirstResponder(terminal) }
        window?.title = strip.selectedTitle.isEmpty ? Identity.name : strip.selectedTitle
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

    func closeSelectedTab() {
        if let id = strip.selected { closeTab(id) }
    }

    /// Closes a tab, ending its session. The window goes with its last tab.
    func closeTab(_ id: String, sessionEnded: Bool = false) {
        guard let index = terminals.firstIndex(where: { $0.sessionID == id }) else { return }
        let terminal = terminals.remove(at: index)
        strip.items.removeAll { $0.id == id }
        terminal.removeFromSuperview()
        if !sessionEnded { onSessionsEnded([id]) }
        if terminals.isEmpty {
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
        let terminal = terminals.remove(at: from)
        terminals.insert(terminal, at: to)
        onChange()
    }

    private func retitle(_ id: String, _ title: String) {
        guard let index = strip.items.firstIndex(where: { $0.id == id }) else { return }
        strip.items[index].title = title
        if id == strip.selected { window?.title = title }
        onChange()
    }

    // MARK: Look

    func apply(_ settings: OrbitCore.Settings) {
        strip.palette = settings.palette
        strip.placement = settings.tabPlacement
        strip.collapsed = settings.sidebarCollapsed
        window?.backgroundColor = settings.palette.groundColor
        content.sidebarWidth = settings.sidebarWidth
        content.needsLayout = true
    }

    // MARK: Saving

    var layout: WindowLayout {
        let frame = window?.frame ?? .zero
        let tabs = terminals.map { terminal in
            TabLayout(session: terminal.sessionID, workingDirectory: terminal.workingDirectory,
                      title: strip.items.first { $0.id == terminal.sessionID }?.title)
        }
        return WindowLayout(
            frame: Frame(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
            tabs: tabs, selectedTab: terminals.firstIndex { $0.sessionID == strip.selected } ?? 0)
    }

    // MARK: Window

    /// Closing a window ends its tabs' sessions. Quitting doesn't.
    func windowWillClose(_ notification: Notification) {
        if !isTerminating {
            let ids = terminals.map(\.sessionID)
            if !ids.isEmpty { onSessionsEnded(ids) }
        }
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
        observeStrip()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func add(_ terminal: TerminalView) {
        terminals.addSubview(terminal)
        terminal.frame = terminals.bounds
        terminal.autoresizingMask = [.width, .height]
    }

    private func observeStrip() {
        withObservationTracking({ _ = (strip.placement, strip.collapsed) }, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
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

        topBar.isHidden = strip.placement != .top
        sideList.isHidden = !side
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
