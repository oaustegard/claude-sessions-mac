import Foundation
import XCTest
@testable import SessionsCore

/// Ported from test/focus.test.js. Nothing here runs osascript; the only real
/// command is ps, read-only, in the last test.
final class FocusTests: XCTestCase {

    private let ps = [
        "    1     0 /sbin/launchd",
        "  600     1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
        "  610   600 login",
        "  620   610 -zsh",
        "  630   620 /opt/homebrew/bin/claude",
        "  700     1 /Applications/Visual Studio Code.app/Contents/MacOS/Electron",
        "  710   700 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)",
        "  720   710 /bin/zsh",
        "  730   720 /Users/me/Library/Application Support/Claude/claude-code/2.1.304/x/claude.app/Contents/MacOS/claude",
        "  800     1 /usr/sbin/sshd",
        "  810   800 /opt/homebrew/bin/node",
        "  820   810 /opt/homebrew/bin/claude",
    ].joined(separator: "\n")

    func testParsePsKeepsFullPathAndNamesWithSpaces() {
        let procs = Focus.parsePs(ps)
        XCTAssertEqual(procs.count, 12)
        XCTAssertEqual(procs[620], Focus.Proc(pid: 620, ppid: 610, name: "-zsh", exe: "-zsh"))
        XCTAssertEqual(procs[710]?.name, "Code Helper (Plugin)")
        XCTAssertEqual(Focus.parsePs("").count, 0)
    }

    func testAncestryWalksUpToTheTerminalAndStopsBeforeLaunchd() {
        let chain = Focus.ancestry(630, Focus.parsePs(ps))
        XCTAssertEqual(chain.map { $0.pid }, [630, 620, 610, 600])
    }

    func testAncestryStopsAtParentThatStartedAfterItsChild() {
        let procs = Focus.parsePs(ps)
        let created: [Int: Int64] = [630: 1000, 620: 900, 610: 50000, 600: 10]
        let chain = Focus.ancestry(630, procs, createdOf: { created[$0] })
        XCTAssertEqual(chain.map { $0.pid }, [630, 620])
        // A second of slack: ps reports start times to the second.
        let close: [Int: Int64] = [630: 1000, 620: 1900]
        XCTAssertEqual(Focus.ancestry(630, procs, createdOf: { close[$0] }).map { $0.pid }, [630, 620, 610, 600])
    }

    func testAppBundleTakesTheOutermostApp() {
        XCTAssertEqual(
            Focus.appBundle("/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/x"),
            "/Applications/Visual Studio Code.app")
        XCTAssertNil(Focus.appBundle("/opt/homebrew/bin/claude"))
        XCTAssertNil(Focus.appBundle(nil))
    }

