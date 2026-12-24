import AppKit
import Carbon.HIToolbox
import OruCommandCore

/// Global shortcuts through the Carbon hot key API, which needs no permission. It follows the
/// `ShortcutRegistry`: whatever is registered there with global scope becomes a system-wide key.
final class HotKeyCenter {
    private let registry: ShortcutRegistry
    private var handlers: [String: () -> Void] = [:]
    private var references: [EventHotKeyRef] = []
    private var idsByNumber: [UInt32: String] = [:]
    private var eventHandler: EventHandlerRef?
    /// Shortcuts macOS refused to register, usually because another app holds them exclusively.
    private(set) var failed: Set<String> = []
    /// When the last hot key was pressed, on the `ProcessInfo.systemUptime` clock.
    private(set) var lastPressTime: TimeInterval = 0

    /// While true, nothing is registered. The shortcut recorder turns this on so that it can
    /// record a combination that is currently one of ours.
    var isPaused = false { didSet { if isPaused != oldValue { apply() } } }

    /// Global shortcuts this returns false for are left unregistered.
    var isEnabled: (String) -> Bool = { _ in true }

    private static let signature: OSType = 0x4F727543 // "OruC"

    init(registry: ShortcutRegistry) {
        self.registry = registry
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue().pressed(id.id, at: GetEventTime(event))
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        registry.observe { [weak self] in self?.apply() }
    }

    /// Sets what a global shortcut does. Call `apply()` after adding handlers.
    func on(_ id: String, _ handler: @escaping () -> Void) { handlers[id] = handler }

    func apply() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        idsByNumber.removeAll()
        failed.removeAll()
        guard !isPaused else { return }

        var number: UInt32 = 1
        for (id, combo) in registry.globalShortcuts where handlers[id] != nil && isEnabled(id) {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(combo.keyCode), HotKeyCenter.carbonModifiers(combo.modifiers),
                                             EventHotKeyID(signature: HotKeyCenter.signature, id: number),
                                             GetEventDispatcherTarget(), 0, &reference)
            if status == noErr, let reference {
                references.append(reference)
                idsByNumber[number] = id
            } else {
                failed.insert(id)
            }
            number += 1
        }
    }

    private func pressed(_ number: UInt32, at time: EventTime) {
        lastPressTime = time
        guard let id = idsByNumber[number] else { return }
        handlers[id]?()
    }

    /// Runs a global shortcut as if its keys were pressed now. For the budgets run and tests.
    func simulatePress(_ id: String) {
        lastPressTime = ProcessInfo.processInfo.systemUptime
        guard isEnabled(id) else { return }
        handlers[id]?()
    }

    static func carbonModifiers(_ modifiers: KeyModifiers) -> UInt32 {
        var carbon = 0
        if modifiers.contains(.command) { carbon |= cmdKey }
        if modifiers.contains(.option) { carbon |= optionKey }
        if modifiers.contains(.control) { carbon |= controlKey }
        if modifiers.contains(.shift) { carbon |= shiftKey }
        return UInt32(carbon)
    }
}

extension KeyCombo {
    /// The combination of a key-down event.
    init(event: NSEvent) {
        self.init(event.keyCode, KeyModifiers(event.modifierFlags))
    }

    /// Names keys from the current keyboard layout, so a French layout shows "A" where it has A.
    static func installLayoutNames() {
        KeyCombo.layoutKeyName = { keyCode in
            guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = data.withUnsafeBytes { bytes -> OSStatus in
                guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
                return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                      OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
            }
            guard status == noErr, length > 0 else { return nil }
            let name = String(utf16CodeUnits: characters, count: length).uppercased()
            return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
        }
    }
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var modifiers: KeyModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self = modifiers
    }
}
