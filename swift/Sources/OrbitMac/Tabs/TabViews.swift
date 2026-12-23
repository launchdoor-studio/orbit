import AppKit
import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

/// One window's tabs, as its tab bar or side list shows them.
@MainActor
@Observable
final class TabStrip {
    struct Item: Identifiable, Equatable {
        let id: String
        var title: String
        /// What the shell calls it, shown faintly while you rename it.
        var automaticTitle = ""
        /// The id of the folder it is in.
        var folder = ""
    }

    struct Folder: Identifiable, Equatable {
        let id: String
        var name: String
    }

    var items: [Item] = []
    var selected: String?
    var palette: Palette = AppSettings.shared.current.palette
    var placement: OrbitCore.Settings.TabPlacement = .top
    var collapsed = false
    /// Space kept clear at the leading edge for the window's traffic lights.
    var trafficLightInset: CGFloat = 84
    /// The title bar's height: the top tab bar's, and the side list's top row.
    var barHeight: CGFloat = 38
    /// The window's opacity; the tabs' backgrounds follow it.
    var opacity: Double = 1
    /// The tab whose name is being edited.
    var renaming: String?
    /// The window's folders, in order, and the one shown: the selected
    /// tab's.
    var folders: [Folder] = []
    var currentFolder: String?
    /// The folder whose name is being edited.
    var renamingFolder: String?
    /// The list of folders is open, under the folder button.
    var showingFolders = false

    @ObservationIgnored var select: (String) -> Void = { _ in }
    @ObservationIgnored var close: (String) -> Void = { _ in }
    @ObservationIgnored var newTab: () -> Void = {}
    @ObservationIgnored var move: (String, String) -> Void = { _, _ in }
    @ObservationIgnored var toggleSidebar: () -> Void = {}
    /// Renaming ended: the new name, or nil to keep the old one.
    @ObservationIgnored var rename: (String, String?) -> Void = { _, _ in }
    /// Double-clicking a tab, or Rename Tab… in its menu.
    @ObservationIgnored var beginRenaming: (String) -> Void = { _ in }

    @ObservationIgnored var selectFolder: (String) -> Void = { _ in }
    /// A name, or nil for one to rename; and a tab to move into it, or nil
    /// for a new tab.
    @ObservationIgnored var newFolder: (String?, String?) -> Void = { _, _ in }
    @ObservationIgnored var renameFolder: (String, String?) -> Void = { _, _ in }
    @ObservationIgnored var beginRenamingFolder: (String) -> Void = { _ in }
    @ObservationIgnored var closeFolder: (String) -> Void = { _ in }
    /// A tab, and the folder to move it to.
    @ObservationIgnored var moveToFolder: (String, String) -> Void = { _, _ in }
    /// The list of folders closed: the terminal gets the keyboard back.
    @ObservationIgnored var foldersClosed: () -> Void = {}

    var selectedTitle: String { items.first { $0.id == selected }?.title ?? "" }
    func items(in folder: String) -> [Item] { items.filter { $0.folder == folder } }
    /// The current folder's tabs: the ones the top bar shows.
    var visibleItems: [Item] { currentFolder.map(items(in:)) ?? items }
    var currentFolderName: String { folders.first { $0.id == currentFolder }?.name ?? "" }
    /// The side list puts its tabs under folder headings once there is
    /// more than one folder (or one is being renamed there).
    var showsFolderHeadings: Bool { folders.count > 1 || renamingFolder != nil }
}

