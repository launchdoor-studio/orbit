import AppKit
import OrbitCore

/// One tab: its panes (a tree of splits), each pane's terminal, and which
/// pane has focus. Its container shows them.
@MainActor
final class TerminalTab {
    let id = UUID().uuidString
    private(set) var tree: PaneTree
    private(set) var views: [String: TerminalView] = [:]
    private(set) var focused: String
    /// The focused pane fills the tab, for a while.
    private(set) var zoomed = false
    let container = PaneContainerView()

    /// Called when the focused pane's title changes, or focus moves.
    var onTitle: () -> Void = {}
    var onChange: () -> Void = {}
    /// A pane's shell ended by itself.
    var onPaneExit: (String) -> Void = { _ in }

    /// A name you gave the tab; nil follows the focused pane's title.
    var name: String? {
        didSet { onTitle(); onChange() }
    }
    /// The id of the folder the tab is in.
    var folder = ""

    /// Opens the panes of `layout`; nil if no terminal could start.
    init?(_ layout: TabLayout) {
        name = layout.name
        folder = layout.folder ?? ""
        tree = layout.tree
        focused = layout.tree.pane(layout.session) != nil ? layout.session : layout.tree.sessions[0]
        for pane in tree.panes {
            guard let view = makeTerminal(pane) else { return nil }
            views[pane.session] = view
            container.addSubview(view)
        }
        container.onRatio = { [weak self] path, ratio in
            guard let self else { return }
            tree = tree.withRatio(ratio, at: path)
            relayout()
        }
        container.onDragEnd = { [weak self] in self?.onChange() }
        relayout()
    }

    var focusedView: TerminalView? { views[focused] }
    /// What the tab shows: its name, or else what its shell calls it.
    var title: String { name ?? automaticTitle }
    var automaticTitle: String { tree.pane(focused)?.title ?? "" }
    var sessions: [String] { tree.sessions }
    var isSplit: Bool { tree.sessions.count > 1 }

    private func makeTerminal(_ pane: PaneTree.Pane) -> TerminalView? {
        guard let engine = TerminalEngine.shared,
              let view = TerminalView(engine: engine, sessionID: pane.session,
                                      workingDirectory: pane.workingDirectory)
        else { return nil }
        let id = pane.session
        view.onTitleChange = { [weak self] title in
            guard let self else { return }
            tree = tree.updating(id) { $0.title = title }
            if id == focused { onTitle() }
            onChange()
        }
        view.onWorkingDirectoryChange = { [weak self] path in
            guard let self else { return }
            tree = tree.updating(id) { $0.workingDirectory = path }
            onChange()
        }
        view.onExit = { [weak self] in self?.onPaneExit(id) }
        view.onFocus = { [weak self] in self?.focusDidMove(to: id) }
        return view
    }

    // MARK: Splitting and closing

    /// Splits the focused pane; the new one, in the same folder, gets focus.
    func split(_ axis: PaneTree.Axis) {
        let pane = PaneTree.Pane(session: WorkspaceStore.newSessionID(),
                                 workingDirectory: focusedView?.workingDirectory)
        guard let view = makeTerminal(pane) else { return }
        zoomed = false
        tree = tree.splitting(focused, axis: axis, with: pane)
        views[pane.session] = view
        container.addSubview(view)
        container.effect = .reveal(pane.session, axis)
        focus(pane.session)
        onChange()
    }

    /// Removes a pane. False when it was the last one: the tab should go.
    func remove(_ session: String) -> Bool {
        guard let view = views[session] else { return true }
        // Focus goes to the pane that takes its space, or the nearest one.
        let bounds = container.frameForTree
        let next = [PaneTree.Direction.left, .up, .right, .down].lazy
            .compactMap { self.tree.neighbor(of: session, toward: $0, in: bounds) }.first
        guard let remaining = tree.removing(session) else { return false }
        if !zoomed, let side = tree.side(of: session) {
            container.effect = .collapse(view.frame, side.axis, second: side.second)
        }
        tree = remaining
        views[session] = nil
        view.removeFromSuperview()
        zoomed = false
        if focused == session { focus(next ?? remaining.sessions[0]) } else { relayout() }
        onChange()
        return true
    }

    /// Brings a closed pane back: where it was, if the tab hasn't changed
    /// shape since, else split off the focused pane.
    func restore(_ session: String, from before: PaneTree) {
        guard views[session] == nil, let pane = before.pane(session), let view = makeTerminal(pane) else { return }
        if before.removing(session)?.sessions == tree.sessions {
            // Keep what changed since (titles, folders) for the others.
            var restored = before
            for other in tree.panes { restored = restored.updating(other.session) { $0 = other } }
            tree = restored
        } else {
            tree = tree.splitting(focused, axis: before.side(of: session)?.axis ?? .row, with: pane)
        }
        views[session] = view
        container.addSubview(view)
        zoomed = false
        if let side = tree.side(of: session) { container.effect = .reveal(session, side.axis) }
        focus(session)
        onChange()
    }

