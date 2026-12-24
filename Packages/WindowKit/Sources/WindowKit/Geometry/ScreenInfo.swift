import CoreGraphics

/// A display, described in the Accessibility (Quartz) global coordinate space:
/// origin at the top-left of the primary display, y growing downwards.
/// Displays left of or above the primary display have negative coordinates.
public struct ScreenInfo: Hashable, Sendable {
    /// `CGDirectDisplayID`, or any unique number in tests.
    public var id: UInt32
    /// The whole display.
    public var frame: CGRect
    /// The part windows should use: excludes the menu bar and the Dock, wherever it sits.
    public var visibleFrame: CGRect

    public init(id: UInt32, frame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// Conversions between AppKit's coordinate space (origin at the bottom-left of the primary
/// display, y up) and the Accessibility space (origin at the top-left of the primary display, y down).
public enum CoordinateSpace {
    /// Converts a rect from AppKit to Accessibility coordinates, or back: the flip is its own inverse.
    /// - Parameter primaryHeight: height of the primary display (the one whose AppKit frame origin is 0,0).
    public static func flip(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Builds a `ScreenInfo` from AppKit-space frames.
    public static func screen(id: UInt32, appKitFrame: CGRect, appKitVisibleFrame: CGRect, primaryHeight: CGFloat) -> ScreenInfo {
        ScreenInfo(
            id: id,
            frame: flip(appKitFrame, primaryHeight: primaryHeight),
            visibleFrame: flip(appKitVisibleFrame, primaryHeight: primaryHeight)
        )
    }
}
