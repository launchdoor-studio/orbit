import AppKit

/// Clipboard images, saved so their path can be typed into a terminal.
///
/// They go in the temporary folder, and any older than a day are removed the
/// next time one is saved, so nothing is left behind for long.
enum PastedImage {
    static let maxAge: TimeInterval = 24 * 60 * 60

    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("orbit-images", isDirectory: true)
    }

    /// The clipboard's image as PNG, or nil if it holds none. A copied file
    /// or text is not an image, even if the clipboard also offers an icon.
    @MainActor
    static func png(from pasteboard: NSPasteboard) -> Data? {
        let types = pasteboard.types ?? []
        if types.contains(.fileURL) || types.contains(.string) { return nil }
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    static func write(_ png: Data, now: Date = Date()) throws -> String {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        prune(now: now)
        let stamp = Int(now.timeIntervalSince1970 * 1000)
        let file = directory.appendingPathComponent("pasted-\(stamp).png")
        try png.write(to: file, options: .atomic)
        return file.path
    }

    private static func prune(now: Date) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files {
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate, now.timeIntervalSince(modified) > maxAge else { continue }
            try? fileManager.removeItem(at: file)
        }
    }
}
