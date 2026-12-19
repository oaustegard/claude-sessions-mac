import XCTest
@testable import SessionsCore

// Port of test/popup-view.test.js. The JS `undefined` fields are NSNull here,
// which Row's decoder reads as absent.

final class PopupModelTests: XCTestCase {
    private let NOW: Double = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 14))!.timeIntervalSince1970 * 1000
    }()

    private func mkRow(_ dict: [String: Any]) -> Row {
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return try! JSONDecoder().decode(Row.self, from: data)
    }

    /// The JS test's row(pid, state, extra): a CLI session in project "shop", with `extra` applied.
    private func row(_ pid: Int, _ st: String, _ extra: [String: Any] = [:]) -> Row {
        var dict: [String: Any] = [
            "pid": pid, "state": st, "since": NOW - 120000, "lastActivity": NOW - Double(pid),
            "entrypoint": "cli", "sessionId": "s\(pid)", "project": "shop", "cwd": "C:\\work\\shop",
        ]
        dict.merge(extra) { _, new in new }
        return mkRow(dict)
    }

    private func bySessions(_ rows: Row...) -> Sessions {
        Dictionary(uniqueKeysWithValues: rows.map { (String($0.pid), $0) })
    }

    private func config(showAll: Bool = false, dndUntil: Double = 0, volume: Double = 0.8,
                        aliases: [String: String] = [:], projectSounds: [String: String] = [:],
                        sessionSounds: [String: String] = [:], muted: [String: Bool] = [:]) -> StoreConfig {
        StoreConfig(showAll: showAll, dndUntil: dndUntil, volume: volume, aliases: aliases,
                    projectSounds: projectSounds, sessionSounds: sessionSounds, muted: muted)
    }

    private func local(_ h: Int, _ m: Int, day: Int = 19) -> Double {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m))!.timeIntervalSince1970 * 1000
    }

    private func historyEntry(_ id: String, pid: Int, endedAt: Double, sessionId: String = "", endReason: String = "exit",
                              entrypoint: String = "cli", hidden: Bool = false, name: String = "", where whereText: String = "shop") -> HistoryEntry {
        HistoryEntry(id: id, pid: pid, sessionId: sessionId, cwd: "", where: whereText, name: name,
                     endedAt: endedAt, endReason: endReason, entrypoint: entrypoint, hidden: hidden)
    }

    private func run(_ id: String, _ st: String, _ extra: [String: Any] = [:]) -> (String, [String: Any]) {
        var dict: [String: Any] = ["id": id, "state": st, "type": "Explore", "description": "Run \(id)", "startedAt": NOW - 300000]
        if st != "running" && st != "needs" { dict["endedAt"] = NOW - 60000 }
        dict.merge(extra) { _, new in new }
        return (id, dict)
    }

    private func withAgents(_ runs: (String, [String: Any])...) -> [String: Any] {
        Dictionary(uniqueKeysWithValues: runs)
    }

    // MARK: - Tests

    func testRowsAreTheLiveSessionsMostUrgentFirstHistoryComesFromTheGivenEntries() {
        let sessions = bySessions(
            row(1, "working", ["tool": "Edit"]),
            row(2, "needs", ["needsReason": "Needs permission: Bash"]),
            row(3, "ended", ["endedAt": NOW - 60000, "since": NOW - 60000]),
            row(4, "done", ["project": "site", "branch": "main"]),
            row(5, "idle", ["entrypoint": "sdk-py"])
        )
        let history = [historyEntry("3:1", pid: 3, endedAt: NOW - 60000, name: "fix login")]
        let m = PopupModel.build(sessions: sessions, history: history, config: config(), now: NOW)
        XCTAssertEqual(m.rows.map { [$0.key, $0.state.rawValue, String($0.dimmed)] }, [
            ["2", "needs", "false"], ["4", "done", "false"], ["1", "working", "false"],
        ])
        XCTAssertEqual(m.header.title, "3 sessions")
        XCTAssertEqual(m.header.counts, "1 needs you, 1 done, 1 working")
        XCTAssertEqual(m.header.top, .needs)
        XCTAssertEqual(m.rows[0].line, "Needs permission: Bash · 2m")
        XCTAssertEqual(m.rows[1].where, "site · main")
        XCTAssertEqual(m.rows[2].line, "Working 2m · Edit")
        XCTAssertEqual(m.history, [HistoryModel(key: "3:1", resumable: false, where: "shop", name: "fix login",
                                                when: "1m ago", reason: "exited")])
        let all = PopupModel.build(sessions: sessions, history: history, config: config(showAll: true), now: NOW)
        XCTAssertEqual(all.rows.count, 4)
        XCTAssertTrue(all.showAll)
        XCTAssertFalse(all.openAtLogin)
        XCTAssertTrue(PopupModel.build(sessions: sessions, config: config(), now: NOW, openAtLogin: true).openAtLogin)
    }

    func testARowCarriesItsAliasSoundMuteFlagAndResumeCommand() {
        let sessions = bySessions(
            row(7, "done", ["firstPrompt": "fix the tray hover"]),
            row(8, "idle", ["sessionId": NSNull(), "project": NSNull(), "cwd": "C:\\tmp\\scratch"])
        )
        let cfg = config(aliases: ["s7": "hover fix"], projectSounds: ["shop": "synth:harp"], muted: ["s7": true])
        let rows = PopupModel.build(sessions: sessions, config: cfg, now: NOW).rows
        let a = rows[0], b = rows[1]
        XCTAssertEqual(a.where, "shop · hover fix")
        XCTAssertEqual(a.name, "")
        XCTAssertEqual(a.alias, "hover fix")
        XCTAssertEqual(a.sound, SoundChip(id: "synth:harp", label: "Harp", from: .project))
        XCTAssertTrue(a.muted)
        XCTAssertEqual(a.resume, "claude --resume s7")
        XCTAssertEqual(a.project, "shop")
        XCTAssertEqual(b.where, "scratch")
        XCTAssertEqual(b.resume, "")
        XCTAssertFalse(b.muted)
        XCTAssertEqual(b.sound.from, .default)
    }

    func testASessionOverrideShowsOnTheChipAndHiddenRowsStayOut() {
        let catalog = Sounds.builtIn + [SoundEntry(id: "custom:ping.ogg", label: "ping", group: "Custom", file: URL(fileURLWithPath: "x"))]
        let sessions = bySessions(row(1, "idle"), row(2, "working", ["hidden": true]))
        let m = PopupModel.build(sessions: sessions, config: config(sessionSounds: ["s1": "custom:ping.ogg"]), catalog: catalog, now: NOW)
        XCTAssertEqual(m.rows.map { $0.key }, ["1"])
        XCTAssertEqual(m.rows[0].sound, SoundChip(id: "custom:ping.ogg", label: "ping", from: .session))
        XCTAssertEqual(m.groups.map { $0.name }, ["Built-in", "Custom"])
        // Picker sounds carry no file path: PickerSound has no such field.
        XCTAssertEqual(m.groups[1].sounds, [PickerSound(id: "custom:ping.ogg", label: "ping")])
    }

    func testHeaderShowsDoNotDisturbVolumeAsAPercentageAndAnEmptyState() {
        let until = NOW + 30 * 60000
        let m = PopupModel.build(sessions: [:], config: config(dndUntil: until, volume: 0.456), now: NOW, hooksInstalled: false)
        XCTAssertEqual(m.header.title, "No sessions")
        XCTAssertEqual(m.header.counts, "")
        XCTAssertTrue(m.header.dnd.on)
        XCTAssertNotNil(m.header.dnd.until.range(of: #"^\d\d:\d\d$"#, options: .regularExpression))
        XCTAssertEqual(m.volume, 46)
        XCTAssertFalse(m.hooksInstalled)
        XCTAssertEqual(PopupModel.build(sessions: [:], config: config(dndUntil: NOW - 1, volume: 7), now: NOW).header.dnd,
                       PopupModel.DND(on: false, until: ""))
        XCTAssertEqual(PopupModel.build(sessions: [:], config: config(volume: 7), now: NOW).volume, 100)
    }

    func testEachReasonFocusGivesForAWindowThatStayedPutHasAPlainNotice() {
        XCTAssertEqual(PopupModel.focusNotice("no process", row: nil), "Its process has ended")
        XCTAssertEqual(PopupModel.focusNotice("process gone", row: nil), "Its process has ended")
        XCTAssertEqual(PopupModel.focusNotice("no window (claude < zsh)", row: nil), "Couldn't find its window")
        XCTAssertEqual(PopupModel.focusNotice("no window (no chain)", row: nil), "Couldn't find its window")
        XCTAssertEqual(PopupModel.focusNotice("open failed: no such app", row: nil), "Couldn't show its window")
        XCTAssertEqual(PopupModel.focusNotice(nil, row: nil), "Couldn't show its window")
        // Remote Control bridges and SDK runs have no window at all.
        XCTAssertEqual(PopupModel.focusNotice("no window (claude < node)", row: row(1, "idle", ["entrypoint": "sdk-cli"])),
                       "It runs in the background, with no window")
        XCTAssertEqual(PopupModel.focusNotice("no window (no chain)", row: row(1, "idle", ["entrypoint": "sdk-py"])),
                       "It runs in the background, with no window")
        XCTAssertEqual(PopupModel.focusNotice("no window (no chain)", row: row(1, "idle")), "Couldn't find its window")
    }

    func testEachResultCodePlayerGivesForASilentPreviewHasAPlainNotice() {
        XCTAssertEqual(PopupModel.soundNotice("output"), "No sound: the audio output didn't start")
        XCTAssertEqual(PopupModel.soundNotice("no-answer"), "No sound: the sound player didn't answer")
        XCTAssertEqual(PopupModel.soundNotice("file"), "Couldn't play that sound file")
        XCTAssertEqual(PopupModel.soundNotice("volume"), "Volume is at 0%")
        XCTAssertEqual(PopupModel.soundNotice("missing"), "Couldn't play that sound")
        XCTAssertEqual(PopupModel.soundNotice("other"), "Couldn't play that sound")
        XCTAssertEqual(PopupModel.soundNotice(nil), "Couldn't play that sound")
    }

    func testBackgroundRowsAreFlaggedSoThePopupHidesTheirExpandButton() {
        let sessions = bySessions(row(1, "idle"), row(2, "idle", ["entrypoint": "sdk-cli"]), row(3, "idle", ["entrypoint": "claude-desktop"]))
        let m = PopupModel.build(sessions: sessions, config: config(showAll: true), now: NOW)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: m.rows.map { ($0.key, $0.background) }),
                       ["1": false, "2": true, "3": false])
    }

    func testHistoryListsAtMost20PastSessionsNewestFirstAndHidesHiddenOnesUnlessAsked() {
        let history = (0..<22).map { i in
            historyEntry("\(i):x", pid: i, endedAt: NOW - Double(i) * 60000, endReason: "process gone",
                         entrypoint: i == 5 ? "sdk-cli" : "cli", hidden: i == 3)
        }
        let m = PopupModel.build(sessions: [:], history: history, config: config(), now: NOW)
        XCTAssertEqual(m.history.count, 20)
        XCTAssertEqual(m.history[0].key, "0:x")
        XCTAssertEqual(m.history[0].when, "just now")
        XCTAssertEqual(m.history[0].reason, "process ended")
        XCTAssertFalse(m.history.contains { $0.key == "3:x" }, "a forgotten session stays out")
        XCTAssertFalse(m.history.contains { $0.key == "5:x" }, "SDK runs stay out unless shown")
        // The history item carries exactly these six fields.
        let json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(m.history[1])) as! [String: Any]
        XCTAssertEqual(json.keys.sorted(), ["key", "name", "reason", "resumable", "when", "where"])
        let all = PopupModel.build(sessions: [:], history: history, config: config(showAll: true), now: NOW)
        XCTAssertTrue(all.history.contains { $0.key == "5:x" })
        XCTAssertEqual(all.history.count, 20)
    }

    func testAClaudeDesktopRowSaysSoSoItsButtonCanNameTheApp() {
        let sessions = bySessions(row(1, "idle", ["entrypoint": "claude-desktop"]), row(2, "idle", ["entrypoint": "cli"]))
        let m = PopupModel.build(sessions: sessions, config: config(), now: NOW)
        XCTAssertEqual(m.rows.map { [$0.key, String($0.desktop)] }.sorted { $0[0] < $1[0] }, [["1", "true"], ["2", "false"]])
    }

    func testARowWithNoListableRunsHasNoAgentsModel() {
        let sessions = bySessions(
            row(1, "working"),
            row(2, "working", ["agents": withAgents(run("x", "running", ["description": NSNull()]))])
        )
        let m = PopupModel.build(sessions: sessions, config: config(), now: NOW)
        XCTAssertEqual(m.rows.map { $0.agents }, [nil, nil])
    }

    func testTheAgentsModelCountsOpenRunsAndListsThemFirstNestedRunsUnderTheirParent() {
        let sessions = bySessions(row(1, "done", ["agents": withAgents(
            run("old", "done", ["endedAt": NOW - 600000]),
            run("new", "stopped", ["endedAt": NOW - 60000]),
            run("bg", "running", ["type": "general-purpose", "background": true, "tool": "Agent", "toolSummary": "Inner"]),
            run("kid", "needs", ["parentAgentId": "bg", "startedAt": NOW - 30000])
        )]))
        let a = PopupModel.build(sessions: sessions, config: config(), now: NOW).rows[0].agents!
        XCTAssertEqual(a.items.map { [$0.id, String($0.depth), $0.text, $0.time] }, [
            ["bg", "0", "Run bg · Agent", "5m"],
            ["kid", "1", "Run kid", "needs you"],
            ["new", "0", "Run new", "stopped 1m ago"],
            ["old", "0", "Run old", "10m ago"],
        ])
        XCTAssertEqual(a.running, 2)
        XCTAssertEqual(a.total, 4)
        XCTAssertTrue(a.needs)
        XCTAssertEqual(a.title, "Subagents: 2 running, 2 finished")
        XCTAssertTrue(a.items[0].title.contains("Runs in the background"))
    }

    func testEndedSessionsLeaveTheLiveRowsSoTheyCarryNoAgentsPill() {
        let sessions = bySessions(row(1, "ended", ["endedAt": NOW - 1000, "agents": withAgents(run("a", "stopped"))]))
        let m = PopupModel.build(sessions: sessions, config: config(), now: NOW)
        XCTAssertEqual(m.rows, [])
        XCTAssertEqual(m.history, [])
    }

    func testAHistoryEntryIsResumableOnlyWhenItKeptASessionId() {
        let history = [
            historyEntry("1:a", pid: 1, endedAt: NOW - 1000, sessionId: "abc"),
            historyEntry("2:b", pid: 1, endedAt: NOW - 1000),
        ]
        let m = PopupModel.build(sessions: [:], history: history, config: config(), now: NOW)
        XCTAssertEqual(m.history.map { $0.resumable }, [true, false])
    }
}

final class HistoryEntryHostIdTests: XCTestCase {
    func testHostSessionIdDefaultsToEmptyForOlderSaves() throws {
        let old = #"{"id":"1:2","pid":1,"where":"shop","name":"","endedAt":2,"endReason":"exit","entrypoint":"claude-desktop","hidden":false}"#
        let e = try JSONDecoder().decode(HistoryEntry.self, from: Data(old.utf8))
        XCTAssertEqual(e.hostSessionId, "")
    }

    func testHostSessionIdRoundTrips() throws {
        let e = HistoryEntry(id: "1:2", pid: 1, sessionId: "s", cwd: "/w", where: "shop", name: "", endedAt: 2,
                             endReason: "exit", entrypoint: "claude-desktop", hidden: false, hostSessionId: "local_abc-1")
        let back = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back, e)
    }
}
