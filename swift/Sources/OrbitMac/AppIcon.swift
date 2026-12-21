import AppKit

/// orbit's icon, drawn from `orbit-logo.png`.
///
/// The logo is a full-bleed square. Drawn as given it would show as a
/// hard-edged square beside icons that follow Apple's grid, so it is clipped
/// to that grid's rounded square first. `scripts/bundle-orbit.sh` clips the
/// bundle's `.icns` the same way, so the icon keeps its shape when orbit quits.
@MainActor
public enum AppIcon {
    /// Apple's macOS icon grid: an 824-point rounded square, centred on a
    /// 1024-point canvas, with corners about 22% of its side.
    nonisolated static let canvas: CGFloat = 1024
    nonisolated static let shape: CGFloat = 824
    nonisolated static let corner: CGFloat = 185.4

    public static let logo: NSImage? = Bundle.module
        .url(forResource: "orbit-logo", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    /// The logo on Apple's icon grid, transparent around the rounded square.
    public static let image: NSImage? = logo.map(clipped)

    nonisolated static func clipped(_ logo: NSImage) -> NSImage {
        NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { _ in
            let inset = (canvas - shape) / 2
            let rect = NSRect(x: inset, y: inset, width: shape, height: shape)
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).addClip()
            logo.draw(in: rect)
            return true
        }
    }

    /// Run outside a bundle (`swift run`), macOS has no icon for orbit and
    /// shows a generic one in the Dock. Give it the logo instead.
    public static func applyIfUnbundled() {
        guard Bundle.main.bundleURL.pathExtension != "app", let image else { return }
        NSApplication.shared.applicationIconImage = image
    }
}
