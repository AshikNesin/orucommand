import ApplicationServices
import AppKit

/// Thin wrapper over one window's `AXUIElement`. Every call is a synchronous IPC round trip
/// to the window's app.
///
/// Hung apps: each call waits at most `messagingTimeout`, and a timeout (`.cannotComplete`) is
/// thrown straight away as `WindowError.accessibility`, so a hung app costs about one timeout,
/// not one per call.
struct AXWindow {
    let element: AXUIElement
    let app: AXUIElement
    let pid: pid_t

    /// Messaging timeout per AX call, so a hung app can't block the caller for the default ~6 s.
    ///
    /// 1 s rather than less: a responsive app answers in a few milliseconds, but a heavy window
    /// (Xcode, Excel, an Electron app under load) can take a few hundred to lay itself out after
    /// a resize, and a shorter timeout would report those slow-but-alive apps as hung. Because a
    /// timeout now ends the action at once, a hung app costs about 1 s in total.
    static let messagingTimeout: Float = 1.0

    /// Sets the process-wide AX messaging timeout once. Apple documents that a timeout set on the
    /// system-wide element applies to every element without a timeout of its own, which covers
    /// elements WindowKit doesn't create itself (e.g. the system-wide focused-app query).
    private static let installGlobalTimeout: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }()

    static func prepare() { _ = installGlobalTimeout }

    private init(element: AXUIElement, app: AXUIElement, pid: pid_t) {
        self.element = element
        self.app = app
        self.pid = pid
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    }

    // MARK: Finding the window

    /// The focused window of `pid`, or of the frontmost app when `pid` is nil.
    static func focused(pid requested: pid_t?) throws -> AXWindow {
        prepare()
        let pid = try requested ?? frontmostPID()
        // A pid whose app has quit: say so now instead of waiting on AX calls to a dead port.
        guard let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated else {
            throw WindowError.noWindow
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        let operation = "a request for its window"

        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let value = try copy(attribute, of: app, operation: operation),
               CFGetTypeID(value) == AXUIElementGetTypeID() {
                return AXWindow(element: value as! AXUIElement, app: app, pid: pid)
            }
        }
        // Some apps don't report a focused window (e.g. right after activation): take the first
        // standard, non-minimised one.
        if let windows = try copy(kAXWindowsAttribute, of: app, operation: operation) as? [AXUIElement] {
            for element in windows {
                let window = AXWindow(element: element, app: app, pid: pid)
                if try window.bool(kAXMinimizedAttribute) != true,
                   try window.string(kAXSubroleAttribute) == (kAXStandardWindowSubrole as String) {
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
        // On a timeout fall through to NSWorkspace, which needs no IPC.
        if err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            var pid: pid_t = 0
            if AXUIElementGetPid(value as! AXUIElement, &pid) == .success, pid > 0 { return pid }
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { return pid }
        throw WindowError.noWindow
    }

    /// Reads an attribute. Returns nil when it is missing or unsupported; throws `notTrusted`,
    /// and `accessibility` on a timeout or any other failure to reach the app.
    private static func copy(_ attribute: String, of element: AXUIElement, operation: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch err {
        case .success: return value
        case .apiDisabled: throw WindowError.notTrusted
        case .cannotComplete:
            throw WindowError.accessibility(operation: operation, code: err.rawValue)
        default: return nil  // .noValue, .attributeUnsupported, .invalidUIElement, …
        }
    }

    // MARK: Attributes

    func bool(_ attribute: String, of element: AXUIElement? = nil) throws -> Bool? {
        let value = try Self.copy(attribute, of: element ?? self.element, operation: "a request for the window state")
        return (value as? NSNumber)?.boolValue
    }

    func string(_ attribute: String) throws -> String? {
        try Self.copy(attribute, of: element, operation: "a request for the window state") as? String
    }

    func isSettable(_ attribute: String) throws -> Bool {
        var settable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        switch err {
        case .success: return settable.boolValue
        case .apiDisabled: throw WindowError.notTrusted
        case .cannotComplete:
            throw WindowError.accessibility(operation: "a request for the window state", code: err.rawValue)
        default: return false
        }
    }

    /// `AXFullScreen` is a documented-by-convention string attribute (no header constant).
    var isFullScreen: Bool { get throws { try bool("AXFullScreen") == true } }
    var isMinimized: Bool { get throws { try bool(kAXMinimizedAttribute) == true } }
    var isResizable: Bool { get throws { try isSettable(kAXSizeAttribute) } }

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
    /// Turn it off for the duration of `body`, then put it back on every exit path.
    ///
    /// A message that times out is still delivered once the app recovers, so after a timeout the
    /// "turn it back on" message is sent from a background queue: it lands after the "off" one,
    /// and the caller doesn't wait another timeout for a hung app.
    func withoutEnhancedUserInterface<T>(_ body: () throws -> T) throws -> T {
        let name = "AXEnhancedUserInterface"
        guard try bool(name, of: app) == true else { return try body() }
        let app = self.app
        let attribute = name as CFString

        func restore(afterTimeout: Bool) {
            if afterTimeout {
                let box = UncheckedBox(app)
                DispatchQueue.global(qos: .utility).async {
                    AXUIElementSetAttributeValue(box.value, attribute, kCFBooleanTrue)
                }
            } else {
                AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue)
            }
        }

        let off = AXUIElementSetAttributeValue(app, attribute, kCFBooleanFalse)
        if off == .cannotComplete {
            restore(afterTimeout: true)
            throw WindowError.accessibility(operation: "a request to pause animations", code: off.rawValue)
        }
        do {
            let result = try body()
            restore(afterTimeout: false)
            return result
        } catch let error as WindowError {
            restore(afterTimeout: error.isTimeout)
            throw error
        } catch {
            restore(afterTimeout: false)
            throw error
        }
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

extension WindowError {
    /// The app didn't answer within the messaging timeout.
    var isTimeout: Bool {
        if case let .accessibility(_, code) = self { return code == AXError.cannotComplete.rawValue }
        return false
    }
}

/// Carries a CF object to another queue. AX elements are safe to use from any thread.
private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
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
