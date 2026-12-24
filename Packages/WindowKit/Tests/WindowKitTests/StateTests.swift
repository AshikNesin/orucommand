import CoreGraphics
import Testing
@testable import WindowKit

/// Runs actions in sequence the way `WindowManager` does, assuming the app takes every frame
/// exactly (or as `actual` says), and returns the targets.
struct Session {
    var frame: CGRect
    var screens: [ScreenInfo]
    var history: WindowHistory?

    init(frame: CGRect = Fixtures.window, screens: [ScreenInfo] = [Fixtures.laptop]) {
        self.frame = frame
        self.screens = screens
    }

    @discardableResult
    mutating func run(_ action: WindowAction, actual: ((CGRect) -> CGRect)? = nil) throws -> LayoutPlan {
        let p = try WindowLayout.plan(action, windowFrame: frame, screens: screens, history: history)
        let landed = actual?(p.target) ?? p.target
        frame = landed
        history = p.history
        history?.lastFrame = landed
        return p
    }
}

@Suite("Cycling halves")
struct CyclingTests {
    @Test func leftHalfCyclesHalfTwoThirdsOneThird() throws {
        var s = Session()
        #expect(try s.run(.leftHalf).target == rect(0, 25, 720, 800))
        #expect(try s.run(.leftHalf).target == rect(0, 25, 960, 800))
        #expect(try s.run(.leftHalf).target == rect(0, 25, 480, 800))
        #expect(try s.run(.leftHalf).target == rect(0, 25, 720, 800))
    }

    @Test func rightHalfCyclesFromTheRightEdge() throws {
        var s = Session()
        #expect(try s.run(.rightHalf).target == rect(720, 25, 720, 800))
        #expect(try s.run(.rightHalf).target == rect(480, 25, 960, 800))
        #expect(try s.run(.rightHalf).target == rect(960, 25, 480, 800))
    }

    @Test func topAndBottomCycle() throws {
        var s = Session()
        #expect(try s.run(.topHalf).target == rect(0, 25, 1440, 400))
        #expect(try s.run(.topHalf).target == rect(0, 25, 1440, 533))
        #expect(try s.run(.topHalf).target == rect(0, 25, 1440, 267))
        var b = Session()
        #expect(try b.run(.bottomHalf).target == rect(0, 425, 1440, 400))
        #expect(try b.run(.bottomHalf).target == rect(0, 292, 1440, 533))
        #expect(try b.run(.bottomHalf).target == rect(0, 558, 1440, 267))
    }

    @Test func switchingActionStartsAtHalf() throws {
        var s = Session()
        try s.run(.leftHalf)
        try s.run(.leftHalf)  // ⅔
        #expect(try s.run(.rightHalf).target == rect(720, 25, 720, 800))
        #expect(try s.run(.leftHalf).target == rect(0, 25, 720, 800))
    }

    @Test func userMovingTheWindowResetsTheCycle() throws {
        var s = Session()
        try s.run(.leftHalf)
        s.frame = rect(30, 60, 700, 780)  // dragged by hand
        #expect(try s.run(.leftHalf).target == rect(0, 25, 720, 800))
        #expect(s.history?.cycleStep == 0)
    }

    @Test func cycleContinuesWhenTheAppRoundsTheSize() throws {
        // A terminal snapping to character cells: never exactly the target.
        var s = Session()
        let snap: (CGRect) -> CGRect = { CGRect(x: $0.minX, y: $0.minY, width: $0.width - 6, height: $0.height - 3) }
        try s.run(.leftHalf, actual: snap)
        #expect(try s.run(.leftHalf, actual: snap).target == rect(0, 25, 960, 800))
        #expect(try s.run(.leftHalf, actual: snap).target == rect(0, 25, 480, 800))
    }

    @Test func quartersAndThirdsDoNotCycle() throws {
        var s = Session()
        let a = try s.run(.topLeftQuarter).target
        #expect(try s.run(.topLeftQuarter).target == a)
        let b = try s.run(.firstThird).target
        #expect(try s.run(.firstThird).target == b)
    }
}

