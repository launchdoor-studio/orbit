import AppKit
import Observation
import OrbitCore
import SwiftUI

/// One line in the command palette: a command to run, a setting to flip, or
/// a setting with several values, which opens a list of them.
struct PaletteItem: Identifiable {
    enum Action {
        /// Runs once the palette has closed and its window has the keyboard.
        case run(() -> Void)
        /// Lists the values. With `preview`, moving through them tries each
        /// one at once, and Escape puts the setting back.
        case choose(preview: Bool, options: () -> [PaletteOption])
    }

    let id: String
    let category: String
    let title: String
    /// The setting's current value, shown on the right.
    var detail: String?
    /// The keys that do the same, shown on the right.
    var shortcut: String?
    /// More words to find it by.
    var keywords = ""
    let action: Action
}

struct PaletteOption: Identifiable {
    var id: String { title }
    let title: String
    var detail: String?
    let isCurrent: Bool
    let apply: () -> Void
}

/// ⌘⇧P: every command and setting, found by typing a few letters of it.
@MainActor
final class CommandPalette {
    static let shared = CommandPalette()

    private(set) var panel: PalettePanel?
    let model = PaletteModel()

    var isOpen: Bool { panel?.isVisible == true }

    /// Opens over `window`, or closes if it is already open.
    func toggle(over window: NSWindow, items: [PaletteItem], palette: Palette) {
        if isOpen { return close(restoring: true) }
        model.reset(items)
        model.close = { [weak self] restore in self?.close(restoring: restore) }

        let panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: PaletteView.width, height: 300))
        panel.appearance = NSAppearance(named: palette.appearanceName)
        // The panel takes the list's height as it grows and shrinks.
        let host = NSHostingController(rootView: PaletteView(model: model))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.onResignKey = { [weak self] in self?.close(restoring: true) }
        self.panel = panel

        // Centred near the top of the window, as in an editor.
        let size = host.view.fittingSize
        panel.setContentSize(size)
        panel.setFrameTopLeftPoint(NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - 64))
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Closes; `restoring` undoes a value being previewed.
    func close(restoring: Bool) {
        guard let panel else { return }
        self.panel = nil
        if restoring { model.restorePreview() }
        let parent = panel.parent
        panel.onResignKey = nil
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        parent?.makeKey()
    }
}

/// The palette's state: what's listed, what's typed, which line is chosen.
@MainActor
@Observable
final class PaletteModel {
    private(set) var items: [PaletteItem] = []
    /// The setting whose values are listed, if one is open.
    private(set) var choosing: PaletteItem?
    private(set) var options: [PaletteOption] = []
    var query = "" { didSet { selection = choosing == nil ? 0 : (filteredOptions.firstIndex { $0.isCurrent } ?? 0) } }
    var selection = 0 {
        didSet { if selection != oldValue { previewSelection() } }
    }
    @ObservationIgnored var close: (Bool) -> Void = { _ in }
    /// The settings as they were before a preview, to put back.
    @ObservationIgnored private var before: OrbitCore.Settings?

    func reset(_ items: [PaletteItem]) {
        self.items = items
        choosing = nil
        options = []
        before = nil
        query = ""
        selection = 0
    }

    var filteredItems: [PaletteItem] {
        Self.filter(items, query) { "\($0.category) \($0.title) \($0.keywords) \($0.detail ?? "")" }
    }

    var filteredOptions: [PaletteOption] {
        Self.filter(options, query) { $0.title }
    }

    var count: Int { choosing == nil ? filteredItems.count : filteredOptions.count }

    /// A row's identity, for scrolling to it: what it is, not where it sits,
    /// so a row never keeps the look of the one that was there before.
    func rowID(_ index: Int) -> String? {
        if choosing != nil {
            let list = filteredOptions
            return list.indices.contains(index) ? "option." + list[index].id : nil
        }
        let list = filteredItems
        return list.indices.contains(index) ? list[index].id : nil
    }

