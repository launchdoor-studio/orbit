import AppKit
import Observation
import OrbitCore
import SwiftUI

/// The app's live settings: loaded once (migrating botttle's on first launch),
/// saved on every change, and pushed to the terminals and windows.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let store = SettingsStore()
    private(set) var current: OrbitCore.Settings
    @ObservationIgnored private var observers: [(OrbitCore.Settings) -> Void] = []

    private init() {
        current = store.load()
    }

    func update(_ change: (inout OrbitCore.Settings) -> Void) {
        var next = current
        change(&next)
        guard next != current else { return }
        current = next
        do {
            try store.save(next)
        } catch {
            NSLog("orbit: could not save settings: %@", "\(error)")
        }
        TerminalEngine.shared?.apply(next)
        observers.forEach { $0(next) }
    }

    func observe(_ observer: @escaping (OrbitCore.Settings) -> Void) {
        observers.append(observer)
    }

    /// A setting as a SwiftUI binding: setting it saves and applies it.
    func binding<Value>(_ keyPath: WritableKeyPath<OrbitCore.Settings, Value>) -> Binding<Value> {
        Binding(get: { self.current[keyPath: keyPath] },
                set: { value in self.update { $0[keyPath: keyPath] = value } })
    }
}

extension Palette {
    /// The window ground behind the terminal, matching its background.
    var groundColor: NSColor { NSColor(rgb: background) }
    var appearanceName: NSAppearance.Name { appearance == .dark ? .darkAqua : .aqua }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                  green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255,
                  alpha: 1)
    }
}