@Suite("Restore")
struct RestoreTests {
    @Test func restoresFrameFromBeforeTheFirstAction() throws {
        var s = Session()
        try s.run(.leftHalf)
        try s.run(.leftHalf)
        try s.run(.maximize)
        try s.run(.center)
        let p = try s.run(.restore)
        #expect(p.target == Fixtures.window)
        #expect(p.resizes)
        #expect(p.history == nil)
    }

    @Test func nothingToRestoreWithoutHistory() {
        #expect(throws: WindowError.nothingToRestore) { try plan(.restore) }
        var s = Session()
        #expect(throws: WindowError.nothingToRestore) {
            try s.run(.leftHalf)
            try s.run(.restore)
            try s.run(.restore)
        }
    }

    @Test func manualMoveStartsANewSequence() throws {
        var s = Session()
        try s.run(.leftHalf)
        let moved = rect(100, 100, 600, 400)
        s.frame = moved
        try s.run(.rightHalf)
        #expect(try s.run(.restore).target == moved)
    }

    @Test func manualMoveEndsTheSequenceSoRestoreHasNothingToDo() throws {
        var s = Session()
        try s.run(.leftHalf)
        s.frame = rect(30, 60, 700, 780)  // dragged by hand
        #expect(throws: WindowError.nothingToRestore) { try s.run(.restore) }
    }

    @Test func restoreStillRecognisesTheWindowWithinTheRoundingTolerance() throws {
        var s = Session()
        try s.run(.leftHalf)
        s.frame = s.frame.offsetBy(dx: 2, dy: -1)  // within WindowLayout.tolerance
        #expect(try s.run(.restore).target == Fixtures.window)
    }

    @Test func restoreRecognisesAWindowTheAppRounded() throws {
        var s = Session()
        try s.run(.rightHalf) { CGRect(x: $0.minX + 4, y: $0.minY, width: $0.width - 4, height: $0.height - 3) }
        #expect(try s.run(.restore).target == Fixtures.window)
    }

    @Test func restoreIsExactEvenAcrossDisplaysOrOffTheVisibleFrame() throws {
        // Spanning the laptop and the right monitor, and taller than the laptop's visible frame.
        let spanning = rect(1100, 10, 900, 880)
        var s = Session(frame: spanning, screens: [Fixtures.laptop, Fixtures.rightMonitor])
        let tiled = try s.run(.leftHalf)
        #expect(tiled.keepsOnScreen)
        let p = try s.run(.restore)
        #expect(p.target == spanning)
        #expect(!p.keepsOnScreen)
    }

    @Test func restoreAcrossDisplays() throws {
        var s = Session(screens: [Fixtures.laptop, Fixtures.rightMonitor])
        try s.run(.leftHalf)
        let moved = try s.run(.nextDisplay)
        #expect(moved.screen == Fixtures.rightMonitor)
        let p = try s.run(.restore)
        #expect(p.target == Fixtures.window)
        #expect(p.screen == Fixtures.laptop)
    }

    @Test func restoreToADisconnectedDisplayLandsOnTheCurrentOne() throws {
        let history = WindowHistory(restoreFrame: rect(-1500, 100, 800, 500), lastAction: .leftHalf,
                                    lastTarget: rect(0, 25, 720, 800), lastFrame: rect(0, 25, 720, 800))
        let p = try plan(.restore, rect(0, 25, 720, 800), history: history)
        #expect(p.target == rect(320, 175, 800, 500))
        #expect(p.screen == Fixtures.laptop)
        #expect(p.keepsOnScreen)
    }
}

@Suite("History store")
struct HistoryStoreTests {
    let h = WindowHistory(restoreFrame: rect(0, 0, 10, 10))

    @Test func evictsTheLeastRecentlyUsedWindow() {
        var store = HistoryStore<Int>(limit: 3)
        store[1] = h
        store[2] = h
        store[3] = h
        store[1] = h  // window 1 used again: now the most recent
        store[4] = h
        #expect(store[1] != nil)
        #expect(store[2] == nil)
        #expect(store[3] != nil)
        #expect(store[4] != nil)
        #expect(store.order == [3, 1, 4])
    }

    @Test func aWindowInConstantUseIsNeverEvicted() {
        var store = HistoryStore<Int>(limit: 64)
        for other in 1...200 {
            store[0] = h
            store[other] = h
        }
        #expect(store[0] != nil)
        #expect(store.count == 64)
    }

