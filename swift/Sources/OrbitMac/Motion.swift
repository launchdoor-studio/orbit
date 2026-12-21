import AppKit
import QuartzCore

/// orbit's motion: short, eased, interruptible, and none at all when the
/// system asks for reduced motion.
///
/// Terminals never resize frame by frame (each step would make the shell
/// redraw): they take their new size at once, and a swatch of the window's
/// ground opens or closes over them.
@MainActor
enum Motion {
    static let duration: TimeInterval = 0.2
    /// Fast out, gently in: a spring's feel without its overshoot.
    static let curve = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)

    static var enabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Runs `changes` animated (through views' animators), or at once.
    static func animate(_ changes: () -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard enabled else {
            changes()
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = curve
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: { @Sendable in
            guard let completion else { return }
            MainActor.assumeIsolated { completion() }
        })
    }

    /// A swatch of `color` over `frame` that shrinks away to `end`.
    static func wipe(in view: NSView, from frame: NSRect, to end: NSRect, color: NSColor) {
        guard enabled, frame.width > 0, frame.height > 0 else { return }
        let swatch = MotionSwatch(frame: frame)
        swatch.color = color
        view.addSubview(swatch, positioned: .above, relativeTo: nil)
        animate({ swatch.animator().frame = end }, completion: { swatch.removeFromSuperview() })
    }

    /// A quick cross-fade of everything `view` shows.
    static func fade(_ view: NSView) {
        guard enabled, let layer = view.layer else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration * 0.8
        transition.timingFunction = curve
        layer.add(transition, forKey: "orbit.fade")
    }
}

/// The ground-coloured swatch a wipe moves. Clicks go through it.
final class MotionSwatch: NSView {
    var color: NSColor = .black {
        didSet { layer?.backgroundColor = color.cgColor }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