    // MARK: Focus

    func focus(_ session: String) {
        guard let view = views[session] else { return }
        focused = session
        relayout()
        if view.window != nil { view.window?.makeFirstResponder(view) }
        onTitle()
    }

    private func focusDidMove(to session: String) {
        guard focused != session else { return }
        focused = session
        relayout()
        onTitle()
    }

    func focusPane(toward direction: PaneTree.Direction) {
        guard !zoomed, let next = tree.neighbor(of: focused, toward: direction, in: container.frameForTree) else { return }
        focus(next)
    }

    /// The next or previous pane in reading order, wrapping around.
    func focusPane(offset: Int) {
        let sessions = tree.sessions
        guard sessions.count > 1, let index = sessions.firstIndex(of: focused) else { return }
        zoomed = false
        focus(sessions[(index + offset + sessions.count) % sessions.count])
    }

    func toggleZoom() {
        guard isSplit else { return }
        Motion.fade(container)
        zoomed.toggle()
        relayout()
        if let view = focusedView { view.window?.makeFirstResponder(view) }
    }

    func moveDivider(toward direction: PaneTree.Direction) {
        guard !zoomed else { return }
        tree = tree.movingDivider(near: focused, toward: direction, by: 30, in: container.frameForTree)
        relayout()
        onChange()
    }

    func equalize() {
        tree = tree.equalized
        relayout()
        onChange()
    }

    private func relayout() {
        container.show(tree: tree, views: views, focused: focused, zoomed: zoomed)
    }

    /// The tab as saved: each pane's folder as its shell last reported it.
    var layout: TabLayout {
        var saved = tree
        for (session, view) in views {
            if let directory = view.workingDirectory { saved = saved.updating(session) { $0.workingDirectory = directory } }
        }
        let pane = saved.pane(focused)
        return TabLayout(session: focused, workingDirectory: pane?.workingDirectory, title: pane?.title,
                         panes: isSplit ? saved : nil, name: name, folder: folder)
    }
}

/// Lays a tab's panes out, with a hairline between them that can be
/// dragged; if asked, it dims every pane but the focused one, as iTerm2 can.
@MainActor
final class PaneContainerView: NSView {
    static let gap: CGFloat = 1
    private var tree: PaneTree = .pane(.init(session: ""))
    private var views: [String: TerminalView] = [:]
    private var focused = ""
    private var zoomed = false
    private var handles: [PaneDividerHandle] = []
    /// The hairlines, one in each gap between panes.
    private var lines: [CALayer] = []
    private var dims: [String: PaneDimView] = [:]
    var palette: Palette = AppSettings.shared.current.palette {
        didSet { applyPalette() }
    }
    /// The window's opacity. The container itself stays clear, so a
    /// see-through terminal shows the desktop, not a solid fill behind it.
    var opacity: Double = AppSettings.shared.current.opacity {
        didSet { applyPalette() }
    }
    /// Veil the panes without focus (a setting, off by default).
    var dimsInactive: Bool = AppSettings.shared.current.dimInactivePanes {
        didSet { if dimsInactive != oldValue { needsLayout = true } }
    }
    var onRatio: ([Bool], Double) -> Void = { _, _ in }

    /// An animation to play once the next layout has placed the panes.
    enum Effect {
        /// A new pane opens out from its divider.
        case reveal(String, PaneTree.Axis)
        /// A closed pane's space folds away from the pane taking it over.
        case collapse(NSRect, PaneTree.Axis, second: Bool)
    }
    var effect: Effect? {
        didSet { needsLayout = true }
    }
    var onDragEnd: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var frameForTree: Frame { Frame(x: 0, y: 0, width: bounds.width, height: bounds.height) }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        // Terminals go under the veils and divider handles.
        if subview is TerminalView {
            for overlay in subviews where overlay is PaneDividerHandle {
                addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        }
    }

    func show(tree: PaneTree, views: [String: TerminalView], focused: String, zoomed: Bool) {
        self.tree = tree
        self.views = views
        self.focused = focused
        self.zoomed = zoomed
        needsLayout = true
    }

    /// The colour of the hairline between panes, as see-through as the window.
    private var lineColor: NSColor {
        let ground = NSColor(rgb: palette.background)
        let line = ground.blended(withFraction: palette.appearance == .dark ? 0.16 : 0.2,
                                  of: palette.appearance == .dark ? .white : .black) ?? ground
        return line.withAlphaComponent(opacity)
    }

    private func applyPalette() {
        let ground = NSColor(rgb: palette.background)
        layer?.backgroundColor = NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for line in lines { line.backgroundColor = lineColor.cgColor }
        CATransaction.commit()
        for dim in dims.values { dim.color = ground }
    }

