import AppKit
import OrbitCore
import SwiftUI
import UniformTypeIdentifiers

/// Where a folder button sits: at the start of the top bar, in the side
/// list's top row, or over the terminal while the side list is folded
/// away. Only the one on screen opens the list of folders.
enum FolderPlace {
    case topBar, sideList, header
}

extension TabStrip {
    var activeFolderPlace: FolderPlace { placement == .top ? .topBar : collapsed ? .header : .sideList }
}

/// The folder button: the current folder's name (the side list's shows
/// only the icon, its folders having headings), opening the list of
/// folders. While the current folder is renamed, its name is edited here.
struct FolderButton: View {
    let strip: TabStrip
    let place: FolderPlace
    let look: TabLook
    @State private var hovering = false

    private var showsName: Bool { place != .sideList }
    private var renaming: TabStrip.Folder? {
        guard showsName, place == strip.activeFolderPlace, let id = strip.renamingFolder,
              id == strip.currentFolder else { return nil }
        return strip.folders.first { $0.id == id }
    }

    var body: some View {
        let open = strip.showingFolders && strip.activeFolderPlace == place
        Group {
            if let folder = renaming {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack").font(.system(size: 12))
                        .foregroundStyle(look.text.opacity(0.7))
                    FolderNameField(folder: folder, strip: strip, look: look, size: 12)
                }
                .padding(.horizontal, 8)
                .frame(width: 150, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(look.text.opacity(0.08)))
            } else {
                Button { strip.showingFolders.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack").font(.system(size: 12, weight: .medium))
                        if showsName {
                            Text(strip.currentFolderName)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .foregroundStyle(look.text.opacity(hovering || open ? 0.92 : 0.7))
                    .padding(.horizontal, showsName ? 8 : 0)
                    .frame(minWidth: 26, maxWidth: 160)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(look.text.opacity(hovering || open ? 0.08 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Folders (⇧⌘O)")
                .contextMenu { FolderMenu(strip: strip, folder: strip.currentFolder) }
                .accessibilityLabel("Folder: \(strip.currentFolderName)")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .popover(isPresented: Binding(
            get: { strip.showingFolders && strip.activeFolderPlace == place },
            set: { shown in
                guard !shown, strip.showingFolders else { return }
                strip.showingFolders = false
                strip.foldersClosed()
            }), arrowEdge: .bottom) {
            FolderPicker(strip: strip)
        }
    }
}

/// A folder's menu, on its button, its heading and its row in the list.
struct FolderMenu: View {
    let strip: TabStrip
    let folder: String?

    var body: some View {
        if let folder {
            Button("New Tab in Folder") {
                strip.showingFolders = false
                strip.selectFolder(folder)
                strip.newTab()
            }
            Button("Rename Folder…") { strip.beginRenamingFolder(folder) }
            Divider()
            Button("Close Folder") { strip.closeFolder(folder) }
        }
        Button("New Folder") {
            strip.showingFolders = false
            strip.newFolder(nil, nil)
        }
    }
}

/// The list of folders: type to find one, the arrow keys and Return to go
/// to it, and a new folder at the bottom, named after what you typed if
/// no folder has that name.
struct FolderPicker: View {
    let strip: TabStrip
    @State private var query = ""
    @State private var highlighted = 0

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [TabStrip.Folder] {
        trimmed.isEmpty ? strip.folders : strip.folders.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    /// The name a new folder gets from the search, if no folder has it.
    private var newName: String? {
        trimmed.isEmpty || strip.folders.contains { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
            ? nil : trimmed
    }

    var body: some View {
        let matches = self.matches
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                PaletteField(text: $query, placeholder: "Search folders", fontSize: 13,
                             onMove: move, onReturn: { activate(highlighted) }, onEscape: dismiss)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            Divider()
            if matches.isEmpty {
                Text("No folder is called that")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 1) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, folder in
                                row(folder, index: index).id(folder.id)
                            }
                        }
                        .padding(5)
                    }
                    .frame(height: min(CGFloat(matches.count) * 29 + 10, 280))
                    .onChange(of: highlighted) { _, now in
                        if matches.indices.contains(now) { proxy.scrollTo(matches[now].id) }
                    }
                }
            }
            Divider()
            newFolderRow(index: matches.count).padding(5)
        }
        .frame(width: 280)
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onAppear { highlighted = matches.firstIndex { $0.id == strip.currentFolder } ?? 0 }
    }

    private func row(_ folder: TabStrip.Folder, index: Int) -> some View {
        let current = folder.id == strip.currentFolder
        let count = strip.items(in: folder.id).count
        return HStack(spacing: 8) {
            Image(systemName: current ? "square.stack.fill" : "square.stack")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(folder.name)
                .font(.system(size: 13, weight: current ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(count == 1 ? "1 tab" : "\(count) tabs")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(current ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(index == highlighted ? 0.09 : 0)))
        .contentShape(Rectangle())
        .onHover { if $0 { highlighted = index } }
        .onTapGesture { activate(index) }
        .contextMenu { FolderMenu(strip: strip, folder: folder.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { activate(index) }
    }

    private func newFolderRow(index: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16)
            Text(newName.map { "New Folder “\($0)”" } ?? "New Folder")
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("⇧⌘N").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(index == highlighted ? 0.09 : 0)))
        .contentShape(Rectangle())
        .onHover { if $0 { highlighted = index } }
        .onTapGesture { activate(index) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate(index) }
    }

    private func move(_ step: Int) {
        let rows = matches.count + 1
        highlighted = (highlighted + step + rows) % rows
    }

    private func activate(_ index: Int) {
        let matches = self.matches
        let name = newName
        strip.showingFolders = false
        if matches.indices.contains(index) {
            strip.selectFolder(matches[index].id)
        } else {
            strip.newFolder(name, nil)
        }
    }

    private func dismiss() {
        strip.showingFolders = false
        strip.foldersClosed()
    }
}

/// A folder's heading in the side list: double-click to rename it, drop a
/// tab on it to move the tab into it.
struct FolderHeading: View {
    let folder: TabStrip.Folder
    let strip: TabStrip
    let look: TabLook
    @State private var targeted = false

    var body: some View {
        let first = strip.folders.first?.id == folder.id
        HStack(spacing: 0) {
            if strip.renamingFolder == folder.id {
                FolderNameField(folder: folder, strip: strip, look: look, size: 11.5)
            } else {
                Text(folder.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(look.text.opacity(targeted ? 0.85 : 0.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6).fill(look.text.opacity(targeted ? 0.07 : 0)))
        .padding(.top, first ? 2 : 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { strip.beginRenamingFolder(folder.id) }
        .contextMenu { FolderMenu(strip: strip, folder: folder.id) }
        .onDrop(of: [UTType.text], isTargeted: $targeted) { providers in
            guard let provider = providers.first else { return false }
            let target = folder.id
            let strip = strip
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let id = object as? String else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { strip.moveToFolder(id, target) } }
            }
            return true
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// Editing a folder's name in place. Return or clicking away keeps it,
/// Escape (or emptying it) leaves it as it was.
struct FolderNameField: View {
    let folder: TabStrip.Folder
    let strip: TabStrip
    let look: TabLook
    let size: CGFloat
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(folder.name).foregroundStyle(look.text.opacity(0.35)))
            .textFieldStyle(.plain)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(look.text.opacity(0.95))
            .focused($focused)
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, now in if !now { finish(text) } }
            .onAppear {
                text = folder.name
                DispatchQueue.main.async { focused = true }
            }
            .accessibilityLabel("Folder name")
    }

    private func finish(_ name: String?) {
        guard strip.renamingFolder == folder.id else { return }
        strip.renameFolder(folder.id, name)
    }
}
