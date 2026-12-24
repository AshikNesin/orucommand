import CoreGraphics

/// What WindowKit remembers about one window between actions.
public struct WindowHistory: Equatable, Sendable {
    /// Frame from before the first action of the current sequence; `restore` returns here.
    public var restoreFrame: CGRect
    /// The last action applied, if it is still in effect.
    public var lastAction: WindowAction?
    /// The frame that last action aimed for.
    public var lastTarget: CGRect?
    /// The frame the window really ended up with (apps may round or clamp).
    public var lastFrame: CGRect?
    /// Position in the ½ → ⅔ → ⅓ cycle (0, 1, 2).
    public var cycleStep: Int

    public init(restoreFrame: CGRect, lastAction: WindowAction? = nil, lastTarget: CGRect? = nil,
                lastFrame: CGRect? = nil, cycleStep: Int = 0) {
        self.restoreFrame = restoreFrame
        self.lastAction = lastAction
        self.lastTarget = lastTarget
        self.lastFrame = lastFrame
        self.cycleStep = cycleStep
    }

    /// True when `frame` is still where WindowKit last put the window, i.e. the user has not
    /// moved or resized it since.
    public func isCurrent(_ frame: CGRect) -> Bool {
        if let lastFrame, WindowLayout.approximatelyEqual(lastFrame, frame) { return true }
        if let lastTarget, WindowLayout.approximatelyEqual(lastTarget, frame) { return true }
        return false
    }
}

/// Which edge to keep when an app refuses the exact size asked for.
public struct Anchor: Equatable, Sendable {
    public enum Position: Equatable, Sendable { case min, center, max }
    /// `.min` is the left edge.
    public var horizontal: Position
    /// `.min` is the top edge (Accessibility space).
    public var vertical: Position

    public init(horizontal: Position, vertical: Position) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public static let topLeft = Anchor(horizontal: .min, vertical: .min)
    public static let center = Anchor(horizontal: .center, vertical: .center)
}

/// The result of planning an action: where the window should go and what to remember afterwards.
public struct LayoutPlan: Equatable, Sendable {
    public var action: WindowAction
    /// Target frame in Accessibility coordinates, rounded to whole points.
    public var target: CGRect
    /// Edge to keep if the app ends up with a different size.
    public var anchor: Anchor
    /// The display the window ends up on.
    public var screen: ScreenInfo
    /// Whether the window's size must change (false: position only).
    public var resizes: Bool
    /// History to store once applied (`nil` clears it). Callers should set `lastFrame` to the
    /// frame the window really ended up with.
    public var history: WindowHistory?
    /// Whether the window may be nudged back onto `screen.visibleFrame` after the app rounds or
    /// clamps its size. False for restore, which must land exactly on the saved frame even if
    /// that frame spans two displays or is larger than the visible area.
    public var keepsOnScreen: Bool = true
}

/// Pure geometry: from (action, current frame, screens, previous state) to a target frame.
/// No Accessibility, no AppKit, no side effects. All rects use Accessibility coordinates.
public enum WindowLayout {
    /// Tolerance, in points, when deciding whether a window is still where it was put.
    public static let tolerance: CGFloat = 2

    /// Fractions of the screen used by successive presses of the same half action.
    public static let cycleFractions: [CGFloat] = [1.0 / 2.0, 2.0 / 3.0, 1.0 / 3.0]

