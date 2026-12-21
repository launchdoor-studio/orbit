import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbitCore

/// One terminal: a libghostty surface running the login shell, drawn with
/// Metal into this view's layer.
///
/// Key handling follows Ghostty's own macOS app: AppKit's text system runs
/// first (`interpretKeyEvents`) so input methods and dead keys work, and the
/// text it produces is sent along with the physical key.
@MainActor
final class TerminalView: NSView, @preconcurrency NSTextInputClient {
    nonisolated(unsafe) private var surface: ghostty_surface_t?
    /// Set while `keyDown` runs `interpretKeyEvents`, to collect its text.
    private var keyText: [String]?
    private var markedText = NSMutableAttributedString()
    private var trackingArea: NSTrackingArea?
    /// Shown while a search is open in this terminal.
    private var findBar: FindBar?

    /// The session in the service this terminal shows.
    let sessionID: String
    /// Where the shell is now, as its shell integration reports (OSC 7).
    private(set) var workingDirectory: String?

    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    /// The shell ended: its pane should close.
    var onExit: (() -> Void)?
    /// The terminal took keyboard focus (a click, or orbit moving it).
    var onFocus: (() -> Void)?

    /// The surface runs `Orbit attach` (set once in the terminal config),
    /// which reads the session id from `ORBIT_SESSION` and starts a new
    /// session in the surface's working directory if there is none.
    init?(engine: TerminalEngine, sessionID: String, workingDirectory: String?) {
        self.sessionID = sessionID
        self.workingDirectory = workingDirectory
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        // No wantsLayer here: libghostty makes this a layer-hosting view by
        // giving it its own layer first. Turning layers on before that makes
        // AppKit manage the layer too, and in a see-through window frames
        // then show late or wrong (a selection didn't draw while dragging).

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        let directory = workingDirectory.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let pairs = [(Identity.Environment.session, sessionID)]
        // The strings must outlive ghostty_surface_new, which copies them.
        let keys = pairs.map { strdup($0.0) }
        let values = pairs.map { strdup($0.1) }
        defer {
            keys.forEach { free($0) }
            values.forEach { free($0) }
        }
        var variables = zip(keys, values).map { ghostty_env_var_s(key: $0, value: $1) }
        let created = directory.withCString { path in
            variables.withUnsafeMutableBufferPointer { buffer in
                config.working_directory = path
                config.env_vars = buffer.baseAddress
                config.env_var_count = buffer.count
                return ghostty_surface_new(engine.app, &config)
            }
        }
        guard let created else { return nil }
        surface = created
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let surface { ghostty_surface_free(surface) }
    }

    // MARK: Events from the engine

    func titleDidChange(_ title: String) { onTitleChange?(title) }

    func workingDirectoryDidChange(_ path: String) {
        guard path != workingDirectory else { return }
        workingDirectory = path
        onWorkingDirectoryChange?(path)
    }

    func processDidExit() { onExit?() }

