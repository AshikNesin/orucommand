/// A key plus modifiers, described without any UI framework so the app can hand it to
/// the Carbon hotkey API (`RegisterEventHotKey`) or show it in a shortcut recorder.
public struct WindowShortcut: Hashable, Sendable, Codable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// ⌃⌥⇧⌘, the "Hyper" key that OruKey produces.
        public static let hyper: Modifiers = [.control, .option, .shift, .command]

        /// Carbon modifier mask for `RegisterEventHotKey` (cmdKey, shiftKey, optionKey, controlKey).
        public var carbonFlags: UInt32 {
            var flags: UInt32 = 0
            if contains(.command) { flags |= 0x0100 }  // cmdKey
            if contains(.shift) { flags |= 0x0200 }    // shiftKey
            if contains(.option) { flags |= 0x0800 }   // optionKey
            if contains(.control) { flags |= 0x1000 }  // controlKey
            return flags
        }

        /// Symbols in the order macOS menus show them: ⌃⌥⇧⌘.
        public var symbols: String {
            var s = ""
            if contains(.control) { s += "⌃" }
            if contains(.option) { s += "⌥" }
            if contains(.shift) { s += "⇧" }
            if contains(.command) { s += "⌘" }
            return s
        }
    }

    /// The keys WindowKit's default shortcuts use. `keyCode` is the Carbon virtual key code
    /// (`kVK_*`), which names a physical key position (ANSI layout for letters).
    public enum Key: String, Hashable, Sendable, Codable, CaseIterable {
        case leftArrow, rightArrow, upArrow, downArrow
        case returnKey, delete
        case leftBracket, rightBracket
        case c, d, e, f, g, i, j, k, t, u

        public var keyCode: UInt16 {
            switch self {
            case .leftArrow: return 0x7B     // kVK_LeftArrow
            case .rightArrow: return 0x7C    // kVK_RightArrow
            case .downArrow: return 0x7D     // kVK_DownArrow
            case .upArrow: return 0x7E       // kVK_UpArrow
            case .returnKey: return 0x24     // kVK_Return
            case .delete: return 0x33        // kVK_Delete (backspace)
            case .leftBracket: return 0x21   // kVK_ANSI_LeftBracket
            case .rightBracket: return 0x1E  // kVK_ANSI_RightBracket
            case .c: return 0x08
            case .d: return 0x02
            case .e: return 0x0E
            case .f: return 0x03
            case .g: return 0x05
            case .i: return 0x22
            case .j: return 0x26
            case .k: return 0x28
            case .t: return 0x11
            case .u: return 0x20
            }
        }

        /// Label for display (ANSI layout).
        public var symbol: String {
            switch self {
            case .leftArrow: return "←"
            case .rightArrow: return "→"
            case .upArrow: return "↑"
            case .downArrow: return "↓"
            case .returnKey: return "↩"
            case .delete: return "⌫"
            case .leftBracket: return "["
            case .rightBracket: return "]"
            default: return rawValue.uppercased()
            }
        }
    }

    public var key: Key
    public var modifiers: Modifiers

    public init(key: Key, modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    public static func hyper(_ key: Key) -> WindowShortcut { WindowShortcut(key: key, modifiers: .hyper) }

    public var keyCode: UInt16 { key.keyCode }
    public var carbonModifiers: UInt32 { modifiers.carbonFlags }

    /// For example "⌃⌥⇧⌘←".
    public var description: String { modifiers.symbols + key.symbol }
}
