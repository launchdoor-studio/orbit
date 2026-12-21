import Foundation

/// A tab's panes: one terminal, or a split of two smaller pane trees.
///
/// Splits nest, so a tab can be cut into any arrangement. Every change
/// returns a new tree; the window draws whatever tree it holds.
public indirect enum PaneTree: Equatable, Sendable {
    case pane(Pane)
    case split(Split)

    public struct Pane: Codable, Equatable, Sendable {
        public var session: String
        public var workingDirectory: String?
        public var title: String?
        public init(session: String, workingDirectory: String? = nil, title: String? = nil) {
            self.session = session
            self.workingDirectory = workingDirectory
            self.title = title
        }
    }

    public struct Split: Equatable, Sendable {
        public var axis: Axis
        /// The first child's share of the space, 0.1–0.9.
        public var ratio: Double
        public var first: PaneTree
        public var second: PaneTree
        public init(axis: Axis, ratio: Double = 0.5, first: PaneTree, second: PaneTree) {
            self.axis = axis
            self.ratio = ratio
            self.first = first
            self.second = second
        }
    }

    /// `row`: side by side, split by a vertical line. `column`: stacked.
    public enum Axis: String, Codable, Sendable { case row, column }

    public enum Direction: Sendable { case left, right, up, down }

    public static let ratios: ClosedRange<Double> = 0.1...0.9

    // MARK: Reading

    /// Every pane, left to right and top to bottom.
    public var panes: [Pane] {
        switch self {
        case let .pane(pane): [pane]
        case let .split(split): split.first.panes + split.second.panes
        }
    }

    public var sessions: [String] { panes.map(\.session) }

    public func pane(_ session: String) -> Pane? { panes.first { $0.session == session } }

    /// Where each pane goes in `frame`, with `gap` points between panes.
    public func frames(in frame: Frame, gap: Double = 0) -> [String: Frame] {
        switch self {
        case let .pane(pane):
            return [pane.session: frame]
        case let .split(split):
            let (a, b) = split.divide(frame, gap: gap)
            return split.first.frames(in: a, gap: gap).merging(split.second.frames(in: b, gap: gap)) { $1 }
        }
    }

    /// The lines between panes: which split each belongs to (as a path of
    /// first/second steps from the root), its axis, and the space it divides.
    public func dividers(in frame: Frame, gap: Double = 0, path: [Bool] = []) -> [Divider] {
        guard case let .split(split) = self else { return [] }
        let (a, b) = split.divide(frame, gap: gap)
        let line = Divider(path: path, axis: split.axis, region: frame,
                           position: split.axis == .row ? a.x + a.width + gap / 2 : a.y + a.height + gap / 2)
        return [line] + split.first.dividers(in: a, gap: gap, path: path + [false])
            + split.second.dividers(in: b, gap: gap, path: path + [true])
    }

    public struct Divider: Equatable, Sendable {
        public var path: [Bool]
        public var axis: Axis
        /// The area the split covers.
        public var region: Frame
        /// The line's centre: an x for a row, a y for a column.
        public var position: Double
    }

    /// The split a pane sits in directly: its axis, and whether the pane is
    /// the second (right or lower) side. Nil for a lone pane.
    public func side(of session: String) -> (axis: Axis, second: Bool)? {
        guard case let .split(split) = self else { return nil }
        if case let .pane(pane) = split.first, pane.session == session { return (split.axis, false) }
        if case let .pane(pane) = split.second, pane.session == session { return (split.axis, true) }
        return split.first.side(of: session) ?? split.second.side(of: session)
    }

    // MARK: Changing

    /// Splits a pane in two; the new pane goes right of or below it.
    public func splitting(_ session: String, axis: Axis, with new: Pane) -> PaneTree {
        switch self {
        case let .pane(pane) where pane.session == session:
            return .split(Split(axis: axis, first: self, second: .pane(new)))
        case .pane:
            return self
        case var .split(split):
            split.first = split.first.splitting(session, axis: axis, with: new)
            split.second = split.second.splitting(session, axis: axis, with: new)
            return .split(split)
        }
    }

    /// Without a pane: its sibling takes its place. Nil if it was the last.
    public func removing(_ session: String) -> PaneTree? {
        switch self {
        case let .pane(pane):
            return pane.session == session ? nil : self
        case var .split(split):
            let first = split.first.removing(session)
            let second = split.second.removing(session)
            guard let first else { return second }
            guard let second else { return first }
            split.first = first
            split.second = second
            return .split(split)
        }
    }

    /// Changes one pane's details (its folder, its title).
    public func updating(_ session: String, _ change: (inout Pane) -> Void) -> PaneTree {
        switch self {
        case var .pane(pane):
            if pane.session == session { change(&pane) }
            return .pane(pane)
        case var .split(split):
            split.first = split.first.updating(session, change)
            split.second = split.second.updating(session, change)
            return .split(split)
        }
    }

    /// Sets the ratio of the split at `path`.
    public func withRatio(_ ratio: Double, at path: [Bool]) -> PaneTree {
        guard case var .split(split) = self else { return self }
        if let step = path.first {
            if step {
                split.second = split.second.withRatio(ratio, at: Array(path.dropFirst()))
            } else {
                split.first = split.first.withRatio(ratio, at: Array(path.dropFirst()))
            }
        } else {
            split.ratio = min(max(ratio, Self.ratios.lowerBound), Self.ratios.upperBound)
        }
        return .split(split)
    }

    /// Every split back to an even share.
    public var equalized: PaneTree {
        guard case var .split(split) = self else { return self }
        split.ratio = 0.5
        split.first = split.first.equalized
        split.second = split.second.equalized
        return .split(split)
    }

    // MARK: Moving around

    /// The pane next to `session` in a direction: of those beyond its edge
    /// that share some of its span, the nearest, then the most overlapping.
    public func neighbor(of session: String, toward direction: Direction, in frame: Frame) -> String? {
        let frames = frames(in: frame)
        guard let from = frames[session] else { return nil }
        let epsilon = 0.5
        let candidates = frames.compactMap { id, other -> (String, Double, Double)? in
            guard id != session else { return nil }
            let distance: Double
            let overlap: Double
            switch direction {
            case .left: distance = from.x - (other.x + other.width)
            case .right: distance = other.x - (from.x + from.width)
            case .up: distance = from.y - (other.y + other.height)
            case .down: distance = other.y - (from.y + from.height)
            }
            switch direction {
            case .left, .right:
                overlap = min(from.y + from.height, other.y + other.height) - max(from.y, other.y)
            case .up, .down:
                overlap = min(from.x + from.width, other.x + other.width) - max(from.x, other.x)
            }
            guard distance >= -epsilon, overlap > epsilon else { return nil }
            return (id, distance, overlap)
        }
        // Nearest, then most overlapping, then first in reading order.
        let order = Dictionary(uniqueKeysWithValues: sessions.enumerated().map { ($1, $0) })
        return candidates.min { a, b in
            if abs(a.1 - b.1) > epsilon { return a.1 < b.1 }
            if abs(a.2 - b.2) > epsilon { return a.2 > b.2 }
            return order[a.0, default: 0] < order[b.0, default: 0]
        }?.0
    }

    /// Moves the divider nearest `session` that runs across `direction`
    /// by `points`: right and down grow the first side.
    public func movingDivider(near session: String, toward direction: Direction, by points: Double,
                              in frame: Frame) -> PaneTree {
        let axis: Axis = direction == .left || direction == .right ? .row : .column
        let sign: Double = direction == .right || direction == .down ? 1 : -1
        // The innermost split of the right axis that holds this pane.
        guard let path = path(to: session, splitAxis: axis) else { return self }
        guard let divider = dividers(in: frame).first(where: { $0.path == path }) else { return self }
        let size = axis == .row ? divider.region.width : divider.region.height
        guard size > 0, case let .split(split)? = subtree(at: path) else { return self }
        return withRatio(split.ratio + sign * points / size, at: path)
    }

    private func subtree(at path: [Bool]) -> PaneTree? {
        guard let step = path.first else { return self }
        guard case let .split(split) = self else { return nil }
        return (step ? split.second : split.first).subtree(at: Array(path.dropFirst()))
    }

    /// The path to the innermost split of `axis` containing `session`.
    private func path(to session: String, splitAxis axis: Axis, prefix: [Bool] = []) -> [Bool]? {
        guard case let .split(split) = self else { return nil }
        let side: Bool
        if split.first.sessions.contains(session) {
            side = false
        } else if split.second.sessions.contains(session) {
            side = true
        } else {
            return nil
        }
        let child = side ? split.second : split.first
        if let deeper = child.path(to: session, splitAxis: axis, prefix: prefix + [side]) { return deeper }
        return split.axis == axis ? prefix : nil
    }
}

