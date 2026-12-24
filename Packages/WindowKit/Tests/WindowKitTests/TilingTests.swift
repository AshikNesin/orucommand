import CoreGraphics
import Testing
@testable import WindowKit

@Suite("Tiling on one display")
struct SingleDisplayTests {
    // Laptop visible frame: (0, 25, 1440, 800).
    @Test("every tiling action", arguments: [
        (WindowAction.leftHalf, rect(0, 25, 720, 800)),
        (.rightHalf, rect(720, 25, 720, 800)),
        (.topHalf, rect(0, 25, 1440, 400)),
        (.bottomHalf, rect(0, 425, 1440, 400)),
        (.topLeftQuarter, rect(0, 25, 720, 400)),
        (.topRightQuarter, rect(720, 25, 720, 400)),
        (.bottomLeftQuarter, rect(0, 425, 720, 400)),
        (.bottomRightQuarter, rect(720, 425, 720, 400)),
        (.firstThird, rect(0, 25, 480, 800)),
        (.centerThird, rect(480, 25, 480, 800)),
        (.lastThird, rect(960, 25, 480, 800)),
        (.firstTwoThirds, rect(0, 25, 960, 800)),
        (.lastTwoThirds, rect(480, 25, 960, 800)),
        (.maximize, rect(0, 25, 1440, 800)),
    ])
    func tiling(action: WindowAction, expected: CGRect) throws {
        let p = try plan(action)
        #expect(p.target == expected)
        #expect(p.resizes)
        #expect(p.screen == Fixtures.laptop)
        #expect(p.history?.restoreFrame == Fixtures.window)
        #expect(p.history?.lastAction == action)
    }

    @Test("anchors follow the edge each tile touches", arguments: [
        (WindowAction.leftHalf, Anchor(horizontal: .min, vertical: .min)),
        (.rightHalf, Anchor(horizontal: .max, vertical: .min)),
        (.topHalf, Anchor(horizontal: .min, vertical: .min)),
        (.bottomHalf, Anchor(horizontal: .min, vertical: .max)),
        (.topRightQuarter, Anchor(horizontal: .max, vertical: .min)),
        (.bottomLeftQuarter, Anchor(horizontal: .min, vertical: .max)),
        (.bottomRightQuarter, Anchor(horizontal: .max, vertical: .max)),
        (.centerThird, Anchor(horizontal: .center, vertical: .min)),
        (.lastThird, Anchor(horizontal: .max, vertical: .min)),
        (.lastTwoThirds, Anchor(horizontal: .max, vertical: .min)),
        (.maximize, Anchor(horizontal: .min, vertical: .min)),
    ])
    func anchors(action: WindowAction, anchor: Anchor) throws {
        #expect(try plan(action).anchor == anchor)
    }

    @Test func centreKeepsSize() throws {
        let p = try plan(.center)
        #expect(p.target == rect(320, 175, 800, 500))
        #expect(!p.resizes)
        #expect(p.anchor == .center)
    }

    @Test func centreKeepsTitleBarVisibleWhenTallerThanScreen() throws {
        let p = try plan(.center, rect(100, 100, 800, 1000))
        #expect(p.target == rect(320, 25, 800, 1000))
    }

    @Test func neighbouringTilesShareEdgesOnOddSizes() {
        let visible = rect(0, 25, 1365, 767)
        let (left, _) = WindowLayout.tile(.leftHalf, in: visible)
        let (right, _) = WindowLayout.tile(.rightHalf, in: visible)
        #expect(left.maxX == right.minX)
        #expect(left.width + right.width == 1365)
        let (top, _) = WindowLayout.tile(.topHalf, in: visible)
        let (bottom, _) = WindowLayout.tile(.bottomHalf, in: visible)
        #expect(top.maxY == bottom.minY)
        #expect(top.height + bottom.height == 767)
        let thirds = [WindowAction.firstThird, .centerThird, .lastThird].map { WindowLayout.tile($0, in: visible).0 }
        #expect(thirds[0].maxX == thirds[1].minX)
        #expect(thirds[1].maxX == thirds[2].minX)
        #expect(thirds.map(\.width).reduce(0, +) == 1365)
        for r in thirds + [left, right, top, bottom] {
            #expect(r == r.integral)
        }
    }

