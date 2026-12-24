import ApplicationServices
import AppKit

/// Thin wrapper over one window's `AXUIElement`. Every call is a synchronous IPC round trip
/// to the window's app.
struct AXWindow {
    let element: AXUIElement
    let app: AXUIElement
    let pid: pid_t

    /// Messaging timeout per AX call, so a hung app can't block the caller for the default ~6 s.
    static var messagingTimeout: Float = 1.0

    // MARK: Finding the window

    /// The focused window of `pid`, or of the frontmost app when `pid` is nil.
    static func focused(pid requested: pid_t?) throws -> AXWindow {
        let pid = try requested ?? frontmostPID()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)

        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
            if err == .apiDisabled { throw WindowError.notTrusted }
            if err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return AXWindow(element: value as! AXUIElement, app: app, pid: pid)
            }
        }
        // Some apps don't report a focused window (e.g. right after activation): take the first
        // standard, non-minimised one.
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        if err == .apiDisabled { throw WindowError.notTrusted }
        if err == .success, let windows = value as? [AXUIElement] {
            for element in windows {
                let window = AXWindow(element: element, app: app, pid: pid)
                if window.bool(kAXMinimizedAttribute) != true,
                   window.string(kAXSubroleAttribute) == (kAXStandardWindowSubrole as String) {
                    return window
                }
            }
        }
        throw WindowError.noWindow
    }

    private static func frontmostPID() throws -> pid_t {
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &value)
        if err == .apiDisabled { throw WindowError.notTrusted }
        if err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            var pid: pid_t = 0
            if AXUIElementGetPid(value as! AXUIElement, &pid) == .success, pid > 0 { return pid }
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { return pid }
        throw WindowError.noWindow
    }

    // MARK: Attributes

    func bool(_ attribute: String, of element: AXUIElement? = nil) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element ?? self.element, attribute as CFString, &value) == .success
        else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    func string(_ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func isSettable(_ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    /// `AXFullScreen` is a documented-by-convention string attribute (no header constant).
    var isFullScreen: Bool { bool("AXFullScreen") == true }
    var isMinimized: Bool { bool(kAXMinimizedAttribute) == true }
    var isResizable: Bool { isSettable(kAXSizeAttribute) }

    func frame() throws -> CGRect {
        CGRect(origin: try point(kAXPositionAttribute), size: try size(kAXSizeAttribute))
    }

    private func point(_ attribute: String) throws -> CGPoint {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        try check(err, "reading the window position")
        var p = CGPoint.zero
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgPoint, &p) else { throw WindowError.noWindow }
        return p
    }

    private func size(_ attribute: String) throws -> CGSize {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        try check(err, "reading the window size")
        var s = CGSize.zero
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgSize, &s) else { throw WindowError.noWindow }
        return s
    }

    func setPosition(_ p: CGPoint) throws {
        var p = p
        let value = AXValueCreate(.cgPoint, &p)!
        try check(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value), "moving the window")
    }

    func setSize(_ s: CGSize) throws {
        var s = s
        let value = AXValueCreate(.cgSize, &s)!
        try check(AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value), "resizing the window")
    }

    // MARK: Enhanced user interface

    /// Apps with `AXEnhancedUserInterface` on (set by VoiceOver and some assistive apps) animate
    /// every AX frame change, which makes size/position/size sequences slow and inaccurate.
    /// Turn it off for the duration of `body`, then put it back.
    func withoutEnhancedUserInterface<T>(_ body: () throws -> T) rethrows -> T {
        let attribute = "AXEnhancedUserInterface" as CFString
        let wasOn = bool("AXEnhancedUserInterface", of: app) == true
        if wasOn { AXUIElementSetAttributeValue(app, attribute, kCFBooleanFalse) }
        defer { if wasOn { AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue) } }
        return try body()
    }

    private func check(_ err: AXError, _ operation: String) throws {
        switch err {
        case .success: return
        case .apiDisabled: throw WindowError.notTrusted
        case .invalidUIElement: throw WindowError.noWindow
        default: throw WindowError.accessibility(operation: operation, code: err.rawValue)
        }
    }
}

/// Hashable identity for a window, so history survives fetching the element again.
struct WindowKey: Hashable {
    let element: AXUIElement
    let pid: pid_t

    static func == (a: WindowKey, b: WindowKey) -> Bool { a.pid == b.pid && CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(CFHash(element))
    }
}