extension PaneTree.Split {
    /// The two children's frames.
    func divide(_ frame: Frame, gap: Double) -> (Frame, Frame) {
        switch axis {
        case .row:
            let first = ((frame.width - gap) * ratio).rounded()
            return (Frame(x: frame.x, y: frame.y, width: first, height: frame.height),
                    Frame(x: frame.x + first + gap, y: frame.y, width: frame.width - first - gap, height: frame.height))
        case .column:
            let first = ((frame.height - gap) * ratio).rounded()
            return (Frame(x: frame.x, y: frame.y, width: frame.width, height: first),
                    Frame(x: frame.x, y: frame.y + first + gap, width: frame.width, height: frame.height - first - gap))
        }
    }
}

// Saved as {"session": …} for a pane, {"axis", "ratio", "first", "second"}
// for a split.
extension PaneTree: Codable {
    private enum Keys: String, CodingKey { case axis, ratio, first, second }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if let axis = try container.decodeIfPresent(Axis.self, forKey: .axis) {
            let ratio = try container.decodeIfPresent(Double.self, forKey: .ratio) ?? 0.5
            self = .split(Split(axis: axis, ratio: min(max(ratio, Self.ratios.lowerBound), Self.ratios.upperBound),
                                first: try container.decode(PaneTree.self, forKey: .first),
                                second: try container.decode(PaneTree.self, forKey: .second)))
        } else {
            self = .pane(try Pane(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case let .pane(pane):
            try pane.encode(to: encoder)
        case let .split(split):
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(split.axis, forKey: .axis)
            try container.encode(split.ratio, forKey: .ratio)
            try container.encode(split.first, forKey: .first)
            try container.encode(split.second, forKey: .second)
        }
    }
}