    @Test func nonIntegralWindowFramesStillProduceWholePoints() throws {
        let p = try plan(.center, rect(10.3, 40.7, 801.5, 499.5))
        #expect(p.target.origin.x == p.target.origin.x.rounded())
        #expect(p.target.origin.y == p.target.origin.y.rounded())
    }

    @Test func emptyScreenListThrows() {
        #expect(throws: WindowError.noScreens) { try plan(.leftHalf, screens: []) }
    }
}

@Suite("Dock on each edge")
struct DockTests {
    @Test func dockBottom() throws {
        #expect(try plan(.bottomHalf).target == rect(0, 425, 1440, 400))
        #expect(try plan(.maximize).target == rect(0, 25, 1440, 800))
    }

    @Test func dockLeft() throws {
        let s = [Fixtures.laptop(dockLeft: 80)]
        #expect(try plan(.leftHalf, screens: s).target == rect(80, 25, 680, 875))
        #expect(try plan(.rightHalf, screens: s).target == rect(760, 25, 680, 875))
        #expect(try plan(.maximize, screens: s).target == rect(80, 25, 1360, 875))
        #expect(try plan(.bottomLeftQuarter, screens: s).target == rect(80, 463, 680, 437))
        #expect(try plan(.center, screens: s).target == rect(360, 213, 800, 500))
    }

    @Test func dockRight() throws {
        let s = [Fixtures.laptop(dockRight: 80)]
        #expect(try plan(.leftHalf, screens: s).target == rect(0, 25, 680, 875))
        #expect(try plan(.rightHalf, screens: s).target == rect(680, 25, 680, 875))
        #expect(try plan(.lastThird, screens: s).target == rect(907, 25, 453, 875))
        #expect(try plan(.maximize, screens: s).target == rect(0, 25, 1360, 875))
    }

    @Test func dockHidden() throws {
        let s = [Fixtures.laptopNoDock]
        #expect(try plan(.bottomHalf, screens: s).target == rect(0, 463, 1440, 437))
        #expect(try plan(.maximize, screens: s).target == rect(0, 25, 1440, 875))
    }
}

@Suite("Several displays")
struct MultiDisplayTests {
    let all = [Fixtures.laptop, Fixtures.leftMonitor, Fixtures.aboveMonitor, Fixtures.rightMonitor]

    @Test func picksTheDisplayShowingMostOfTheWindow() throws {
        // 500 pt on the left monitor, 300 pt on the laptop.
        let p = try plan(.maximize, rect(-500, 100, 800, 500), screens: all)
        #expect(p.screen == Fixtures.leftMonitor)
        #expect(p.target == Fixtures.leftMonitor.visibleFrame)
    }

    @Test func windowEntirelyOffscreenUsesNearestDisplay() throws {
        let p = try plan(.leftHalf, rect(5000, 100, 400, 300), screens: all)
        #expect(p.screen == Fixtures.rightMonitor)
    }

    @Test func leftMonitorWithNegativeOrigin() throws {
        let w = rect(-1500, 100, 800, 500)
        #expect(try plan(.leftHalf, w, screens: all).target == rect(-1920, -55, 960, 1055))
        #expect(try plan(.rightHalf, w, screens: all).target == rect(-960, -55, 960, 1055))
        // 1055 / 2 = 527.5: the shared edge rounds to 473 and the halves still tile exactly.
        #expect(try plan(.topHalf, w, screens: all).target == rect(-1920, -55, 1920, 528))
        #expect(try plan(.bottomHalf, w, screens: all).target == rect(-1920, 473, 1920, 527))
        #expect(try plan(.bottomRightQuarter, w, screens: all).target == rect(-960, 473, 960, 527))
        #expect(try plan(.center, w, screens: all).target == rect(-1360, 223, 800, 500))
    }

