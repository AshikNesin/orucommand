import CoreGraphics

/// Every window action WindowKit can perform.
///
/// `rawValue` (also `id`) is a stable identifier suitable for persisting shortcut bindings
/// and naming panel commands. Never rename an existing raw value.
public enum WindowAction: String, CaseIterable, Identifiable, Sendable, Codable {
    case leftHalf = "left-half"
    case rightHalf = "right-half"
    case topHalf = "top-half"
    case bottomHalf = "bottom-half"

    case topLeftQuarter = "top-left-quarter"
    case topRightQuarter = "top-right-quarter"
    case bottomLeftQuarter = "bottom-left-quarter"
    case bottomRightQuarter = "bottom-right-quarter"

    case firstThird = "first-third"
    case centerThird = "center-third"
    case lastThird = "last-third"
    case firstTwoThirds = "first-two-thirds"
    case lastTwoThirds = "last-two-thirds"

    case maximize = "maximize"
    case center = "center"
    case restore = "restore"

    case nextDisplay = "next-display"
    case previousDisplay = "previous-display"

    public var id: String { rawValue }

    /// Human-readable name for the command list and the shortcut settings.
    public var displayName: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeftQuarter: return "Top Left Quarter"
        case .topRightQuarter: return "Top Right Quarter"
        case .bottomLeftQuarter: return "Bottom Left Quarter"
        case .bottomRightQuarter: return "Bottom Right Quarter"
        case .firstThird: return "Left Third"
        case .centerThird: return "Centre Third"
        case .lastThird: return "Right Third"
        case .firstTwoThirds: return "Left Two Thirds"
        case .lastTwoThirds: return "Right Two Thirds"
        case .maximize: return "Maximise"
        case .center: return "Centre"
        case .restore: return "Restore"
        case .nextDisplay: return "Move to Next Display"
        case .previousDisplay: return "Move to Previous Display"
        }
    }

    /// Extra search terms the launcher can match against (spelling variants, synonyms).
    public var keywords: [String] {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return ["window", "half", "snap", "tile"]
        case .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter:
            return ["window", "quarter", "corner", "tile"]
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds:
            return ["window", "third", "center", "tile"]
        case .maximize: return ["window", "maximize", "fill", "zoom", "full"]
        case .center: return ["window", "center", "middle"]
        case .restore: return ["window", "undo", "previous", "reset"]
        case .nextDisplay, .previousDisplay: return ["window", "monitor", "screen", "display", "move"]
        }
    }

    /// Suggested default global shortcut. All use Hyper (⌃⌥⇧⌘). The app may let users change them.
    public var defaultShortcut: WindowShortcut {
        switch self {
        case .leftHalf: return .hyper(.leftArrow)
        case .rightHalf: return .hyper(.rightArrow)
        case .topHalf: return .hyper(.upArrow)
        case .bottomHalf: return .hyper(.downArrow)
        case .topLeftQuarter: return .hyper(.u)
        case .topRightQuarter: return .hyper(.i)
        case .bottomLeftQuarter: return .hyper(.j)
        case .bottomRightQuarter: return .hyper(.k)
        case .firstThird: return .hyper(.d)
        case .centerThird: return .hyper(.f)
        case .lastThird: return .hyper(.g)
        case .firstTwoThirds: return .hyper(.e)
        case .lastTwoThirds: return .hyper(.t)
        case .maximize: return .hyper(.returnKey)
        case .center: return .hyper(.c)
        case .restore: return .hyper(.delete)
        case .nextDisplay: return .hyper(.rightBracket)
        case .previousDisplay: return .hyper(.leftBracket)
        }
    }

    /// Whether repeating this action cycles ½ → ⅔ → ⅓.
    public var cycles: Bool {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return true
        default: return false
        }
    }

    /// Whether the action changes the window's size (as opposed to only moving it).
    /// Display moves resize only when the window does not fit the destination.
    public var resizes: Bool {
        switch self {
        case .center, .nextDisplay, .previousDisplay: return false
        default: return true
        }
    }
}

/// One entry of the catalogue the app shows and binds.
public struct WindowActionDescriptor: Identifiable, Hashable, Sendable {
    public let action: WindowAction
    public var id: String { action.id }
    public var displayName: String { action.displayName }
    public var keywords: [String] { action.keywords }
    public var defaultShortcut: WindowShortcut { action.defaultShortcut }
}

public extension WindowAction {
    /// Every action in display order, with its id, name and suggested default shortcut.
    static var catalogue: [WindowActionDescriptor] { allCases.map { WindowActionDescriptor(action: $0) } }

    /// Look up an action by its stable id. Returns nil for unknown ids.
    init?(id: String) { self.init(rawValue: id) }
}
