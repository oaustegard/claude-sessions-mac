import XCTest
@testable import SessionsCore

final class LivenessTests: XCTestCase {
    private let start = "Thu Oct 22 02:08:34 2026" // ps lstart, in UTC

    /// The same instant as `start`, in ms since 1970.
    private var startUTC: Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "GMT")!
        var c = DateComponents()
        c.year = 2026; c.month = 10; c.day = 22; c.hour = 2; c.minute = 8; c.second = 34
        return cal.date(from: c)!.timeIntervalSince1970 * 1000
    }

    func testMissingProcessIsDead() {
        let dead = Liveness.deadPids([LivenessRow(pid: 1), LivenessRow(pid: 2)],
                                     alive: { $0 != 2 }, createdAt: { _ in nil })
        XCTAssertEqual(dead, [2])
    }

    func testLivePidThatStartedAtAnotherTimeBelongsToANewProcess() {
        let created = [1: startUTC + 400, 2: startUTC + 99000]
        let rows = [LivenessRow(pid: 1, procStart: start), LivenessRow(pid: 2, procStart: start)]
        XCTAssertEqual(Liveness.deadPids(rows, alive: { _ in true }, createdAt: { created[$0] }), [2])
    }

    func testNoStartTimeOnEitherSideKeepsTheSessionAlive() {
        let rows = [LivenessRow(pid: 1), LivenessRow(pid: 2, procStart: start)]
        XCTAssertEqual(Liveness.deadPids(rows, alive: { _ in true }, createdAt: { _ in nil }), [])
    }

    func testParseLstartReadsUTCAndCollapsesSpaces() {
        XCTAssertEqual(Liveness.parseLstart(start), startUTC)
        XCTAssertEqual(Liveness.parseLstart("Thu Oct  22 02:08:34 2026"), startUTC)
        XCTAssertNil(Liveness.parseLstart("not a date"))
        XCTAssertNil(Liveness.parseLstart(""))
    }

    func testThisProcessIsAlive() {
        XCTAssertTrue(Liveness.isAlive(pid: Int(getpid())))
    }
}