    /// Every word typed must appear; lines that start with it come first.
    static func filter<T>(_ list: [T], _ query: String, text: (T) -> String) -> [T] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return list }
        let matches = list.filter { item in
            let haystack = text(item).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
        let first = words[0]
        return matches.filter { text($0).lowercased().hasPrefix(first) }
            + matches.filter { !text($0).lowercased().hasPrefix(first) }
    }

    func move(_ offset: Int) {
        guard count > 0 else { return }
        selection = (selection + offset + count) % count
    }

    /// Return: run the line, or open its values, or take the value.
    func activate(_ index: Int? = nil) {
        let index = index ?? selection
        if choosing != nil {
            let list = filteredOptions
            guard list.indices.contains(index) else { return }
            list[index].apply()
            before = nil
            close(false)
            return
        }
        let list = filteredItems
        guard list.indices.contains(index) else { return }
        let item = list[index]
        switch item.action {
        case .run(let run):
            close(false)
            DispatchQueue.main.async { run() }
        case .choose(let preview, let makeOptions):
            choosing = item
            options = makeOptions()
            before = preview ? AppSettings.shared.current : nil
            query = ""
            selection = options.firstIndex { $0.isCurrent } ?? 0
        }
    }

    /// Escape: back out of a list of values, else close.
    func cancel() {
        if choosing != nil {
            restorePreview()
            choosing = nil
            options = []
            query = ""
            selection = 0
        } else {
            close(true)
        }
    }

    func restorePreview() {
        guard let before else { return }
        self.before = nil
        AppSettings.shared.update { $0 = before }
    }

    private func previewSelection() {
        guard before != nil, choosing != nil else { return }
        let list = filteredOptions
        if list.indices.contains(selection) { list[selection].apply() }
    }
}

/// A borderless panel that can take the keyboard, and closes when it loses it.
final class PalettePanel: NSPanel {
    var onResignKey: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// The list grows and shrinks downward: the top edge stays put.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if isVisible { frame.origin.y = self.frame.maxY - frame.height }
        super.setFrame(frame, display: flag)
    }
}

struct PaletteView: View {
    static let width: CGFloat = 580
    static let rowHeight: CGFloat = 32
    static let visibleRows = 11
    @Bindable var model: PaletteModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.choosing == nil ? "command" : "chevron.left")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .onTapGesture { if model.choosing != nil { model.cancel() } }
                PaletteField(text: $model.query,
                             placeholder: model.choosing.map { "\($0.title)…" } ?? "Type a command or setting",
                             onMove: { model.move($0) },
                             onReturn: { model.activate() },
                             onEscape: { model.cancel() })
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            Divider()
            list
        }
        .frame(width: Self.width)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12)))
    }

    private var list: some View {
        let rows = model.count
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    if model.choosing != nil {
                        ForEach(Array(model.filteredOptions.enumerated()), id: \.element.id) { index, option in
                            row(id: "option." + option.id, index: index, leading: option.isCurrent ? "checkmark" : nil,
                                category: nil, title: option.title, detail: option.detail, shortcut: nil)
                        }
                    } else {
                        ForEach(Array(model.filteredItems.enumerated()), id: \.element.id) { index, item in
                            let opens = if case .choose = item.action { true } else { false }
                            row(id: item.id, index: index, leading: nil, category: item.category, title: item.title,
                                detail: item.detail.map { opens ? "\($0)  ›" : $0 } ?? (opens ? "›" : nil),
                                shortcut: item.shortcut)
                        }
                    }
                    if rows == 0 {
                        Text("Nothing matches")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: Self.rowHeight + 8)
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .frame(height: CGFloat(min(max(rows, 1), Self.visibleRows)) * Self.rowHeight + 12 + (rows == 0 ? 8 : 0))
            .onChange(of: model.selection) { _, index in if let id = model.rowID(index) { proxy.scrollTo(id) } }
        }
    }

    private func row(id: String, index: Int, leading: String?, category: String?, title: String,
                     detail: String?, shortcut: String?) -> some View {
        let selected = index == model.selection
        return HStack(spacing: 8) {
            if model.choosing != nil {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(leading == nil ? 0 : 1)
                    .frame(width: 14)
            }
            if let category {
                Text(category)
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 12)
            if let detail {
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
            }
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.07)))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.activate(index) }
        .onHover { if $0 { model.selection = index } }
        .id(id)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The search field. AppKit's, so the arrow keys, Return and Escape can be
/// taken from it reliably.
struct PaletteField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var fontSize: CGFloat = 16
    let onMove: (Int) -> Void
    let onReturn: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.delegate = context.coordinator
        field.cell?.sendsActionOnEndEditing = false
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteField
        init(_ parent: PaletteField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onReturn()
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape()
            default: return false
            }
            return true
        }
    }
}
