import AppKit
import ApplicationServices
import OruCommandCore

/// The one permission OruCommand can use: Accessibility, for moving windows and for pasting
/// into the app you were in. Everything else works without it.
enum Accessibility {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system's own prompt, which offers to open System Settings. Only ever called
    /// from a button the user pressed.
    static func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}

/// Pastes into the app in front by pressing ⌘V for the user.
enum Paster {
    /// Marks pasteboard writes as OruCommand's own, so clipboard history doesn't record them.
    static let ownWriteType = NSPasteboard.PasteboardType("app.orucommand.clipboardkit.own-write")

    /// The real clipboard, unless a test asked for a private one.
    static var pasteboard = NSPasteboard.general

    /// Puts text on the clipboard without it entering clipboard history.
    static func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, ownWriteType], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: ownWriteType)
    }

    /// Sends ⌘V once the panel has gone and the previous app has the keyboard again.
    /// Returns false, having done nothing, when Accessibility permission is missing.
    @discardableResult
    static func pasteIntoFrontApp() -> Bool {
        guard Accessibility.isGranted else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let key = keyCodeForV
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    /// The key that types V on the current keyboard layout. It is key 9 on QWERTY, but not on Dvorak.
    static var keyCodeForV: CGKeyCode {
        for code in UInt16(0)..<50 where KeyCombo.layoutKeyName?(code) == "V" { return code }
        return 9
    }

    static let missingPermissionMessage = "Copied. To paste straight into apps, allow Accessibility for OruCommand."
}

/// A short message that appears where the panel was and goes away by itself. Used when an
/// action can't do what was asked: a missing permission, a window that can't be resized.
final class Toast {
    static let shared = Toast()

    private var window: NSPanel?
    private var label: NSTextField?
    private var icon: NSImageView?
    private var hideWork: DispatchWorkItem?
    private var action: (() -> Void)?
    #if DEBUG_TOOLS
    private(set) var lastMessage = ""
    #endif

    func show(_ message: String, symbol: String = "exclamationmark.circle", action: (() -> Void)? = nil) {
        #if DEBUG_TOOLS
        lastMessage = message
        #endif
        let window = self.window ?? makeWindow()
        self.action = action
        label?.stringValue = message
        icon?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        window.ignoresMouseEvents = action == nil

        let maxText: CGFloat = 440
        let textSize = label?.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: maxText, height: 200)) ?? .zero
        let size = NSSize(width: ceil(textSize.width) + 16 + 24 + 10 + 16, height: max(40, ceil(textSize.height) + 22))
        icon?.frame = NSRect(x: 16, y: (size.height - 22) / 2, width: 24, height: 22)
        label?.frame = NSRect(x: 50, y: (size.height - ceil(textSize.height)) / 2, width: ceil(textSize.width), height: ceil(textSize.height))

        if let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let top = visible.maxY - visible.height * 0.2
            window.setFrame(NSRect(x: (visible.midX - size.width / 2).rounded(), y: (top - size.height).rounded(),
                                   width: size.width, height: size.height), display: true)
        }
        window.alphaValue = 1
        window.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? 2.6 : 4.5), execute: work)
    }

    private func hide() {
        guard let window else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            window.animator().alphaValue = 0
        }, completionHandler: { window.orderOut(nil) })
    }

    private func makeWindow() -> NSPanel {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .modalPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let content = ToastView()
        content.onClick = { [weak self] in
            self?.hideWork?.cancel()
            self?.window?.orderOut(nil)
            self?.action?()
        }
        let effect = NSVisualEffectView(frame: content.bounds)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        content.addSubview(effect)

        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.isSelectable = false
        effect.addSubview(icon)
        effect.addSubview(label)
        window.contentView = content
        self.window = window
        self.label = label
        self.icon = icon
        return window
    }
}

private final class ToastView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// "now", "5m", "3h", "2d", "4w": how long ago, in as little room as possible.
func shortAge(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    switch seconds {
    case ..<60: return "now"
    case ..<3600: return "\(Int(seconds / 60))m"
    case ..<86400: return "\(Int(seconds / 3600))h"
    case ..<(86400 * 14): return "\(Int(seconds / 86400))d"
    default: return "\(Int(seconds / (86400 * 7)))w"
    }
}