    func completeClipboardRequest(_ text: String, state: UnsafeMutableRawPointer?) {
        guard let surface else { return }
        text.withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, false) }
    }

    // MARK: Size, scale and focus

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        onFocus?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        updateScale()
        updateSize(frame.size)
        if let id = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let surface {
            ghostty_surface_set_display_id(surface, id.uint32Value)
        }
        // Focus is the window's call: with split panes, only one gets it.
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSize(newSize)
        placeFindBar()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
        updateSize(frame.size)
    }

    private func updateScale() {
        guard let window, let surface else { return }
        // libghostty scales its own drawing; stop Core Animation scaling it again.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        let backing = convertToBacking(NSRect(origin: .zero, size: frame.size == .zero ? NSSize(width: 1, height: 1) : frame.size))
        let width = max(frame.width, 1), height = max(frame.height, 1)
        ghostty_surface_set_content_scale(surface, backing.width / width, backing.height / height)
    }

    private func updateSize(_ size: NSSize) {
        guard let surface, size.width > 0, size.height > 0 else { return }
        let backing = convertToBacking(size)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let surface else { return interpretKeyEvents([event]) }
        if pasteImageIfAny(event) { return }

        // Options such as option-as-alt change which modifiers translate text.
        let translated = Self.flags(ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags)))
        var translationFlags = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translated.contains(flag) { translationFlags.insert(flag) } else { translationFlags.remove(flag) }
        }
        // The original event must be reused when nothing changed: input
        // methods such as Korean rely on it.
        let translationEvent: NSEvent
        if translationFlags == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent = NSEvent.keyEvent(
                with: event.type, location: event.locationInWindow, modifierFlags: translationFlags,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                characters: event.characters(byApplyingModifiers: translationFlags) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let hadMarkedText = markedText.length > 0
        keyText = []
        defer { keyText = nil }
        interpretKeyEvents([translationEvent])
        syncPreedit()

        if let texts = keyText, !texts.isEmpty {
            for text in texts {
                sendKey(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            sendKey(action, event: event, translationEvent: translationEvent,
                    text: Self.terminalCharacters(translationEvent),
                    composing: markedText.length > 0 || hadMarkedText)
        }
    }

    override func keyUp(with event: NSEvent) {
        sendKey(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch Int(event.keyCode) {
        case kVK_CapsLock: mod = GHOSTTY_MODS_CAPS.rawValue
        case kVK_Shift, kVK_RightShift: mod = GHOSTTY_MODS_SHIFT.rawValue
        case kVK_Control, kVK_RightControl: mod = GHOSTTY_MODS_CTRL.rawValue
        case kVK_Option, kVK_RightOption: mod = GHOSTTY_MODS_ALT.rawValue
        case kVK_Command, kVK_RightCommand: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        if hasMarkedText() { return }
        let pressed = Self.mods(event.modifierFlags).rawValue & mod != 0
        sendKey(pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event: event)
    }

    private func sendKey(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = Self.mods(event.modifierFlags)
        // Control and command never help translate text; assume the rest did.
        key.consumed_mods = Self.mods((translationEvent?.modifierFlags ?? event.modifierFlags)
            .subtracting([.control, .command]))
        key.composing = composing
        if event.type == .keyDown || event.type == .keyUp,
           let scalar = event.characters(byApplyingModifiers: [])?.unicodeScalars.first {
            key.unshifted_codepoint = scalar.value
        }
        // libghostty encodes control characters itself (so ctrl-enter works);
        // only printable text goes along with the key.
        if let text, let first = text.utf8.first, first >= 0x20 {
            text.withCString { pointer in
                key.text = pointer
                _ = ghostty_surface_key(surface, key)
            }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// The text a key event types, as libghostty wants it: a lone control
    /// character becomes the key without control, and function keys (in
    /// Apple's private-use range) type nothing.
    private static func terminalCharacters(_ event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            if (0xF700...0xF8FF).contains(scalar.value) { return nil }
        }
        return characters
    }

    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }

    private static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    // MARK: Links and the pointer

    /// Opens a link the user ⌘-clicked: a URL, or a path, resolved against
    /// the shell's directory, with any `:line:column` suffix dropped.
    func open(_ target: String) {
        if let url = URL(string: target), let scheme = url.scheme, scheme != "file", !scheme.isEmpty {
            NSWorkspace.shared.open(url)
            return
        }
        let raw = target.hasPrefix("file://") ? (URL(string: target)?.path ?? target) : target
        let base = workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
        guard let path = FileLink.resolve(raw, relativeTo: base) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func setPointer(_ shape: ghostty_action_mouse_shape_e) {
        let cursor: NSCursor = switch shape {
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
        case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE: .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE: .resizeUpDown
        default: .arrow
        }
        cursor.set()
    }

    // MARK: Images and files

    /// ctrl-v with an image on the clipboard saves it and types its path,
    /// which is how Claude Code and Codex take images. With no image, ctrl-v
    /// reaches the program untouched.
    private func pasteImageIfAny(_ event: NSEvent) -> Bool {
        guard AppSettings.shared.current.pasteImages,
              event.keyCode == UInt16(kVK_ANSI_V),
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control,
              let data = PastedImage.png(from: .general)
        else { return false }
        do {
            let path = try PastedImage.write(data)
            type(ShellWords.quote(path))
        } catch {
            NSLog("orbit: could not save the pasted image: %@", "\(error)")
            return false
        }
        return true
    }

    /// Text into the terminal as if typed.
    private func type(_ text: String) {
        guard let surface else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            ? .copy : []
    }

    /// A file dropped on a terminal types its path, quoted.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { return false }
        type(urls.map { ShellWords.quote($0.path) }.joined(separator: " ") + " ")
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: Find (Edit menu)

    // The menu items reach the terminal through the responder chain, also
    // from the find bar's field, which sits inside this view.

    /// ⌘F: libghostty starts a search and asks for the bar (searchStarted).
    @objc func showFind(_ sender: Any?) {
        if let findBar { findBar.show(needle: nil) } else { perform("start_search") }
    }
    @objc func findNextMatch(_ sender: Any?) { perform("navigate_search:next") }
    @objc func findPreviousMatch(_ sender: Any?) { perform("navigate_search:previous") }
    @objc func findSelection(_ sender: Any?) { perform("search_selection") }

    func searchStarted(needle: String?) {
        if findBar == nil {
            let bar = FindBar()
            bar.appearance = NSAppearance(named: AppSettings.shared.current.palette.appearance == .light ? .aqua : .darkAqua)
            bar.onSearch = { [weak self] needle in self?.perform("search:\(needle)") }
            bar.onNavigate = { [weak self] forward in
                self?.perform(forward ? "navigate_search:next" : "navigate_search:previous")
            }
            bar.onClose = { [weak self] in self?.closeFind() }
            findBar = bar
            attachFindBar()
        }
        findBar?.show(needle: needle)
    }

    // The bar sits beside the terminal, over its top-right corner: a
    // layer-hosting view can't hold subviews. Its menu actions (⌘G, ⌘E)
    // still reach the terminal, which is the bar's next responder.

    private func attachFindBar() {
        guard let bar = findBar, let superview else { return }
        superview.addSubview(bar, positioned: .above, relativeTo: self)
        bar.nextResponder = self
        placeFindBar()
    }

    private func placeFindBar() {
        guard let bar = findBar, let superview, bar.superview === superview else { return }
        let size = NSSize(width: 330, height: 38)
        let corner = NSRect(x: bounds.maxX - 12 - size.width, y: bounds.maxY - 10 - size.height,
                            width: size.width, height: size.height)
        bar.frame = superview.convert(corner, from: self)
        bar.isHidden = isHidden
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        placeFindBar()
    }

    override var isHidden: Bool {
        didSet { findBar?.isHidden = isHidden }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { findBar?.removeFromSuperview() } else { attachFindBar() }
    }

    func searchEnded() {
        guard let bar = findBar else { return }
        findBar = nil
        let hadFocus = window?.firstResponder.map { ($0 as? NSView)?.isDescendant(of: bar) ?? false } ?? false
        bar.removeFromSuperview()
        if hadFocus { window?.makeFirstResponder(self) }
    }

    func searchCounted(total: Int?) { findBar?.total = total }
    func searchSelected(_ index: Int?) { findBar?.selected = index }

    private func closeFind() {
        perform("end_search")
        searchEnded()
    }

    // MARK: Text size and clearing (View and Edit menus)

    @objc func makeTextBigger(_ sender: Any?) { perform("increase_font_size:1") }
    @objc func makeTextSmaller(_ sender: Any?) { perform("decrease_font_size:1") }
    @objc func makeTextActualSize(_ sender: Any?) { perform("reset_font_size") }
    @objc func clearBuffer(_ sender: Any?) { perform("clear_screen") }

    // MARK: Copy and paste (Edit menu)

    @objc func copy(_ sender: Any?) { perform("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { perform("paste_from_clipboard") }
    @objc override func selectAll(_ sender: Any?) { perform("select_all") }

    private func perform(_ action: String) {
        guard let surface else { return }
        _ = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeAlways],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) { button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event) }
    override func mouseUp(with event: NSEvent) { button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event) }
    override func rightMouseDown(with event: NSEvent) { button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event) }
    override func rightMouseUp(with event: NSEvent) { button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) }
    override func otherMouseDown(with event: NSEvent) { button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE, event) }
    override func otherMouseUp(with event: NSEvent) { button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE, event) }
    override func mouseMoved(with event: NSEvent) { position(event) }
    override func mouseDragged(with event: NSEvent) { position(event) }
    override func rightMouseDragged(with event: NSEvent) { position(event) }
    override func otherMouseDragged(with event: NSEvent) { position(event) }

    private func button(_ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent) {
        guard let surface else { return }
        if state == GHOSTTY_MOUSE_PRESS { window?.makeFirstResponder(self) }
        position(event)
        _ = ghostty_surface_mouse_button(surface, state, button, Self.mods(event.modifierFlags))
    }

    private func position(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        // libghostty's origin is the top left; AppKit's is the bottom left.
        ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, Self.mods(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX, y = event.scrollingDeltaY
        var mods: Int32 = 0
        if event.hasPreciseScrollingDeltas {
            // Trackpads report points, not lines; double them to feel right.
            x *= 2
            y *= 2
            mods |= 1
        }
        mods |= Int32(Self.momentum(event.momentumPhase)) << 1
        ghostty_surface_mouse_scroll(surface, x, y, mods)
    }

    private static func momentum(_ phase: NSEvent.Phase) -> UInt8 {
        switch phase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        unmarkText()
        if keyText != nil {
            keyText?.append(text)
        } else if let surface {
            // Text from outside a key press, such as the emoji picker.
            text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let attributed as NSAttributedString: markedText = NSMutableAttributedString(attributedString: attributed)
        case let plain as String: markedText = NSMutableAttributedString(string: plain)
        default: return
        }
        // Outside a key press (e.g. the input method changed), show it now.
        if keyText == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    private func syncPreedit() {
        guard let surface else { return }
        let text = markedText.string
        if text.isEmpty {
            ghostty_surface_preedit(surface, nil, 0)
        } else {
            text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
        }
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's candidate window goes: at the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let viewRect = NSRect(x: x, y: frame.height - y, width: width, height: max(height, 1))
        return window.convertToScreen(convert(viewRect, to: nil))
    }

    /// Keys the text system maps to commands (arrows, return, delete) reach
    /// the terminal through `keyDown`, so there is nothing to do here.
    override func doCommand(by selector: Selector) {}
}