/// Colours for the tabs, from the terminal's theme.
@MainActor
struct TabLook {
    let palette: Palette
    var text: Color { Color(nsColor: NSColor(rgb: palette.foreground)) }
    var ground: Color { Color(nsColor: NSColor(rgb: palette.background)) }
    /// The bar and side list sit a shade off the terminal's ground.
    var chrome: Color {
        let ground = NSColor(rgb: palette.background)
        let mix = palette.appearance == .dark ? NSColor.white : NSColor.black
        return Color(nsColor: ground.blended(withFraction: 0.045, of: mix) ?? ground)
    }
    var green: Color { Color(nsColor: NSColor(rgb: palette.ansi[2])) }
    /// The tab icon's prompt: the theme's green where it reads clearly on
    /// the bar (4.5:1, for small text), else the green taken toward the
    /// text colour until it does; light themes' greens are often too pale.
    var promptColor: Color {
        let ground = chromeRGB
        var color = palette.ansi[2]
        for step in 1...4 where Contrast.ratio(color, ground) < 4.5 {
            color = Self.mix(palette.ansi[2], palette.foreground, Double(step) / 4)
        }
        return Color(nsColor: NSColor(rgb: color))
    }
    private var chromeRGB: UInt32 {
        Self.mix(palette.background, palette.appearance == .dark ? 0xffffff : 0x000000, 0.045)
    }
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xff), y = Double((b >> shift) & 0xff)
            return UInt32((x + (y - x) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
    func fill(selected: Bool, hovering: Bool) -> Color {
        selected ? text.opacity(0.11) : hovering ? text.opacity(0.055) : .clear
    }
}

/// A tab's icon: a small rounded tile with a prompt on it.
struct TabIcon: View {
    let look: TabLook
    var size: CGFloat = 16

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(look.text.opacity(look.palette.appearance == .dark ? 0.13 : 0.08))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(look.text.opacity(look.palette.appearance == .dark ? 0 : 0.14), lineWidth: 0.5)
            )
            .overlay(
                Text(">_")
                    .font(.system(size: size * 0.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(look.promptColor)
                    .offset(y: -size * 0.02)
            )
            .frame(width: size, height: size)
    }
}

/// A small button for the title bar: the side list toggle, a new tab.
struct ChromeButton: View {
    let symbol: String
    let help: String
    let look: TabLook
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(look.text.opacity(hovering ? 0.9 : 0.55))
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(look.text.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The close mark that shows on a tab while the pointer is over it.
private struct CloseMark: View {
    let look: TabLook
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(look.text.opacity(hovering ? 0.9 : 0.5))
                .frame(width: 16, height: 16)
                .background(Circle().fill(look.text.opacity(hovering ? 0.12 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Close Tab")
    }
}

/// One tab: a roomy rounded chip in the top bar, a row in the side list.
struct TabChip: View {
    let item: TabStrip.Item
    let strip: TabStrip
    let vertical: Bool
    @State private var hovering = false

    private var renaming: Bool { strip.renaming == item.id }

    var body: some View {
        let look = TabLook(palette: strip.palette)
        let selected = strip.selected == item.id
        HStack(spacing: vertical ? 9 : 7) {
            TabIcon(look: look, size: vertical ? 17 : 15)
            if renaming {
                TabNameField(item: item, strip: strip, look: look, size: vertical ? 13 : 12)
            } else {
                Text(item.title.isEmpty ? "Shell" : item.title)
                    .font(.system(size: vertical ? 13 : 12, weight: selected ? .medium : .regular))
                    .foregroundStyle(look.text.opacity(selected ? 0.95 : 0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            CloseMark(look: look) { strip.close(item.id) }
                .opacity(hovering && !renaming ? 1 : 0)
        }
        .padding(.leading, vertical ? 9 : 9)
        .padding(.trailing, 5)
        .frame(height: vertical ? 30 : 26)
        .frame(minWidth: vertical ? nil : 72, maxWidth: vertical ? .infinity : 200)
        .background(
            RoundedRectangle(cornerRadius: vertical ? 8 : 7, style: .continuous)
                .fill(look.fill(selected: selected, hovering: hovering))
        )
        .overlay(
            RoundedRectangle(cornerRadius: vertical ? 8 : 7, style: .continuous)
                .strokeBorder(look.text.opacity(selected ? 0.09 : 0), lineWidth: 1)
        )
        .shadow(color: .black.opacity(selected ? 0.18 : 0), radius: 1.5, y: 0.5)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(TabGestures(item: item, strip: strip, enabled: !renaming))
        .help(item.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title.isEmpty ? "Shell" : item.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { strip.select(item.id) }
    }
}

/// A tab's clicks, menu and dragging; off while you rename it, so a drag
/// in its name selects text rather than moving the tab.
private struct TabGestures: ViewModifier {
    let item: TabStrip.Item
    let strip: TabStrip
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                // The single click selects at once; a second one renames.
                .gesture(TapGesture(count: 2).onEnded { strip.beginRenaming(item.id) })
                .simultaneousGesture(TapGesture().onEnded { strip.select(item.id) })
                .contextMenu {
                    Button("New Tab") { strip.newTab() }
                    Button("Rename Tab…") { strip.beginRenaming(item.id) }
                    Menu("Move to Folder") {
                        ForEach(strip.folders.filter { $0.id != item.folder }) { folder in
                            Button(folder.name) { strip.moveToFolder(item.id, folder.id) }
                        }
                        if strip.folders.count > 1 { Divider() }
                        Button("New Folder") { strip.newFolder(nil, item.id) }
                    }
                    Divider()
                    Button("Close Tab") { strip.close(item.id) }
                }
                .onDrag { NSItemProvider(object: item.id as NSString) }
                .onDrop(of: [UTType.text], delegate: TabDrop(target: item.id, strip: strip))
        } else {
            content
        }
    }
}

/// Editing a tab's name in place. Return or clicking away keeps it, Escape
/// leaves it as it was; emptied, the tab goes back to its shell's title,
/// which shows faintly in the empty field.
private struct TabNameField: View {
    let item: TabStrip.Item
    let strip: TabStrip
    let look: TabLook
    let size: CGFloat
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text,
                  prompt: Text(item.automaticTitle.isEmpty ? "Shell" : item.automaticTitle)
                      .foregroundStyle(look.text.opacity(0.35)))
            .textFieldStyle(.plain)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(look.text.opacity(0.95))
            .focused($focused)
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, now in if !now { finish(text) } }
            .onAppear {
                text = item.title
                DispatchQueue.main.async { focused = true }
            }
            .accessibilityLabel("Tab name")
    }

    private func finish(_ name: String?) {
        guard strip.renaming == item.id else { return }
        strip.rename(item.id, name)
    }
}

/// Dragging a tab over another moves it there.
private struct TabDrop: DropDelegate {
    let target: String
    let strip: TabStrip

    func dropEntered(info: DropInfo) {
        guard let provider = info.itemProviders(for: [UTType.text]).first else { return }
        let target = target
        let strip = strip
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? String, id != target else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    withAnimation(Motion.enabled ? .spring(duration: 0.22) : nil) { strip.move(id, target) }
                }
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { true }
}

/// Tabs on top: a row of chips in the title bar, after the traffic lights.
struct TopTabBar: View {
    let strip: TabStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = TabLook(palette: strip.palette)
        HStack(spacing: 4) {
            FolderButton(strip: strip, place: .topBar, look: look)
            Rectangle().fill(look.text.opacity(0.12)).frame(width: 1, height: 14).padding(.horizontal, 3)
            ForEach(strip.visibleItems) { item in
                TabChip(item: item, strip: strip, vertical: false)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
            ChromeButton(symbol: "plus", help: "New Tab", look: look) { strip.newTab() }
            Spacer(minLength: 0)
        }
        .padding(.leading, strip.trafficLightInset)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(look.chrome.opacity(strip.opacity))
        .animation(reduceMotion ? nil : .spring(duration: 0.22), value: strip.visibleItems)
    }
}

/// Tabs on a side: the list, under a title-bar row with the side list's
/// toggle and a new-tab button.
struct SideTabList: View {
    let strip: TabStrip
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = TabLook(palette: strip.palette)
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if strip.placement == .left { Spacer().frame(width: strip.trafficLightInset - 8) }
                ChromeButton(symbol: "sidebar.\(strip.placement == .left ? "left" : "right")",
                             help: "Hide Tabs", look: look) { strip.toggleSidebar() }
                FolderButton(strip: strip, place: .sideList, look: look)
                Spacer(minLength: 0)
                ChromeButton(symbol: "plus", help: "New Tab", look: look) { strip.newTab() }
            }
            .padding(.horizontal, 8)
            .frame(height: strip.barHeight)
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    if strip.showsFolderHeadings {
                        ForEach(strip.folders) { folder in
                            FolderHeading(folder: folder, strip: strip, look: look)
                            ForEach(strip.items(in: folder.id)) { item in
                                TabChip(item: item, strip: strip, vertical: true)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    } else {
                        ForEach(strip.items) { item in
                            TabChip(item: item, strip: strip, vertical: true)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(look.chrome.opacity(strip.opacity))
        .animation(reduceMotion ? nil : .spring(duration: 0.22), value: strip.items)
        .animation(reduceMotion ? nil : .spring(duration: 0.22), value: strip.folders)
    }
}

/// With tabs on a side, the title-bar row over the terminal: the current
/// tab's title, and the toggle when the side list is folded away.
struct TerminalHeader: View {
    let strip: TabStrip

    var body: some View {
        let look = TabLook(palette: strip.palette)
        let showsToggle = strip.collapsed
        HStack(spacing: 6) {
            if showsToggle && strip.placement == .left {
                ChromeButton(symbol: "sidebar.left", help: "Show Tabs", look: look) { strip.toggleSidebar() }
            }
            if showsToggle {
                FolderButton(strip: strip, place: .header, look: look)
                Rectangle().fill(look.text.opacity(0.12)).frame(width: 1, height: 14).padding(.horizontal, 3)
            }
            TabIcon(look: look, size: 13)
            if showsToggle, let item = strip.items.first(where: { $0.id == strip.selected }),
               strip.renaming == item.id {
                TabNameField(item: item, strip: strip, look: look, size: 12)
            } else {
                Text(strip.selectedTitle.isEmpty ? "Shell" : strip.selectedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(look.text.opacity(0.8))
                    .lineLimit(1)
                    .onTapGesture(count: 2) { if let id = strip.selected { strip.beginRenaming(id) } }
            }
            Spacer(minLength: 0)
            if showsToggle {
                ChromeButton(symbol: "plus", help: "New Tab", look: look) { strip.newTab() }
                if strip.placement == .right {
                    ChromeButton(symbol: "sidebar.right", help: "Show Tabs", look: look) { strip.toggleSidebar() }
                }
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(look.ground.opacity(strip.opacity))
    }

    /// Clear of the traffic lights when they sit over this row.
    private var leadingInset: CGFloat {
        strip.placement == .right || strip.collapsed ? strip.trafficLightInset : 12
    }
}