    @Test func clearingAKeyRemovesItFromTheOrder() {
        var store = HistoryStore<Int>(limit: 2)
        store[1] = h
        store[2] = h
        store[1] = nil
        store[3] = h
        #expect(store[2] != nil)
        #expect(store[3] != nil)
        #expect(store.order == [2, 3])
        store.removeAll()
        #expect(store.count == 0 && store.order.isEmpty)
    }
}

@Suite("Moving between displays")
struct DisplayMoveTests {
    let three = [Fixtures.laptop, Fixtures.leftMonitor, Fixtures.rightMonitor]

    @Test func nextAndPreviousFollowArrangementAndWrap() throws {
        #expect(try plan(.nextDisplay, screens: three).screen == Fixtures.rightMonitor)
        #expect(try plan(.previousDisplay, screens: three).screen == Fixtures.leftMonitor)
        let onRight = rect(2000, 0, 800, 500)
        #expect(try plan(.nextDisplay, onRight, screens: three).screen == Fixtures.leftMonitor)
        let onLeft = rect(-1500, 100, 800, 500)
        #expect(try plan(.previousDisplay, onLeft, screens: three).screen == Fixtures.rightMonitor)
    }

    @Test func freeWindowKeepsSizeAndRelativePosition() throws {
        // On the laptop: 200 of 640 pt of horizontal slack, 125 of 300 vertical.
        let p = try plan(.nextDisplay, screens: three)
        #expect(p.target == rect(1990, 106, 800, 500))
        #expect(!p.resizes)
        #expect(p.anchor == .topLeft)
    }

    @Test func freeWindowTooBigForDestinationShrinks() throws {
        let big = rect(-1900, -50, 1800, 1000)
        let p = try plan(.nextDisplay, big, screens: [Fixtures.leftMonitor, Fixtures.laptop])
        #expect(p.screen == Fixtures.laptop)
        #expect(p.target == rect(0, 25, 1440, 800))
        #expect(p.resizes)
    }

    @Test func centredWindowStaysCentred() throws {
        var s = Session(screens: three)
        try s.run(.center)
        let p = try s.run(.nextDisplay)
        let v = Fixtures.rightMonitor.visibleFrame
        #expect(p.target == rect(v.midX - 400, (v.minY + (v.height - 500) / 2).rounded(), 800, 500))
    }

    @Test func tiledWindowIsRetiledOnSmallerAndLargerDisplays() throws {
        var s = Session(screens: [Fixtures.laptop, Fixtures.rightMonitor])
        try s.run(.leftHalf)
        let toBig = try s.run(.nextDisplay)
        #expect(toBig.target == rect(1440, -275, 1280, 1415))
        #expect(toBig.anchor == Anchor(horizontal: .min, vertical: .min))
        let back = try s.run(.nextDisplay)
        #expect(back.target == rect(0, 25, 720, 800))
    }

    @Test func cyclePositionSurvivesTheMove() throws {
        var s = Session(screens: [Fixtures.laptop, Fixtures.rightMonitor])
        try s.run(.rightHalf)
        try s.run(.rightHalf)  // ⅔ on the laptop
        let moved = try s.run(.nextDisplay)
        // ⅔ of 2560 = 1706.67: left edge at 1440 + 853.33.
        #expect(moved.target == rect(2293, -275, 1707, 1415))
        // Pressing right half again continues the cycle on the new display: ⅓.
        #expect(try s.run(.rightHalf).target == rect(3147, -275, 853, 1415))
    }

    @Test func quarterOnDisplayAboveMovesToLaptop() throws {
        var s = Session(frame: rect(100, -1000, 800, 500), screens: [Fixtures.laptop, Fixtures.aboveMonitor])
        try s.run(.bottomRightQuarter)
        #expect(s.frame == rect(720, -708, 1280, 708))
        let p = try s.run(.nextDisplay)
        #expect(p.screen == Fixtures.laptop)
        #expect(p.target == rect(720, 425, 720, 400))
    }

    @Test func singleDisplayThrows() {
        #expect(throws: WindowError.noOtherDisplay) { try plan(.nextDisplay) }
        #expect(throws: WindowError.noOtherDisplay) { try plan(.previousDisplay) }
    }
}

