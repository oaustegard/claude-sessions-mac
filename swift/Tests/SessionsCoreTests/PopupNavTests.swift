import XCTest
@testable import SessionsCore

final class PopupNavTests: XCTestCase {
    private let items = [
        NavItem(key: "1", isHistory: false, options: [.copy, .more, .sound]),
        NavItem(key: "2", isHistory: false, options: [.more]),
        NavItem(key: "h1", isHistory: true, options: []),
    ]

    func testDownAndUpWalkTheRowsAndStopAtTheEnds() {
        var s = NavState()
        s = PopupNav.move(s, .down, in: items); XCTAssertEqual(s, NavState(key: "1"))
        s = PopupNav.move(s, .down, in: items); XCTAssertEqual(s.key, "2")
        s = PopupNav.move(s, .down, in: items); XCTAssertEqual(s.key, "h1")
        s = PopupNav.move(s, .down, in: items); XCTAssertEqual(s.key, "h1")
        s = PopupNav.move(s, .up, in: items); XCTAssertEqual(s.key, "2")
        XCTAssertEqual(PopupNav.move(NavState(), .up, in: items).key, "h1")
    }

    func testRightStepsIntoOptionsAndLeftStepsBackOut() {
        var s = NavState(key: "1")
        s = PopupNav.move(s, .right, in: items); XCTAssertEqual(s.option, .copy)
        s = PopupNav.move(s, .right, in: items); XCTAssertEqual(s.option, .more)
        s = PopupNav.move(s, .right, in: items); XCTAssertEqual(s.option, .sound)
        s = PopupNav.move(s, .right, in: items); XCTAssertEqual(s.option, .sound)
        s = PopupNav.move(s, .left, in: items); XCTAssertEqual(s.option, .more)
        s = PopupNav.move(s, .left, in: items); s = PopupNav.move(s, .left, in: items)
        XCTAssertEqual(s, NavState(key: "1"))
        XCTAssertEqual(PopupNav.move(s, .left, in: items), NavState(key: "1"))
    }

    func testMovingToAnotherRowDropsTheOption() {
        let s = NavState(key: "1", option: .more)
        XCTAssertEqual(PopupNav.move(s, .down, in: items), NavState(key: "2"))
    }

    func testHistoryRowsHaveNoOptionsAndAVanishedRowCountsAsNone() {
        XCTAssertEqual(PopupNav.move(NavState(key: "h1"), .right, in: items), NavState(key: "h1"))
        XCTAssertEqual(PopupNav.move(NavState(key: "gone"), .down, in: items), NavState(key: "1"))
        XCTAssertEqual(PopupNav.move(NavState(key: "1"), .down, in: []), NavState())
    }

    func testHotKeyParsing() {
        let k = HotKeySpec.parse("Ctrl+Opt+S")
        XCTAssertEqual(k?.keyCode, 1)
        XCTAssertEqual(k?.carbonModifiers, 0x1000 | 0x800)
        XCTAssertEqual(HotKeySpec.parse("cmd+shift+space")?.keyCode, 49)
        XCTAssertNil(HotKeySpec.parse("s"))
        XCTAssertNil(HotKeySpec.parse("shift+s"))
        XCTAssertNil(HotKeySpec.parse("ctrl+opt+f13"))
        XCTAssertNil(HotKeySpec.parse("hyper+s"))
    }
}