    public static func plan(
        _ action: WindowAction,
        windowFrame: CGRect,
        screens: [ScreenInfo],
        history: WindowHistory?
    ) throws -> LayoutPlan {
        guard !screens.isEmpty else { throw WindowError.noScreens }
        let source = screen(for: windowFrame, in: screens)
        let continuing = history?.isCurrent(windowFrame) ?? false
        // A new sequence starts whenever the user has moved the window since our last action.
        var next = continuing ? history! : WindowHistory(restoreFrame: windowFrame)

        switch action {
        case .restore:
            // Only while the window is still where the last action left it: once the user has
            // moved or resized it by hand, the sequence (and its restore frame) is over.
            guard let history, continuing else { throw WindowError.nothingToRestore }
            var target = history.restoreFrame.integral
            var destination = screen(for: target, in: screens)
            var exact = true
            if !screens.contains(where: { $0.frame.intersects(target) }) {
                // The display it came from has gone: bring it back on the current one, same size.
                destination = source
                target = centered(size: target.size, in: source.visibleFrame)
                exact = false
            }
            return LayoutPlan(action: action, target: target, anchor: .topLeft, screen: destination,
                              resizes: target.size != windowFrame.size, history: nil, keepsOnScreen: !exact)

        case .center:
            let target = centered(size: windowFrame.size, in: source.visibleFrame)
            next.lastAction = action
            next.lastTarget = target
            next.lastFrame = target
            next.cycleStep = 0
            return LayoutPlan(action: action, target: target, anchor: .center, screen: source,
                              resizes: false, history: next)

        case .nextDisplay, .previousDisplay:
            guard screens.count > 1 else { throw WindowError.noOtherDisplay }
            let ordered = orderedScreens(screens)
            let index = ordered.firstIndex(of: source) ?? 0
            let step = action == .nextDisplay ? 1 : -1
            let destination = ordered[(index + step + ordered.count) % ordered.count]

            if continuing, let last = next.lastAction, last.isTiling {
                // The window is still tiled: re-tile it the same way on the other display.
                let (target, anchor) = tile(last, step: next.cycleStep, in: destination.visibleFrame)
                next.lastTarget = target
                next.lastFrame = target
                return LayoutPlan(action: action, target: target, anchor: anchor, screen: destination,
                                  resizes: target.size != windowFrame.size, history: next)
            }

            let target = mapFreely(windowFrame, from: source.visibleFrame, to: destination.visibleFrame)
            next.lastAction = action
            next.lastTarget = target
            next.lastFrame = target
            next.cycleStep = 0
            return LayoutPlan(action: action, target: target, anchor: .topLeft, screen: destination,
                              resizes: target.size != windowFrame.size, history: next)

        default:
            let step: Int
            if action.cycles, continuing, next.lastAction == action {
                step = (next.cycleStep + 1) % cycleFractions.count
            } else {
                step = 0
            }
            let (target, anchor) = tile(action, step: step, in: source.visibleFrame)
            next.lastAction = action
            next.lastTarget = target
            next.lastFrame = target
            next.cycleStep = step
            return LayoutPlan(action: action, target: target, anchor: anchor, screen: source,
                              resizes: true, history: next)
        }
    }

    // MARK: - Tiling

    /// Frame and anchor for a tiling action (halves, quarters, thirds, maximise).
    /// Thirds run left to right on landscape screens and top to bottom on portrait ones.
    public static func tile(_ action: WindowAction, step: Int = 0, in visible: CGRect) -> (CGRect, Anchor) {
        let f = cycleFractions[max(0, min(step, cycleFractions.count - 1))]
        let portrait = visible.height > visible.width
        let full: ClosedRange<CGFloat> = 0...1
        let first: ClosedRange<CGFloat> = 0...0.5
        let second: ClosedRange<CGFloat> = 0.5...1

        func thirds(_ range: ClosedRange<CGFloat>) -> (ClosedRange<CGFloat>, ClosedRange<CGFloat>) {
            portrait ? (full, range) : (range, full)
        }

        let (h, v): (ClosedRange<CGFloat>, ClosedRange<CGFloat>)
        switch action {
        case .leftHalf: (h, v) = (0...f, full)
        case .rightHalf: (h, v) = ((1 - f)...1, full)
        case .topHalf: (h, v) = (full, 0...f)
        case .bottomHalf: (h, v) = (full, (1 - f)...1)
        case .topLeftQuarter: (h, v) = (first, first)
        case .topRightQuarter: (h, v) = (second, first)
        case .bottomLeftQuarter: (h, v) = (first, second)
        case .bottomRightQuarter: (h, v) = (second, second)
        case .firstThird: (h, v) = thirds(0...(1.0 / 3.0))
        case .centerThird: (h, v) = thirds((1.0 / 3.0)...(2.0 / 3.0))
        case .lastThird: (h, v) = thirds((2.0 / 3.0)...1)
        case .firstTwoThirds: (h, v) = thirds(0...(2.0 / 3.0))
        case .lastTwoThirds: (h, v) = thirds((1.0 / 3.0)...1)
        case .maximize, .center, .restore, .nextDisplay, .previousDisplay: (h, v) = (full, full)
        }
        return (portion(of: visible, h: h, v: v), Anchor(horizontal: anchor(for: h), vertical: anchor(for: v)))
    }

