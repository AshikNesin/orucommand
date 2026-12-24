import Foundation

public struct KeyModifiers: OptionSet, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1)
    public static let option = KeyModifiers(rawValue: 2)
    public static let shift = KeyModifiers(rawValue: 4)
    public static let command = KeyModifiers(rawValue: 8)
    /// The Hyper key from OruKey: all four held together.
    public static let hyper: KeyModifiers = [.control, .option, .shift, .command]

    /// In the order macOS writes them: ⌃⌥⇧⌘.
    public var symbols: String {
        var text = ""
        if contains(.control) { text += "⌃" }
        if contains(.option) { text += "⌥" }
        if contains(.shift) { text += "⇧" }
        if contains(.command) { text += "⌘" }
        return text
    }
}

/// One key with modifiers, by hardware key code so it doesn't depend on the keyboard layout.
public struct KeyCombo: Hashable {
    public var keyCode: UInt16
    public var modifiers: KeyModifiers

    public init(_ keyCode: UInt16, _ modifiers: KeyModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Set by the app to name letter keys from the current keyboard layout. Falls back to US.
    public static var layoutKeyName: ((UInt16) -> String?)?

    public var keyName: String {
        if let special = Key.specialNames[keyCode] { return special }
        if let name = KeyCombo.layoutKeyName?(keyCode), !name.isEmpty { return name }
        return Key.usNames[keyCode] ?? "Key \(keyCode)"
    }

    /// The keys to show, one per keycap: ["⌥", "Space"].
    public var keycaps: [String] { modifiers.symbols.map(String.init) + [keyName] }
    public var display: String { modifiers.symbols + keyName }

    public var stored: String { "\(modifiers.rawValue):\(keyCode)" }

    public init?(stored: String) {
        let parts = stored.split(separator: ":")
        guard parts.count == 2, let modifiers = UInt8(parts[0]), let keyCode = UInt16(parts[1]) else { return nil }
        self.init(keyCode, KeyModifiers(rawValue: modifiers))
    }
}

public enum Key {
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let enter: UInt16 = 76
    public static let forwardDelete: UInt16 = 117
    public static let left: UInt16 = 123
    public static let right: UInt16 = 124
    public static let down: UInt16 = 125
    public static let up: UInt16 = 126
    public static let comma: UInt16 = 43
    public static let p: UInt16 = 35
    public static let k: UInt16 = 40
    public static let c: UInt16 = 8
    public static let f: UInt16 = 3
    public static let m: UInt16 = 46
    /// The number row, 1 to 9.
    public static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    static let specialNames: [UInt16: String] = {
        var names: [UInt16: String] = [
            36: "↩", 76: "⌅", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        ]
        for (index, code) in functionKeys.enumerated() { names[code] = "F\(index + 1)" }
        return names
    }()

    static let usNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
        12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
        22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
        32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
        43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
    ]

    /// The key that types a character on a US keyboard. For tests and measurements.
    public static func usKeyCode(for character: String) -> UInt16? {
        if character == " " { return space }
        return usNames.first { $0.value == character.uppercased() }?.key
    }

    /// Keys that never type a character, so they can be a shortcut with no modifier.
    static func isNonTyping(_ keyCode: UInt16) -> Bool {
        functionKeys.contains(keyCode) || [returnKey, enter, tab, escape, left, right, down, up,
                                           115, 119, 116, 121, forwardDelete].contains(keyCode)
    }
}

/// One entry in Settings → Shortcuts. Features add theirs to `ShortcutRegistry` at launch.
public struct ShortcutDefinition {
    public enum Scope { case global, panel }
    public enum Kind {
        /// One combination.
        case single
        /// The combination is for row 1; rows 2 to 9 use the same modifiers with their digit.
        case rowPicker
    }

    public let id: String
    public let title: String
    public let group: String
    public let scope: Scope
    public let kind: Kind
    public let defaultCombo: KeyCombo?
    /// Fixed shortcuts (↑ ↓ ↩ Esc) are listed and take part in clash checks but can't be changed.
    public let isFixed: Bool

    public init(id: String, title: String, group: String, scope: Scope, kind: Kind = .single,
                defaultCombo: KeyCombo?, isFixed: Bool = false) {
        self.id = id
        self.title = title
        self.group = group
        self.scope = scope
        self.kind = kind
        self.defaultCombo = defaultCombo
        self.isFixed = isFixed
    }
}

public protocol ShortcutStorage: AnyObject {
    /// Saved changes by shortcut id. An empty string means "turned off".
    func loadShortcuts() -> [String: String]
    func saveShortcuts(_ overrides: [String: String])
}

public enum ShortcutProblem: Equatable {
    case needsModifier
    case needsCommandOptionOrControl

    public var message: String {
        switch self {
        case .needsModifier: return "Add ⌘, ⌥ or ⌃, so it doesn't get in the way of typing."
        case .needsCommandOptionOrControl: return "A global shortcut needs ⌘, ⌥ or ⌃."
        }
    }
}

