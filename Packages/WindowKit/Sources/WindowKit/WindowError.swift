import Foundation

/// Why a window action could not be applied. `errorDescription` is a short sentence the panel can show.
public enum WindowError: Error, Equatable, Sendable, LocalizedError {
    /// OruCommand is not trusted for Accessibility (System Settings › Privacy & Security › Accessibility).
    case notTrusted
    /// The target app has no window that can be moved (or no app is in front).
    case noWindow
    /// The window cannot be resized (fixed-size dialogs, some panels).
    case notResizable
    /// The window is in macOS full screen; WindowKit leaves it alone.
    case fullScreen
    /// The window is minimised to the Dock.
    case minimized
    /// "Move to next/previous display" with only one display connected.
    case noOtherDisplay
    /// "Restore" before any action has been applied to this window.
    case nothingToRestore
    /// No displays were reported.
    case noScreens
    /// The Accessibility API returned an error (raw `AXError` value), e.g. the app is not responding.
    case accessibility(operation: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .notTrusted:
            return "OruCommand needs Accessibility access to move windows. Turn it on in System Settings › Privacy & Security › Accessibility."
        case .noWindow: return "There is no window to move."
        case .notResizable: return "This window can't be resized."
        case .fullScreen: return "This window is in full screen. Exit full screen first."
        case .minimized: return "This window is minimised."
        case .noOtherDisplay: return "There is only one display."
        case .nothingToRestore: return "There is nothing to restore for this window."
        case .noScreens: return "No displays were found."
        case let .accessibility(operation, code):
            return "The app didn't respond to \(operation) (Accessibility error \(code))."
        }
    }
}