    /// The part of `rect` covering fractions `h` horizontally and `v` vertically (from the top).
    /// Edges are rounded individually so neighbouring tiles share an edge with no gap or overlap.
    static func portion(of rect: CGRect, h: ClosedRange<CGFloat>, v: ClosedRange<CGFloat>) -> CGRect {
        let x0 = (rect.minX + rect.width * h.lowerBound).rounded()
        let x1 = (rect.minX + rect.width * h.upperBound).rounded()
        let y0 = (rect.minY + rect.height * v.lowerBound).rounded()
        let y1 = (rect.minY + rect.height * v.upperBound).rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func anchor(for range: ClosedRange<CGFloat>) -> Anchor.Position {
        if range.lowerBound <= 0 { return .min }
        if range.upperBound >= 1 { return .max }
        return .center
    }

    // MARK: - Moving

    /// `size` centred in `visible`. If the window is taller or wider than the visible area,
    /// its top-left stays inside so the title bar remains reachable.
    public static func centered(size: CGSize, in visible: CGRect) -> CGRect {
        var x = (visible.midX - size.width / 2).rounded()
        var y = (visible.midY - size.height / 2).rounded()
        x = max(x, visible.minX)
        y = max(y, visible.minY)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Moves a window that is not tiled to another display: same size (shrunk only if it does
    /// not fit), and the same relative position within the free space around it, so a window
    /// touching the left edge stays there, a centred one stays centred, and so on.
    public static func mapFreely(_ frame: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        let width = min(frame.width, destination.width)
        let height = min(frame.height, destination.height)

        func ratio(_ offset: CGFloat, _ slack: CGFloat) -> CGFloat {
            slack > 0 ? min(max(offset / slack, 0), 1) : 0
        }
        let rx = ratio(frame.minX - source.minX, source.width - frame.width)
        let ry = ratio(frame.minY - source.minY, source.height - frame.height)
        let x = (destination.minX + rx * (destination.width - width)).rounded()
        let y = (destination.minY + ry * (destination.height - height)).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Where to put a window whose app gave it `size` instead of `target.size`: keep the anchored
    /// edge (or centre) of the target, then keep the window inside `visible` where it fits.
    public static func anchored(size: CGSize, to target: CGRect, anchor: Anchor, within visible: CGRect) -> CGRect {
        func place(_ pos: Anchor.Position, _ lo: CGFloat, _ hi: CGFloat, _ length: CGFloat,
                   _ vLo: CGFloat, _ vHi: CGFloat) -> CGFloat {
            var p: CGFloat
            switch pos {
            case .min: p = lo
            case .max: p = hi - length
            case .center: p = (lo + hi) / 2 - length / 2
            }
            if length <= vHi - vLo {
                p = min(max(p, vLo), vHi - length)
            } else {
                p = vLo
            }
            return p.rounded()
        }
        let x = place(anchor.horizontal, target.minX, target.maxX, size.width, visible.minX, visible.maxX)
        let y = place(anchor.vertical, target.minY, target.maxY, size.height, visible.minY, visible.maxY)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // MARK: - Screens

    /// The screen showing most of the window; if none does, the one whose centre is nearest.
    public static func screen(for frame: CGRect, in screens: [ScreenInfo]) -> ScreenInfo {
        var best: ScreenInfo?
        var bestArea: CGFloat = 0
        for s in screens {
            let i = s.frame.intersection(frame)
            let area = i.isNull ? 0 : i.width * i.height
            if area > bestArea {
                bestArea = area
                best = s
            }
        }
        if let best { return best }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return screens.min(by: { distance($0.frame, center) < distance($1.frame, center) })!
    }

    /// Displays in "next display" order: left to right, then top to bottom.
    public static func orderedScreens(_ screens: [ScreenInfo]) -> [ScreenInfo] {
        screens.sorted { a, b in
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
            return a.id < b.id
        }
    }

    static func distance(_ rect: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return dx * dx + dy * dy
    }

    public static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = tolerance) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

extension WindowAction {
    /// Actions that place the window in a region of the screen.
    var isTiling: Bool {
        switch self {
        case .center, .restore, .nextDisplay, .previousDisplay: return false
        default: return true
        }
    }
}
