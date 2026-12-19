import CoreGraphics
import XCTest
@testable import SessionsCore

// Port of test/hover.test.js.

final class HoverTests: XCTestCase {
    private let icon = CGRect(x: 100, y: 100, width: 24, height: 24)
    private let card = CGRect(x: 0, y: 0, width: 200, height: 80)
    private let onIcon = CGPoint(x: 110, y: 110)
    private let onCard = CGPoint(x: 50, y: 40)
    private let away = CGPoint(x: 500, y: 500)

    private func tracker() -> HoverTracker {
        HoverTracker(openDelay: 250, closeDelay: 300, activeMs: 80, idleMs: 200)
    }

    private func hidden(_ t: HoverTracker, _ now: Double, _ cursor: CGPoint) -> HoverAction? {
        t.tick(now: now, cursor: cursor, icon: icon, card: nil, visible: false)
    }

    private func shown(_ t: HoverTracker, _ now: Double, _ cursor: CGPoint) -> HoverAction? {
        t.tick(now: now, cursor: cursor, icon: icon, card: card, visible: true)
    }

    func testPointInIncludesTheEdgeAndThePadding() {
        XCTAssertTrue(HoverTracker.pointIn(icon, CGPoint(x: 124, y: 124)))
        XCTAssertFalse(HoverTracker.pointIn(icon, CGPoint(x: 126, y: 100)))
        XCTAssertTrue(HoverTracker.pointIn(icon, CGPoint(x: 126, y: 100), pad: 2))
    }

    func testRestingOnTheIconOpensTheCardAfterTheDwell() {
        let t = tracker()
        XCTAssertNil(hidden(t, 0, onIcon))
        XCTAssertNil(hidden(t, 249, onIcon))
        XCTAssertEqual(hidden(t, 250, onIcon), .show)
    }

    func testPassingOverTheIconDoesNotOpenTheCardTheDwellRestartsOnReturn() {
        let t = tracker()
        _ = hidden(t, 0, onIcon)
        _ = hidden(t, 100, away)
        XCTAssertNil(hidden(t, 200, onIcon))
        XCTAssertNil(hidden(t, 400, onIcon))
        XCTAssertEqual(hidden(t, 450, onIcon), .show)
    }

    func testAnIconWithNoBoundsNeverOpensTheCard() {
        let t = tracker()
        let none = CGRect(x: 0, y: 0, width: 0, height: 0)
        let origin = CGPoint(x: 0, y: 0)
        _ = t.tick(now: 0, cursor: origin, icon: none, card: nil, visible: false)
        XCTAssertNil(t.tick(now: 1000, cursor: origin, icon: none, card: nil, visible: false))
    }

    func testTheCardClosesOnceThePointerHasLeftBothTheIconAndTheCard() {
        let t = tracker()
        XCTAssertNil(shown(t, 0, onIcon))
        XCTAssertNil(shown(t, 100, away))
        XCTAssertNil(shown(t, 399, away))
        XCTAssertEqual(shown(t, 400, away), .hide)
    }

    func testMovingOntoTheCardKeepsItOpen() {
        let t = tracker()
        _ = shown(t, 0, away)
        XCTAssertNil(shown(t, 200, onCard))
        XCTAssertNil(shown(t, 1000, onCard))
        XCTAssertNil(shown(t, 1100, away))
        XCTAssertEqual(shown(t, 1400, away), .hide)
    }

    func testAfterAClickTheCardStaysClosedUntilThePointerLeavesTheIcon() {
        let t = tracker()
        _ = hidden(t, 0, onIcon)
        t.suppress()
        XCTAssertNil(hidden(t, 1000, onIcon))
        _ = hidden(t, 1100, away)
        _ = hidden(t, 1200, onIcon)
        XCTAssertEqual(hidden(t, 1450, onIcon), .show)
    }

    func testResetForgetsADwellInProgress() {
        let t = tracker()
        _ = hidden(t, 0, onIcon)
        t.reset()
        XCTAssertNil(hidden(t, 300, onIcon))
    }

    func testThePollRunsFastWhileTheCardIsUpAndSleepsUntilTheDwellEnds() {
        let t = tracker()
        _ = hidden(t, 0, away)
        XCTAssertEqual(t.nextTickIn(now: 0), 200)
        _ = hidden(t, 0, onIcon)
        XCTAssertEqual(t.nextTickIn(now: 100), 150)
        _ = shown(t, 300, onIcon)
        XCTAssertEqual(t.nextTickIn(now: 300), 80)
    }
}
