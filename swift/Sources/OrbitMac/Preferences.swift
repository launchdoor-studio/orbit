import AppKit
import OrbitCore
import SwiftUI

/// Settings, laid out as iTerm2's are: a toolbar of panes. Every change
/// applies at once, to every window.
@MainActor
final class PreferencesWindowController: NSWindowController {
    static let shared = PreferencesWindowController()

    private init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = false
        for (title, symbol, view) in [
            ("General", "gearshape", AnyView(GeneralPane())),
            ("Appearance", "paintpalette", AnyView(AppearancePane())),
            ("Text", "textformat", AnyView(TextPane())),
        ] {
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .preferredContentSize
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private let paneWidth: CGFloat = 500

// MARK: General

private struct GeneralPane: View {
    var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Tabs") {
                Picker("Position", selection: settings.binding(\.tabPlacement)) {
                    Text("Top").tag(OrbitCore.Settings.TabPlacement.top)
                    Text("Left").tag(OrbitCore.Settings.TabPlacement.left)
                    Text("Right").tag(OrbitCore.Settings.TabPlacement.right)
                }
                .pickerStyle(.segmented)
                if settings.current.tabPlacement != .top {
                    Toggle("Hide the tab list", isOn: settings.binding(\.sidebarCollapsed))
                }
            }
            Section("Selection and pasting") {
                Toggle("Copy text to the clipboard when you select it", isOn: settings.binding(\.copyOnSelect))
                Toggle("Paste a copied image as a file path", isOn: settings.binding(\.pasteImages))
                Toggle("Shift-Return types a newline", isOn: settings.binding(\.shiftEnterNewline))
            }
            Section("Closing") {
                Toggle("Ask before closing something that's still running",
                       isOn: settings.binding(\.confirmClosingRunning))
                Toggle("Ask before ending all sessions", isOn: settings.binding(\.confirmEndingAll))
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Appearance

private struct AppearancePane: View {
    var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Window") {
                LabeledContent("Opacity") {
                    HStack {
                        Slider(value: settings.binding(\.opacity), in: 0.3...1)
                        Text("\(Int((settings.current.opacity * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Toggle("Blur behind the window", isOn: settings.binding(\.blur))
                    .disabled(settings.current.opacity >= 1)
                LabeledContent("Blur strength") {
                    HStack {
                        Slider(value: settings.binding(\.blurStrength), in: OrbitCore.Settings.blurStrengths, step: 5)
                        Text("\(Int(settings.current.blurStrength.rounded()))")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                .disabled(settings.current.opacity >= 1 || !settings.current.blur)
                Toggle("Custom background colour", isOn: customBackground)
                if settings.current.background != nil {
                    ColorPicker("Background", selection: backgroundColor, supportsOpacity: false)
                }
            }
            Section("Panes") {
                Toggle("Dim panes that don't have focus", isOn: settings.binding(\.dimInactivePanes))
            }
            Section("Theme") {
                ForEach(Palette.all, id: \.name) { palette in
                    ThemeRow(palette: palette, selected: settings.current.theme == palette.name)
                        .contentShape(Rectangle())
                        .onTapGesture { settings.update { $0.choose(theme: palette.name) } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth, height: 620)
    }

    private var customBackground: Binding<Bool> {
        Binding(get: { settings.current.background != nil },
                set: { on in
                    settings.update {
                        $0.background = on ? String(format: "#%06X", $0.palette.background) : nil
                    }
                })
    }

    private var backgroundColor: Binding<Color> {
        Binding(get: {
                    let hex = settings.current.background.flatMap { UInt32($0.dropFirst(), radix: 16) }
                    return Color(nsColor: NSColor(rgb: hex ?? settings.current.palette.background))
                },
                set: { color in
                    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                    let value = String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                                       Int((rgb.greenComponent * 255).rounded()),
                                       Int((rgb.blueComponent * 255).rounded()))
                    settings.update { $0.background = value }
                })
    }
}

/// A theme: its name and a strip of its colours.
private struct ThemeRow: View {
    let palette: Palette
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(nsColor: NSColor(rgb: palette.background)))
                .overlay(
                    HStack(spacing: 2) {
                        ForEach([palette.foreground, palette.accent, palette.ansi[1], palette.ansi[2],
                                 palette.ansi[3], palette.ansi[4], palette.ansi[5]], id: \.self) { rgb in
                            Circle().fill(Color(nsColor: NSColor(rgb: rgb))).frame(width: 7, height: 7)
                        }
                    }
                )
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.12)))
                .frame(width: 84, height: 22)
            Text(palette.name)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Text

private struct TextPane: View {
    var settings = AppSettings.shared
    private static let builtIn = Fonts.builtIn
    @State private var families: [String] = []

    var body: some View {
        Form {
            Section("Font") {
                Picker("Family", selection: family) {
                    Text(Self.builtIn).tag(Self.builtIn)
                    Divider()
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Size") {
                    HStack {
                        TextField("", value: fontSize, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 48)
                        Stepper("", value: fontSize, in: 6...72, step: 1).labelsHidden()
                    }
                }
                LabeledContent("Line height") {
                    HStack {
                        Slider(value: settings.binding(\.lineHeight), in: 0.8...2.0, step: 0.05)
                        Text(String(format: "%.2f", settings.current.lineHeight))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Toggle("Ligatures", isOn: settings.binding(\.ligatures))
                Toggle("Thicker text", isOn: settings.binding(\.thickerText))
            }
            Section("Cursor") {
                Picker("Shape", selection: settings.binding(\.cursorShape)) {
                    Text("Block").tag(OrbitCore.Settings.CursorShape.block)
                    Text("Bar").tag(OrbitCore.Settings.CursorShape.bar)
                    Text("Underline").tag(OrbitCore.Settings.CursorShape.underline)
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
        .frame(width: paneWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if families.isEmpty { families = Fonts.monospacedFamilies() } }
    }

    private var family: Binding<String> {
        Binding(get: { settings.current.fontFamily ?? Self.builtIn },
                set: { name in settings.update { $0.fontFamily = name == Self.builtIn ? nil : name } })
    }

    private var fontSize: Binding<Double> {
        Binding(get: { settings.current.fontSize },
                set: { size in settings.update { $0.fontSize = min(max(size.rounded(), 6), 72) } })
    }

}

enum Fonts {
    static let builtIn = "JetBrains Mono (built in)"

    /// Installed families whose regular face is fixed-pitch.
    static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.filter { family in
            guard let member = manager.availableMembers(ofFontFamily: family)?.first,
                  let name = member.first as? String,
                  let font = NSFont(name: name, size: 12) else { return false }
            return font.isFixedPitch && !family.hasPrefix(".")
        }
    }
}
