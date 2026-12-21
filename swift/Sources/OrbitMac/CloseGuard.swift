import AppKit
import OrbitCore

/// Asks before closing something whose program is still running, naming
/// it, as iTerm2 does: "npm is still running."
@MainActor
enum CloseGuard {
    /// Calls `proceed` at once when nothing in `sessions` runs a program
    /// (or asking is turned off), else after the user agrees.
    static func confirm(_ sessions: [String], closing what: String, window: NSWindow?,
                        proceed: @escaping @MainActor () -> Void) {
        guard AppSettings.shared.current.confirmClosingRunning, !sessions.isEmpty else { return proceed() }
        running(in: sessions) { names in
            guard !names.isEmpty else { return proceed() }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Close this \(what)?"
            alert.informativeText = "\(list(names)) \(names.count == 1 ? "is" : "are") still running. "
                + "Closing the \(what) ends \(names.count == 1 ? "it" : "them")."
            alert.addButton(withTitle: "Close").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't ask again"
            present(alert, on: window) { agreed in
                guard agreed else { return }
                if alert.suppressionButton?.state == .on {
                    AppSettings.shared.update { $0.confirmClosingRunning = false }
                }
                proceed()
            }
        }
    }

    /// "Quit and End All Sessions": always a choice worth confirming.
    static func confirmEndingAll(_ sessions: [String], proceed: @escaping @MainActor () -> Void) {
        guard AppSettings.shared.current.confirmEndingAll else { return proceed() }
        running(in: sessions) { names in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "End every session and quit?"
            var text = "Every shell in every window ends. Your windows and tabs are kept for next time."
            if !names.isEmpty {
                text = "\(list(names)) \(names.count == 1 ? "is" : "are") still running. " + text
            }
            alert.informativeText = text
            alert.addButton(withTitle: "End Sessions and Quit").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't ask again"
            present(alert, on: nil) { agreed in
                guard agreed else { return }
                if alert.suppressionButton?.state == .on {
                    AppSettings.shared.update { $0.confirmEndingAll = false }
                }
                proceed()
            }
        }
    }

    /// The distinct programs running in `sessions`, from the service.
    private static func running(in sessions: [String], then: @escaping @MainActor ([String]) -> Void) {
        guard let executable = Bundle.main.executablePath else { return then([]) }
        DispatchQueue.global(qos: .userInitiated).async {
            let running = (try? SessionClient(executable: executable).running(sessions)) ?? [:]
            var names: [String] = []
            for id in sessions {
                if let name = running[id], !names.contains(name) { names.append(name) }
            }
            DispatchQueue.main.async { then(names) }
        }
    }

    private static func present(_ alert: NSAlert, on window: NSWindow?, then: @escaping @MainActor (Bool) -> Void) {
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in then(response == .alertFirstButtonReturn) }
        } else {
            then(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    /// "npm", "npm and vim", "npm, vim and ssh".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