    @Test func monitorAboveWithNegativeY() throws {
        let w = rect(100, -1000, 800, 500)
        #expect(try plan(.maximize, w, screens: all).target == rect(-560, -1415, 2560, 1415))
        #expect(try plan(.leftHalf, w, screens: all).target == rect(-560, -1415, 1280, 1415))
        #expect(try plan(.firstThird, w, screens: all).target == rect(-560, -1415, 853, 1415))
        #expect(try plan(.centerThird, w, screens: all).target == rect(293, -1415, 854, 1415))
        #expect(try plan(.lastThird, w, screens: all).target == rect(1147, -1415, 853, 1415))
        #expect(try plan(.topRightQuarter, w, screens: all).target == rect(720, -1415, 1280, 707))
    }

    @Test func rightMonitorHigherThanPrimary() throws {
        let w = rect(2000, 0, 800, 500)
        #expect(try plan(.rightHalf, w, screens: all).target == rect(2720, -275, 1280, 1415))
        #expect(try plan(.bottomHalf, w, screens: all).target == rect(1440, 433, 2560, 707))
    }

    @Test func portraitDisplayStacksThirdsVertically() throws {
        let s = [Fixtures.laptop, Fixtures.portrait]
        let w = rect(1500, 0, 600, 400)
        let first = try plan(.firstThird, w, screens: s)
        #expect(first.target == rect(1440, -475, 1080, 632))
        #expect(first.anchor == Anchor(horizontal: .min, vertical: .min))
        let last = try plan(.lastThird, w, screens: s)
        #expect(last.target == rect(1440, 788, 1080, 632))
        #expect(last.anchor == Anchor(horizontal: .min, vertical: .max))
        // Halves are still left and right.
        #expect(try plan(.leftHalf, w, screens: s).target == rect(1440, -475, 540, 1895))
    }

    @Test func displayOrderIsLeftToRightThenTopToBottom() {
        let ordered = WindowLayout.orderedScreens([Fixtures.rightMonitor, Fixtures.laptop, Fixtures.aboveMonitor, Fixtures.leftMonitor])
        #expect(ordered.map(\.id) == [2, 3, 1, 4])
    }
}

@Suite("Coordinate conversion")
struct CoordinateTests {
    @Test func flipsPrimaryDisplay() {
        // AppKit: Dock 75 pt at the bottom, menu bar 25 pt at the top.
        let s = CoordinateSpace.screen(id: 1, appKitFrame: rect(0, 0, 1440, 900),
                                       appKitVisibleFrame: rect(0, 75, 1440, 800), primaryHeight: 900)
        #expect(s.frame == rect(0, 0, 1440, 900))
        #expect(s.visibleFrame == rect(0, 25, 1440, 800))
    }

    @Test func flipsDisplayAbove() {
        let s = CoordinateSpace.screen(id: 3, appKitFrame: rect(-560, 900, 2560, 1440),
                                       appKitVisibleFrame: rect(-560, 900, 2560, 1415), primaryHeight: 900)
        #expect(s.frame == rect(-560, -1440, 2560, 1440))
        #expect(s.visibleFrame == rect(-560, -1415, 2560, 1415))
    }

    @Test func flipsDisplayBelowAndLeft() {
        let s = CoordinateSpace.screen(id: 2, appKitFrame: rect(-1920, -1080, 1920, 1080),
                                       appKitVisibleFrame: rect(-1920, -1080, 1920, 1055), primaryHeight: 900)
        #expect(s.frame == rect(-1920, 900, 1920, 1080))
        #expect(s.visibleFrame == rect(-1920, 925, 1920, 1055))
    }

    @Test func flipIsItsOwnInverse() {
        let r = rect(-300, 1234, 640, 480)
        #expect(CoordinateSpace.flip(CoordinateSpace.flip(r, primaryHeight: 1117), primaryHeight: 1117) == r)
    }
}