    override func layout() {
        super.layout()
        let split = tree.sessions.count > 1 && !zoomed
        let frames = zoomed ? [focused: frameForTree] : tree.frames(in: frameForTree, gap: Self.gap)
        for (session, view) in views {
            if let frame = frames[session] {
                view.isHidden = false
                view.frame = NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
            } else {
                view.isHidden = true
            }
        }

        // Dim the panes without focus.
        let dimming = split && dimsInactive
        for (session, dim) in dims where views[session] == nil || !dimming {
            dim.removeFromSuperview()
            dims[session] = nil
        }
        if dimming {
            for (session, view) in views {
                let dim = dims[session] ?? {
                    let dim = PaneDimView()
                    dim.color = NSColor(rgb: palette.background)
                    dims[session] = dim
                    return dim
                }()
                if dim.superview == nil { addSubview(dim, positioned: .above, relativeTo: view) }
                dim.frame = view.frame
                dim.animator().alphaValue = session == focused ? 0 : 1
            }
        }

        // A handle on each divider, wider than the line, to drag.
        let dividers = split ? tree.dividers(in: frameForTree, gap: Self.gap) : []
        while handles.count > dividers.count { handles.removeLast().removeFromSuperview() }
        while handles.count < dividers.count {
            let handle = PaneDividerHandle()
            handle.onDrag = { [weak self, weak handle] point in
                guard let self, let handle, let divider = handle.divider else { return }
                let region = divider.region
                let ratio = divider.axis == .row
                    ? (point.x - region.x - Self.gap / 2) / max(region.width - Self.gap, 1)
                    : (point.y - region.y - Self.gap / 2) / max(region.height - Self.gap, 1)
                onRatio(divider.path, ratio)
            }
            handle.onEnd = { [weak self] in self?.onDragEnd() }
            addSubview(handle)
            handles.append(handle)
        }
        // The hairlines fill the gaps the terminals leave.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while lines.count > dividers.count { lines.removeLast().removeFromSuperlayer() }
        while lines.count < dividers.count {
            let line = CALayer()
            line.backgroundColor = lineColor.cgColor
            layer?.addSublayer(line)
            lines.append(line)
        }
        for (line, divider) in zip(lines, dividers) {
            let r = divider.region
            line.frame = divider.axis == .row
                ? NSRect(x: divider.position - Self.gap / 2, y: r.y, width: Self.gap, height: r.height)
                : NSRect(x: r.x, y: divider.position - Self.gap / 2, width: r.width, height: Self.gap)
        }
        CATransaction.commit()

        for (handle, divider) in zip(handles, dividers) {
            handle.divider = divider
            let r = divider.region
            handle.frame = divider.axis == .row
                ? NSRect(x: divider.position - 3, y: r.y, width: 6, height: r.height)
                : NSRect(x: r.x, y: divider.position - 3, width: r.width, height: 6)
            handle.window?.invalidateCursorRects(for: handle)
        }

        if let effect {
            self.effect = nil
            play(effect)
        }
    }

    private func play(_ effect: Effect) {
        let ground = NSColor(rgb: palette.background).withAlphaComponent(opacity)
        switch effect {
        case let .reveal(session, axis):
            guard let frame = views[session]?.frame else { return }
            // New panes are always the second side: right of or below.
            let end = axis == .row
                ? NSRect(x: frame.maxX, y: frame.minY, width: 0, height: frame.height)
                : NSRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0)
            Motion.wipe(in: self, from: frame, to: end, color: ground)
        case let .collapse(frame, axis, second):
            let end: NSRect = switch (axis, second) {
            case (.row, true): NSRect(x: frame.maxX, y: frame.minY, width: 0, height: frame.height)
            case (.row, false): NSRect(x: frame.minX, y: frame.minY, width: 0, height: frame.height)
            case (.column, true): NSRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0)
            case (.column, false): NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 0)
            }
            Motion.wipe(in: self, from: frame, to: end, color: ground)
        }
    }
}

/// The veil over a pane without focus. Clicks go through it.
final class PaneDimView: NSView {
    var color: NSColor = .black { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(0.32).setFill()
        dirtyRect.fill()
    }
}

/// The invisible, draggable strip over a divider.
final class PaneDividerHandle: NSView {
    var divider: PaneTree.Divider?
    var onDrag: (CGPoint) -> Void = { _ in }
    var onEnd: () -> Void = {}

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider?.axis == .column ? .resizeUpDown : .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag(superview.convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        // A double click evens the split out.
        if event.clickCount == 2, let divider { evenOut(divider) }
        onEnd()
    }

    private func evenOut(_ divider: PaneTree.Divider) {
        let r = divider.region
        onDrag(divider.axis == .row ? CGPoint(x: r.x + r.width / 2, y: 0) : CGPoint(x: 0, y: r.y + r.height / 2))
    }
}