@Suite("Anchoring when apps round or clamp sizes")
struct AnchorTests {
    let visible = Fixtures.laptop.visibleFrame

    @Test func smallerWindowKeepsTheRightEdge() {
        let (target, anchor) = WindowLayout.tile(.rightHalf, in: visible)
        let r = WindowLayout.anchored(size: CGSize(width: 714, height: 798), to: target, anchor: anchor, within: visible)
        #expect(r == rect(726, 25, 714, 798))
    }

    @Test func smallerWindowKeepsTheBottomRightCorner() {
        let (target, anchor) = WindowLayout.tile(.bottomRightQuarter, in: visible)
        let r = WindowLayout.anchored(size: CGSize(width: 700, height: 390), to: target, anchor: anchor, within: visible)
        #expect(r == rect(740, 435, 700, 390))
    }

    @Test func centreThirdStaysCentred() {
        let (target, anchor) = WindowLayout.tile(.centerThird, in: visible)
        let r = WindowLayout.anchored(size: CGSize(width: 470, height: 790), to: target, anchor: anchor, within: visible)
        #expect(r == rect(485, 25, 470, 790))
    }

    @Test func minimumSizeLargerThanTileStaysOnScreen() {
        // An app with a 900 pt minimum width asked for the right third.
        let (target, anchor) = WindowLayout.tile(.lastThird, in: visible)
        let r = WindowLayout.anchored(size: CGSize(width: 900, height: 800), to: target, anchor: anchor, within: visible)
        #expect(r == rect(540, 25, 900, 800))
        // And for the left third: anchored left, still fits.
        let (t2, a2) = WindowLayout.tile(.firstThird, in: visible)
        #expect(WindowLayout.anchored(size: CGSize(width: 900, height: 800), to: t2, anchor: a2, within: visible) == rect(0, 25, 900, 800))
    }

    @Test func windowLargerThanScreenPinsTopLeft() {
        let (target, anchor) = WindowLayout.tile(.bottomRightQuarter, in: visible)
        let r = WindowLayout.anchored(size: CGSize(width: 1600, height: 900), to: target, anchor: anchor, within: visible)
        #expect(r == rect(0, 25, 1600, 900))
    }

    @Test func worksOnNegativeCoordinates() {
        let v = Fixtures.leftMonitor.visibleFrame
        let (target, anchor) = WindowLayout.tile(.rightHalf, in: v)
        let r = WindowLayout.anchored(size: CGSize(width: 950, height: 1050), to: target, anchor: anchor, within: v)
        #expect(r == rect(-950, -55, 950, 1050))
    }
}

@Suite("Catalogue")
struct CatalogueTests {
    @Test func everyActionIsListedOnceWithAStableId() {
        let ids = WindowAction.catalogue.map(\.id)
        #expect(ids.count == 18)
        #expect(Set(ids).count == ids.count)
        for d in WindowAction.catalogue {
            #expect(WindowAction(id: d.id) == d.action)
            #expect(!d.displayName.isEmpty)
        }
        #expect(WindowAction(id: "nope") == nil)
    }

    @Test func idsAreFrozen() {
        // Renaming these breaks saved shortcut bindings.
        #expect(WindowAction.leftHalf.id == "left-half")
        #expect(WindowAction.maximize.id == "maximize")
        #expect(WindowAction.nextDisplay.id == "next-display")
    }

    @Test func defaultShortcutsAreUniqueAndUseHyper() {
        let shortcuts = WindowAction.catalogue.map(\.defaultShortcut)
        #expect(Set(shortcuts).count == shortcuts.count)
        #expect(shortcuts.allSatisfy { $0.modifiers == .hyper })
        #expect(WindowAction.leftHalf.defaultShortcut.description == "⌃⌥⇧⌘←")
        #expect(WindowAction.maximize.defaultShortcut.key == .returnKey)
        #expect(WindowAction.topHalf.defaultShortcut.keyCode == 0x7E)
    }

    @Test func carbonModifierMask() {
        #expect(WindowShortcut.Modifiers.hyper.carbonFlags == 0x1B00)
        #expect(WindowShortcut.Modifiers.command.carbonFlags == 0x0100)
    }
}
