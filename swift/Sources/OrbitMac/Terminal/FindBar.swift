import AppKit

/// The find bar: a small panel in the top-right corner of a pane, over the
/// terminal. libghostty does the searching and highlighting; the bar sends it
/// what to look for and shows how many matches there are.
///
/// Return goes to the next match, Shift-Return to the previous one, and Escape
/// closes the bar.
@MainActor
final class FindBar: NSVisualEffectView, NSSearchFieldDelegate {
    /// The text to search for changed; empty cancels the search.
    var onSearch: (String) -> Void = { _ in }
    /// Go to the next (true) or previous (false) match.
    var onNavigate: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}

    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private var pending: DispatchWorkItem?

    /// libghostty's figures: the number of matches and which is selected
    /// (from zero), or nil while it doesn't know yet.
    var total: Int? { didSet { updateCount() } }
    var selected: Int? { didSet { updateCount() } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 38))
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor

        field.placeholderString = "Find"
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.focusRingType = .none
        field.controlSize = .regular
        field.delegate = self
        field.target = self
        field.action = #selector(searchChanged(_:))
        (field.cell as? NSSearchFieldCell)?.cancelButtonCell = nil

        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        count.setContentCompressionResistancePriority(.required, for: .horizontal)

        let previous = Self.button("chevron.up", "Previous Match (⇧⌘G)", #selector(previousMatch(_:)), self)
        let next = Self.button("chevron.down", "Next Match (⌘G)", #selector(nextMatch(_:)), self)
        let close = Self.button("xmark", "Close (Esc)", #selector(close(_:)), self)

        let row = NSStackView(views: [field, count, previous, next, close])
        row.orientation = .horizontal
        row.spacing = 4
        row.setCustomSpacing(8, after: count)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
        ])
        updateCount()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ tip: String, _ action: Selector, _ target: AnyObject) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.toolTip = tip
        button.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        button.contentTintColor = .secondaryLabelColor
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    /// Shows a search the terminal started itself (Use Selection for Find).
    func show(needle: String?) {
        if let needle, !needle.isEmpty, needle != field.stringValue {
            field.stringValue = needle
            pending?.cancel()
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func updateCount() {
        guard !field.stringValue.isEmpty else { count.stringValue = ""; return }
        switch (selected, total) {
        case let (selected?, total?) where total > 0: count.stringValue = "\(selected + 1) of \(total)"
        case (nil, let total?) where total > 0: count.stringValue = "\(total) found"
        case (_, 0?): count.stringValue = "No matches"
        default: count.stringValue = ""
        }
    }

    // MARK: Typing

    @objc private func searchChanged(_ sender: Any?) {
        let needle = field.stringValue
        pending?.cancel()
        if needle.isEmpty { total = nil; selected = nil }
        // Like Ghostty: very short searches wait a moment, since they match
        // almost everything and the next keystroke usually follows.
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.onSearch(needle)
        }
        pending = work
        let delay: Double = (1...2).contains(needle.count) ? 0.3 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // A search still waiting to start must go first.
            if let pending {
                pending.cancel()
                self.pending = nil
                onSearch(field.stringValue)
            }
            onNavigate(!(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose()
            return true
        default:
            return false
        }
    }

    @objc private func nextMatch(_ sender: Any?) { onNavigate(true) }
    @objc private func previousMatch(_ sender: Any?) { onNavigate(false) }
    @objc private func close(_ sender: Any?) { onClose() }
}
