import XCTest
@testable import SessionsCore

// Port of test/view.test.js.

final class ViewTests: XCTestCase {
    private func summary(needs: Int = 0, error: Int = 0, done: Int = 0, working: Int = 0, idle: Int = 0) -> Summary {
        let counts = Counts(needs: needs, error: error, done: done, working: working, idle: idle)
        return Summary(rows: [], counts: counts, total: needs + error + done + working + idle, top: nil, badge: 0)
    }

    /// Epoch ms of a local time on 2026-10-`day`, as the JS test's `new Date(2026, 9, day, h, m)`.
    private func local(_ h: Int, _ m: Int, day: Int = 19) -> Double {
        let c = DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m)
        return Calendar.current.date(from: c)!.timeIntervalSince1970 * 1000
    }

    private func mkRow(_ dict: [String: Any]) -> Row {
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return try! JSONDecoder().decode(Row.self, from: data)
    }

    func testTooltipCountsSessionsAndFitsInMax() {
        let now = local(14, 0)
        XCTAssertEqual(TrayText.tooltip(summary(needs: 1, done: 2, working: 1), now: now),
                       "Claude Sessions: 1 needs you, 2 done, 1 working")
        XCTAssertEqual(TrayText.tooltip(summary(needs: 2, error: 1), now: now), "Claude Sessions: 2 need you, 1 failed")
        XCTAssertEqual(TrayText.tooltip(summary(), now: now), "Claude Sessions: no sessions")
        XCTAssertEqual(TrayText.tooltip(summary(idle: 3), hooksInstalled: false, now: now), "Claude Sessions: hooks not installed")
        XCTAssertEqual(TrayText.tooltip(summary(idle: 1), dndUntil: local(14, 30), now: now),
                       "Claude Sessions: 1 idle (quiet until 14:30)")
        XCTAssertEqual(TrayText.tooltip(summary(idle: 1), dndUntil: local(13, 30), now: now), "Claude Sessions: 1 idle")
        let huge = summary(needs: 99_999_999, error: 99_999_999, done: 99_999_999, working: 99_999_999, idle: 99_999_999)
        XCTAssertLessThanOrEqual(TrayText.tooltip(huge, dndUntil: now + 1, now: now).utf16.count, TrayText.tooltipMax)
        XCTAssertEqual(TrayText.headerText(summary(working: 1)), "1 session: 1 working")
        XCTAssertEqual(TrayText.headerText(summary()), "No Claude Code sessions")
    }

    func testMenuLinesShowWhereNameAndStateWithAmpersandAsItIs() {
        let now = local(12, 0)
        let row = mkRow(["pid": 1, "state": "working", "since": now - 6 * 60000, "tool": "Edit",
                         "project": "R&D", "branch": "main", "firstPrompt": "fix the tray"])
        XCTAssertEqual(TrayText.menuLabel(row, alias: nil, now: now), "R&D · main: fix the tray  ·  Working 6m · Edit")
        let noPrompt = mkRow(["pid": 1, "state": "working", "since": now - 6 * 60000, "tool": "Edit",
                              "project": "R&D", "branch": "main"])
        XCTAssertEqual(TrayText.menuLabel(noPrompt, alias: "api", now: now), "R&D · api  ·  Working 6m · Edit")
        let long = mkRow(["pid": 1, "state": "working", "since": now - 6 * 60000, "tool": "Edit",
                          "project": "R&D", "branch": "main", "firstPrompt": String(repeating: "x", count: 300)])
        XCTAssertLessThanOrEqual(TrayText.menuLabel(long, alias: nil, now: now).utf16.count, 91)
    }

    func testToastsNameTheSessionAndCarryReasonErrorOrFirstLine() {
        let row = mkRow(["pid": 1, "state": "needs", "since": 0, "project": "shop", "branch": "checkout",
                         "needsReason": "Claude needs your permission to use Bash",
                         "lastMessage": "\n## **DONE** Tests pass\n\nMore text", "error": "Overloaded"])
        XCTAssertEqual(TrayText.toastFor(.needs, row: row),
                       TrayText.Toast(title: "shop · checkout needs you", body: "Claude needs your permission to use Bash"))
        XCTAssertEqual(TrayText.toastFor(.done, row: row),
                       TrayText.Toast(title: "shop · checkout finished", body: "DONE Tests pass"))
        XCTAssertEqual(TrayText.toastFor(.error, row: row, alias: "api"),
                       TrayText.Toast(title: "shop · api failed", body: "Overloaded"))
        let bare = mkRow(["pid": 7, "state": "done", "since": 0, "cwd": "C:\\work\\site"])
        XCTAssertEqual(TrayText.toastFor(.done, row: bare).body, "Turn finished")
        XCTAssertEqual(TrayText.toastFor(.done, row: bare).title, "site finished")
    }

    func testPlainLineTakesFirstLineWithTextAndStripsMarkdown() {
        XCTAssertEqual(TrayText.plainLine("- `a.js` **changed**"), "a.js changed")
        XCTAssertEqual(TrayText.plainLine("1. step one\n2. two"), "step one")
        XCTAssertEqual(TrayText.plainLine("\n\n"), "")
        XCTAssertEqual(TrayText.plainLine(nil), "")
    }

    func testDoNotDisturbRunsThirtyMinutesOneHourOrToNextEight() {
        let now = local(14, 0)
        XCTAssertEqual(TrayText.dndUntil("30m", now: now), now + 30 * 60000)
        XCTAssertEqual(TrayText.dndUntil("1h", now: now), now + 60 * 60000)
        XCTAssertEqual(TrayText.dndUntil("morning", now: now), local(8, 0, day: 20))
        XCTAssertEqual(TrayText.morningLabel(now), "Until tomorrow 08:00")
        XCTAssertEqual(TrayText.dndUntil("morning", now: local(6, 0)), local(8, 0))
        XCTAssertEqual(TrayText.morningLabel(local(6, 0)), "Until 08:00")
        XCTAssertEqual(TrayText.dndUntil("morning", now: local(8, 0)), local(8, 0, day: 20))
        XCTAssertEqual(TrayText.dndUntil("off", now: now), 0)
    }
}
