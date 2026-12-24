import AppKit
import ApplicationServices

/// What an action did, for logging and timing.
public struct WindowActionResult: Sendable {
    public var action: WindowAction
    /// Frame before the action (Accessibility coordinates).
    public var previousFrame: CGRect
    /// Frame WindowKit asked for.
    public var targetFrame: CGRect
    /// Frame the window ended up with; differs from `targetFrame` when the app rounds or clamps.
    public var finalFrame: CGRect
    /// Display the window ended up on.
    public var screenID: UInt32
    /// Time from the call to the window being in place, including all AX round trips.
    public var duration: Duration
}

/// Applies `WindowAction`s to real windows through the Accessibility API.
///
/// Create one instance and keep it for the app's lifetime: it remembers, per window, the frame to
/// restore and where the half-cycle is. Call it on the main thread. Every action applies instantly
/// (no animation) and the call returns once the window is in place.
@MainActor
public final class WindowManager {
    private var histories: [WindowKey: WindowHistory] = [:]
    private var order: [WindowKey] = []
    private let historyLimit = 64
    private let screenProvider: @MainActor () -> [ScreenInfo]

    /// - Parameter screenProvider: the displays to lay out on; defaults to the live `NSScreen` list.
    public init(screenProvider: (@MainActor () -> [ScreenInfo])? = nil) {
        self.screenProvider = screenProvider ?? { WindowManager.currentScreens() }
    }

    // MARK: Permission

    /// Whether this process is trusted for Accessibility. With `prompt: true`, macOS shows its
    /// "would like to control this computer" alert if not (it does not grant anything by itself).
    public nonisolated static func isTrusted(prompt: Bool = false) -> Bool {
        guard prompt else { return AXIsProcessTrusted() }
        let key = "AXTrustedCheckOptionPrompt" as CFString  // kAXTrustedCheckOptionPrompt
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// URL that opens System Settings at Privacy & Security › Accessibility.
    public nonisolated static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    // MARK: Actions

    /// Applies `action` to the focused window of the app with `pid`, or to the system's focused
    /// window when `pid` is nil. Pass the pid of the app that was frontmost before the panel opened.
    @discardableResult
    public func perform(_ action: WindowAction, pid: pid_t? = nil) throws -> WindowActionResult {
        let clock = ContinuousClock()
        let start = clock.now
        guard AXIsProcessTrusted() else { throw WindowError.notTrusted }

        let window = try AXWindow.focused(pid: pid)
        AXUIElementSetMessagingTimeout(window.element, AXWindow.messagingTimeout)
        if window.isFullScreen { throw WindowError.fullScreen }
        if window.isMinimized { throw WindowError.minimized }

        let key = WindowKey(element: window.element, pid: window.pid)
        let current = try window.frame()
        let plan = try WindowLayout.plan(action, windowFrame: current, screens: screenProvider(),
                                         history: histories[key])

        if plan.resizes && !window.isResizable {
            // Moving between displays without resizing is still fine.
            if action.resizes { throw WindowError.notResizable }
        }
        let resize = plan.resizes && window.isResizable

        let final = try window.withoutEnhancedUserInterface { () throws -> CGRect in
            try apply(plan, to: window, resize: resize)
        }

        if var history = plan.history {
            history.lastFrame = final
            remember(history, for: key)
        } else {
            forget(key)
        }

        return WindowActionResult(action: action, previousFrame: current, targetFrame: plan.target,
                                  finalFrame: final, screenID: plan.screen.id, duration: clock.now - start)
    }

    /// Moves the focused window to an exact frame (Accessibility coordinates). Doesn't touch
    /// history. Useful for tests and for putting a window back.
    public func setFrame(_ frame: CGRect, pid: pid_t? = nil) throws {
        guard AXIsProcessTrusted() else { throw WindowError.notTrusted }
        let window = try AXWindow.focused(pid: pid)
        if window.isFullScreen { throw WindowError.fullScreen }
        try window.withoutEnhancedUserInterface {
            try window.setSize(frame.size)
            try window.setPosition(frame.origin)
            try window.setSize(frame.size)
        }
    }

    /// The focused window's frame (Accessibility coordinates).
    public func focusedWindowFrame(pid: pid_t? = nil) throws -> CGRect {
        guard AXIsProcessTrusted() else { throw WindowError.notTrusted }
        return try AXWindow.focused(pid: pid).frame()
    }

    /// Forgets all restore frames and cycle positions.
    public func clearHistory() {
        histories.removeAll()
        order.removeAll()
    }

    // MARK: Screens

    /// The connected displays in Accessibility coordinates.
    public static func currentScreens() -> [ScreenInfo] {
        let screens = NSScreen.screens
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first else { return [] }
        let height = primary.frame.height
        return screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return CoordinateSpace.screen(id: id, appKitFrame: screen.frame,
                                          appKitVisibleFrame: screen.visibleFrame, primaryHeight: height)
        }
    }

    // MARK: Private

    /// Size, then position, then size again only if the app didn't take it: the first size makes
    /// the window fit before it moves (moving a big window to a small display can get it clamped),
    /// and the second fixes apps that limit size to the display the window was on. Finally,
    /// if the app rounded the size (terminals snap to character cells) or enforced a minimum,
    /// re-anchor to the intended edge.
    private func apply(_ plan: LayoutPlan, to window: AXWindow, resize: Bool) throws -> CGRect {
        let target = plan.target
        if resize {
            try window.setSize(target.size)
            try window.setPosition(target.origin)
            var actual = try window.frame()
            if !WindowLayout.approximatelyEqual(CGRect(origin: actual.origin, size: target.size), actual, tolerance: 0.5) {
                try window.setSize(target.size)
                actual = try window.frame()
            }
            return try reanchor(actual, plan: plan, window: window)
        } else {
            try window.setPosition(target.origin)
            return try reanchor(try window.frame(), plan: plan, window: window)
        }
    }

    private func reanchor(_ actual: CGRect, plan: LayoutPlan, window: AXWindow) throws -> CGRect {
        let wanted = WindowLayout.anchored(size: actual.size, to: plan.target, anchor: plan.anchor,
                                           within: plan.screen.visibleFrame)
        guard abs(wanted.minX - actual.minX) > 0.5 || abs(wanted.minY - actual.minY) > 0.5 else { return actual }
        try window.setPosition(wanted.origin)
        return try window.frame()
    }

    private func remember(_ history: WindowHistory, for key: WindowKey) {
        if histories.updateValue(history, forKey: key) == nil {
            order.append(key)
            if order.count > historyLimit {
                histories.removeValue(forKey: order.removeFirst())
            }
        }
    }

    private func forget(_ key: WindowKey) {
        histories.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}
