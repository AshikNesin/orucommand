import CoreGraphics
@testable import WindowKit

/// Displays in Accessibility coordinates (top-left origin of the primary display, y down).
enum Fixtures {
    /// 1440×900 laptop, 25 pt menu bar, 75 pt Dock at the bottom.
    static let laptop = ScreenInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 800))

    static func laptop(dockLeft width: CGFloat) -> ScreenInfo {
        ScreenInfo(id: 1, frame: laptop.frame, visibleFrame: CGRect(x: width, y: 25, width: 1440 - width, height: 875))
    }

    static func laptop(dockRight width: CGFloat) -> ScreenInfo {
        ScreenInfo(id: 1, frame: laptop.frame, visibleFrame: CGRect(x: 0, y: 25, width: 1440 - width, height: 875))
    }

    static let laptopNoDock = ScreenInfo(id: 1, frame: laptop.frame,
                                         visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))

    /// 1920×1080 to the left of the laptop, lower by 80 pt; its own 25 pt menu bar.
    static let leftMonitor = ScreenInfo(id: 2, frame: CGRect(x: -1920, y: -80, width: 1920, height: 1080),
                                        visibleFrame: CGRect(x: -1920, y: -55, width: 1920, height: 1055))

    /// 2560×1440 above the laptop (negative y).
    static let aboveMonitor = ScreenInfo(id: 3, frame: CGRect(x: -560, y: -1440, width: 2560, height: 1440),
                                         visibleFrame: CGRect(x: -560, y: -1415, width: 2560, height: 1415))

    /// 2560×1440 to the right of the laptop, top 300 pt higher.
    static let rightMonitor = ScreenInfo(id: 4, frame: CGRect(x: 1440, y: -300, width: 2560, height: 1440),
                                         visibleFrame: CGRect(x: 1440, y: -275, width: 2560, height: 1415))

    /// 1080×1920 portrait display to the right.
    static let portrait = ScreenInfo(id: 5, frame: CGRect(x: 1440, y: -500, width: 1080, height: 1920),
                                     visibleFrame: CGRect(x: 1440, y: -475, width: 1080, height: 1895))

    static let window = CGRect(x: 200, y: 150, width: 800, height: 500)
}

func plan(_ action: WindowAction, _ frame: CGRect = Fixtures.window, screens: [ScreenInfo] = [Fixtures.laptop],
          history: WindowHistory? = nil) throws -> LayoutPlan {
    try WindowLayout.plan(action, windowFrame: frame, screens: screens, history: history)
}

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}