    func testChooseAppPicksNearestAppAboveClaudeAndKnowsScriptableTerminals() {
        let procs = Focus.parsePs(ps)
        XCTAssertEqual(
            Focus.chooseApp(Focus.ancestry(630, procs)),
            Focus.AppPick(app: "/System/Applications/Utilities/Terminal.app", kind: .terminal, via: "Terminal"))
        // Claude Code's own binary lives in claude.app, which is not the terminal.
        XCTAssertEqual(
            Focus.chooseApp(Focus.ancestry(730, procs)),
            Focus.AppPick(app: "/Applications/Visual Studio Code.app", kind: .app, via: "Code Helper (Plugin)"))
        // Over ssh there is no app on this Mac to bring forward.
        XCTAssertNil(Focus.chooseApp(Focus.ancestry(820, procs)))
        let iterm = [
            Focus.Proc(pid: 0, ppid: 0, name: "claude", exe: "claude"),
            Focus.Proc(pid: 1, ppid: 0, name: "iTerm2", exe: "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
        ]
        XCTAssertEqual(Focus.chooseApp(iterm)?.kind, .iterm)
    }

    func testFocusScriptMatchesTabByTtyAndRefusesAnythingThatIsNotATtyName() {
        let t = Focus.focusScript(.terminal, tty: "ttys003")
        XCTAssertNotNil(t)
        XCTAssertTrue(t!.contains("tty of t is \"/dev/ttys003\""))
        XCTAssertTrue(t!.contains("com.apple.Terminal"))
        XCTAssertTrue(Focus.focusScript(.iterm, tty: "ttys012")!.contains("tty of s is \"/dev/ttys012\""))
        XCTAssertNil(Focus.focusScript(.app, tty: "ttys003"))
        XCTAssertNil(Focus.focusScript(.terminal, tty: "ttys003\" then do shell script \"x"))
        XCTAssertNil(Focus.focusScript(.terminal, tty: nil))
    }

    func testParseLstartReadsPsStartTimesInUTC() {
        XCTAssertEqual(Focus.parseLstart("Thu Oct 22 02:08:34 2026"), Int64(Date.utcMs(2026, 10, 22, 2, 8, 34)))
        XCTAssertEqual(Focus.parseLstart("Mon Feb  2 09:01:05 2026  "), Int64(Date.utcMs(2026, 2, 2, 9, 1, 5)))
        XCTAssertNil(Focus.parseLstart(""))
        XCTAssertNil(Focus.parseLstart("not a date"))
    }

    func testSameStartAllowsASecondOfSlackAndPassesWhenThereIsNothingToCompare() {
        let at = Int64(Date.utcMs(2026, 10, 22, 2, 8, 34))
        XCTAssertTrue(Focus.sameStart("Thu Oct 22 02:08:34 2026", at + 999))
        XCTAssertFalse(Focus.sameStart("Thu Oct 22 02:08:34 2026", at + 5000))
        XCTAssertTrue(Focus.sameStart(nil, at))
        XCTAssertTrue(Focus.sameStart("Thu Oct 22 02:08:34 2026", nil))
        XCTAssertTrue(Focus.sameStart("garbage", at))
    }

    func testDesktopLinkOpensClaudeDesktopSessionByIdAndNothingElse() {
        let id = "local_f8746d1a-0ad8-4ffa-8bda-9fd7ca8189ab"
        let row = Focus.Target(pid: 1, entrypoint: "claude-desktop", hostSessionId: id)
        XCTAssertEqual(Focus.desktopLink(row), "claude://code/continue?session=\(id)")
        XCTAssertNil(Focus.desktopLink(Focus.Target(pid: 1, entrypoint: "cli", hostSessionId: id)))
        XCTAssertNil(Focus.desktopLink(Focus.Target(pid: 1, entrypoint: "claude-desktop", hostSessionId: nil)))
        XCTAssertNil(Focus.desktopLink(Focus.Target(pid: 1, entrypoint: "claude-desktop", hostSessionId: "local_a&b")))
        XCTAssertNil(Focus.desktopLink(nil))
    }

    func testDescribeTabWordsTheAnswerForTheLog() {
        XCTAssertEqual(Focus.describeTab(nil), "")
        XCTAssertEqual(Focus.describeTab(Focus.TabResult(ok: true, tty: "ttys003")), "tab on ttys003")
        XCTAssertEqual(
            Focus.describeTab(Focus.TabResult(ok: true, link: "claude://code/continue?session=local_1")),
            "opened claude://code/continue?session=local_1")
        XCTAssertEqual(
            Focus.describeTab(Focus.TabResult(ok: false, reason: "no tab on ttys003")),
            "tab not switched: no tab on ttys003")
    }

    func testFocusSessionRunsNoCommandWhenTheProcessIsGone() {
        var ran: [String] = []
        let result = Focus.focusSession(
            Focus.Target(pid: 4242),
            snapshot: { [:] },
            createdAt: { _ in nil },
            ttyOf: { _ in nil },
            run: { file, _ in ran.append(file); return Focus.CommandResult(ok: true, out: "ok", err: "") })
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.reason, "process gone")
        XCTAssertTrue(ran.isEmpty)
    }

    func testFocusSessionSelectsTheTabWithTheInjectedRunner() {
        let procs = Focus.parsePs(ps)
        var calls: [(String, [String])] = []
        let result = Focus.focusSession(
            Focus.Target(pid: 630),
            snapshot: { procs },
            createdAt: { _ in nil },
            ttyOf: { _ in "ttys003" },
            run: { file, args in calls.append((file, args)); return Focus.CommandResult(ok: true, out: "ok", err: "") })
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.tab, Focus.TabResult(ok: true, tty: "ttys003"))
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "/usr/bin/osascript")
        XCTAssertEqual(calls.first?.1.first, "-e")
    }

    func testThisProcessHasAStartTimeAndShowsInTheSnapshot() throws {
        #if os(macOS)
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        let procs = Focus.liveSnapshot()
        XCTAssertNotNil(procs[me])
        let at = try XCTUnwrap(Focus.liveCreatedAt(me))
        XCTAssertLessThan(abs(Int64(Date().timeIntervalSince1970 * 1000) - at), 10 * 60 * 1000)
        XCTAssertNil(Focus.liveCreatedAt(999_999))
        #else
        throw XCTSkip("macOS only")
        #endif
    }
}

private extension Date {
    /// Milliseconds since the epoch for a UTC calendar time, as Date.UTC in the JS test.
    static func utcMs(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
        return Int((date.timeIntervalSince1970 * 1000).rounded())
    }
}
