import XCTest
@testable import SessionsCore

final class PopupSearchTests: XCTestCase {
    func testEveryWordMustMatchInAnyCase() {
        XCTAssertTrue(PopupSearch.matches("SHOP  login", in: ["shop", "fix login page"]))
        XCTAssertFalse(PopupSearch.matches("shop cart", in: ["shop", "fix login page"]))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(PopupSearch.matches("   ", in: []))
        XCTAssertEqual(PopupSearch.terms("  A  b "), ["a", "b"])
    }

    func testFilteredKeepsOnlyMatchingRowsAndHistory() throws {
        let json = """
        {"header":{"title":"2 sessions","counts":"","top":null,"dnd":{"on":false,"until":""}},
         "hooksInstalled":true,"showAll":false,"openAtLogin":false,"rows":[],
         "history":[{"key":"1","resumable":true,"where":"shop","name":"fix login","when":"1m ago","reason":"exited"},
                    {"key":"2","resumable":false,"where":"api","name":"","when":"2m ago","reason":"closed"}],
         "groups":[],"volume":80}
        """
        let m = try JSONDecoder().decode(PopupModel.self, from: Data(json.utf8))
        XCTAssertEqual(m.filtered(by: "login").history.map(\.key), ["1"])
        XCTAssertEqual(m.filtered(by: "closed").history.map(\.key), ["2"])
        XCTAssertEqual(m.filtered(by: "").history.count, 2)
        XCTAssertTrue(m.filtered(by: "zzz").history.isEmpty)
    }
}
