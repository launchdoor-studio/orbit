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
        let position = index ?? tabs.firstIndex { $0.id == strip.selected }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: position)
        strip.items.insert(TabStrip.Item(id: id, title: tab.title), at: position)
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
        if !sessionEnded { onSessionsEnded(tab.sessions) }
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
        if id == strip.selected { window?.title = tab.title.isEmpty ? Identity.name : tab.title }
    }

    // MARK: Panes

    func split(_ axis: PaneTree.Axis) { selectedTab?.split(axis) }

    /// ⌘W: the focused pane, or the tab when it has only one.
    func closeFocusedPane() {
        guard let tab = selectedTab else { return }
        closePane(tab.focused, in: tab.id)
    }

    private func closePane(_ session: String, in tabID: String, sessionEnded: Bool = false) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard tab.isSplit else { return closeTab(tabID, sessionEnded: sessionEnded) }
        if !sessionEnded { onSessionsEnded([session]) }
        _ = tab.remove(session)
    }

    // MARK: Look

    func apply(_ settings: OrbitCore.Settings) {
        strip.palette = settings.palette
        strip.placement = settings.tabPlacement
        strip.collapsed = settings.sidebarCollapsed
        strip.opacity = settings.opacity
        applyTransparency(settings)
        for tab in tabs { tab.container.palette = settings.palette }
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

    /// Closing a window ends its tabs' sessions. Quitting doesn't.
    func windowWillClose(_ notification: Notification) {
        if !isTerminating, !sessions.isEmpty { onSessionsEnded(sessions) }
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

    func add(_ container: PaneContainerView) {
        terminals.addSubview(container)
        container.frame = terminals.bounds
        container.autoresizingMask = [.width, .height]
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