/// Every keyboard shortcut in the app, global and inside the panel, with the user's changes.
public final class ShortcutRegistry {
    public private(set) var definitions: [ShortcutDefinition] = []
    private var byID: [String: ShortcutDefinition] = [:]
    private var overrides: [String: String]
    private let storage: ShortcutStorage
    private var observers: [() -> Void] = []
    private var panelLookup: [KeyCombo: (id: String, row: Int?)]?

    public init(storage: ShortcutStorage) {
        self.storage = storage
        overrides = storage.loadShortcuts()
    }

    public func register(_ new: [ShortcutDefinition]) {
        for definition in new where byID[definition.id] == nil {
            definitions.append(definition)
            byID[definition.id] = definition
        }
        panelLookup = nil
    }

    public func definition(_ id: String) -> ShortcutDefinition? { byID[id] }

    public func observe(_ change: @escaping () -> Void) { observers.append(change) }

    public func combo(for id: String) -> KeyCombo? {
        guard let definition = byID[id] else { return nil }
        if !definition.isFixed, let stored = overrides[id] { return KeyCombo(stored: stored) }
        return definition.defaultCombo
    }

    public func isChanged(_ id: String) -> Bool {
        guard let stored = overrides[id], let definition = byID[id] else { return false }
        return KeyCombo(stored: stored) != definition.defaultCombo
    }

    public var hasChanges: Bool { definitions.contains { isChanged($0.id) } }

    /// Sets a shortcut, or turns it off with nil.
    public func set(_ combo: KeyCombo?, for id: String) {
        guard let definition = byID[id], !definition.isFixed else { return }
        if combo == definition.defaultCombo { overrides[id] = nil } else { overrides[id] = combo?.stored ?? "" }
        changed()
    }

    public func reset(_ id: String) {
        overrides[id] = nil
        changed()
    }

    public func resetAll() {
        overrides = [:]
        changed()
    }

    private func changed() {
        panelLookup = nil
        storage.saveShortcuts(overrides)
        observers.forEach { $0() }
    }

    /// Whether a combination is usable for this shortcut at all.
    public func problem(with combo: KeyCombo, for id: String) -> ShortcutProblem? {
        guard let definition = byID[id] else { return nil }
        let strong: KeyModifiers = [.command, .option, .control]
        if !combo.modifiers.isDisjoint(with: strong) { return nil }
        switch definition.scope {
        case .global:
            return Key.functionKeys.contains(combo.keyCode) ? nil : .needsCommandOptionOrControl
        case .panel:
            if definition.kind == .rowPicker { return .needsModifier }
            return Key.isNonTyping(combo.keyCode) ? nil : .needsModifier
        }
    }

    /// Every combination a shortcut answers to (nine for a row picker).
    public func combos(for id: String) -> [KeyCombo] {
        guard let definition = byID[id], let combo = combo(for: id) else { return [] }
        switch definition.kind {
        case .single: return [combo]
        case .rowPicker: return Key.digits.map { KeyCombo($0, combo.modifiers) }
        }
    }

    /// For each shortcut that shares a combination with another, the ones it clashes with.
    /// A global shortcut fires everywhere, the panel included, so scope doesn't separate them.
    public func clashes() -> [String: [String]] {
        var owners: [KeyCombo: [String]] = [:]
        for definition in definitions {
            for combo in combos(for: definition.id) { owners[combo, default: []].append(definition.id) }
        }
        var result: [String: [String]] = [:]
        for ids in owners.values where ids.count > 1 {
            for id in ids {
                for other in ids where other != id && result[id]?.contains(other) != true {
                    result[id, default: []].append(other)
                }
            }
        }
        return result
    }

    /// The panel shortcut for a key press, with the row number for a row picker.
    public func panelShortcut(for combo: KeyCombo) -> (id: String, row: Int?)? {
        if panelLookup == nil {
            var lookup: [KeyCombo: (id: String, row: Int?)] = [:]
            for definition in definitions where definition.scope == .panel {
                let all = combos(for: definition.id)
                for (index, each) in all.enumerated() where lookup[each] == nil {
                    lookup[each] = (definition.id, definition.kind == .rowPicker ? index : nil)
                }
            }
            panelLookup = lookup
        }
        return panelLookup?[combo]
    }

    public var globalShortcuts: [(id: String, combo: KeyCombo)] {
        definitions.filter { $0.scope == .global }.compactMap { definition in
            combo(for: definition.id).map { (definition.id, $0) }
        }
    }

    /// Combinations macOS itself uses by default. Using one works only after the user turns the
    /// system's off, so Settings mentions it.
    public static func systemUse(of combo: KeyCombo) -> String? {
        let known: [KeyCombo: String] = [
            KeyCombo(Key.space, .command): "Spotlight",
            KeyCombo(Key.space, [.command, .option]): "Finder search",
            KeyCombo(Key.space, .control): "switching input sources",
            KeyCombo(Key.space, [.control, .command]): "the emoji picker",
            KeyCombo(Key.tab, .command): "switching apps",
            KeyCombo(12, .command): "quitting the front app",
            KeyCombo(20, [.command, .shift]): "screenshots",
            KeyCombo(21, [.command, .shift]): "screenshots",
            KeyCombo(23, [.command, .shift]): "screenshots",
        ]
        return known[combo]
    }
}
