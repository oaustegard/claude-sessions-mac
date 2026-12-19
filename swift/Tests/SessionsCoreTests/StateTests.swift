import XCTest
@testable import SessionsCore

// Port of test/state.test.js and test/agents.test.js.

private let pid = 4242
private let cwdShop = #"C:\work\shop"#

/// One input and the `now` it is reduced with.
private struct Step {
    let input: Input
    let now: Double
}

private struct Feed {
    let sessions: Sessions
    let effects: [Effect]

    /// The row for the test's pid; fails the test if it is missing.
    func row() throws -> Row {
        try XCTUnwrap(sessions[String(pid)])
    }
}

/// Feeds inputs in order and collects every effect.
private func feed(_ steps: [Step], start: Sessions = [:]) -> Feed {
    var sessions = start
    var effects: [Effect] = []
    for step in steps {
        let r = reduce(sessions, step.input, now: step.now)
        sessions = r.sessions
        effects += r.effects
    }
    return Feed(sessions: sessions, effects: effects)
}

private func decode<T: Decodable>(_ type: T.Type, _ dict: [String: Any]) -> T {
    let data = try! JSONSerialization.data(withJSONObject: dict)
    return try! JSONDecoder().decode(T.self, from: data)
}

/// A hook event as the reporter sends it: the JS test's literal, decoded.
private func hook(_ event: String, _ ts: Double, _ extra: [String: Any] = [:], replay: Bool = false) -> Step {
    var base: [String: Any] = [
        "v": 1, "event": event, "ts": ts, "pid": pid,
        "sessionId": "s1", "cwd": cwdShop, "entrypoint": "cli",
    ]
    base.merge(extra) { _, new in new }
    return Step(input: .hook(decode(Event.self, base), replay: replay), now: ts)
}

private func tick(_ now: Double) -> Step {
    Step(input: .tick, now: now)
}

private func reg(_ entries: [[String: Any]], _ now: Double, present: [Int]? = nil) -> Step {
    let list = entries.map { decode(RegistryEntry.self, $0) }
    return Step(input: .registry(RegistrySnapshot(ok: true, entries: list, present: present ?? list.map { $0.pid })), now: now)
}

/// A registry entry for the test's pid, with a status.
private func regStatus(_ status: String, _ statusUpdatedAt: Double, _ now: Double) -> Step {
    reg([["pid": pid, "sessionId": "s1", "status": status, "statusUpdatedAt": statusUpdatedAt, "entrypoint": "cli"]], now)
}

private func alerts(_ effects: [Effect]) -> [AlertKind] {
    effects.compactMap { effect in
        if case let .alert(kind, _) = effect { return kind }
        return nil
    }
}

/// A row as state.json or the JS test literal gives it.
private func mk(_ dict: [String: Any]) -> Row {
    var base: [String: Any] = ["since": 0, "state": "idle"]
    base.merge(dict) { _, new in new }
    return decode(Row.self, base)
}

private func runOf(_ dict: [String: Any]) -> AgentRun {
    var base: [String: Any] = ["id": "x"]
    base.merge(dict) { _, new in new }
    return decode(AgentRun.self, base)
}

private func roundTrip(_ sessions: Sessions) -> Sessions {
    let data = try! JSONEncoder().encode(sessions)
    return try! JSONDecoder().decode(Sessions.self, from: data)
}

// MARK: - state.test.js

final class StateTests: XCTestCase {

    func testPromptRunsStopsAndAlertsDoneAfterDelay() throws {
        let r = feed([
            hook("SessionStart", 1000, ["source": "startup", "model": "claude-opus-5-5"]),
            hook("UserPromptSubmit", 2000, ["prompt": "fix the bug"]),
            hook("PreToolUse", 2100, ["tool": "Edit", "toolSummary": "state.js", "toolUseId": "t1"]),
            hook("PostToolUse", 2200, ["tool": "Edit", "toolUseId": "t1"]),
            hook("Stop", 3000, ["lastMessage": "Fixed it."]),
            tick(3000 + doneDelayMs - 1),
        ])
        let row = try r.row()
        XCTAssertEqual(row.state, .done)
        XCTAssertEqual(alerts(r.effects), [])
        let after = feed([tick(3000 + doneDelayMs)], start: r.sessions)
        XCTAssertEqual(alerts(after.effects), [.done])
        XCTAssertEqual(row.firstPrompt, "fix the bug")
        XCTAssertEqual(row.lastMessage, "Fixed it.")
        XCTAssertEqual(row.model, "claude-opus-5-5")
        // A second tick does not alert again.
        XCTAssertEqual(alerts(feed([tick(9000)], start: after.sessions).effects), [])
    }

    func testStopHookThatForcesContinuationCancelsDoneAlert() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000, ["prompt": "go"]),
            hook("Stop", 2000),
            hook("PreToolUse", 2500, ["tool": "Bash", "toolUseId": "t2"]),
            tick(2000 + doneDelayMs + 10),
        ])
        XCTAssertEqual(try r.row().state, .working)
        XCTAssertEqual(alerts(r.effects), [])
        let end = feed([hook("Stop", 4000, ["stopHookActive": true]), tick(4000 + doneDelayMs)], start: r.sessions)
        XCTAssertEqual(try end.row().state, .done)
        XCTAssertEqual(alerts(end.effects), [.done])
    }

    func testPermissionPromptRegistryWaitingThenNotificationAlertsOnceThenApprovalClears() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000, ["prompt": "deploy"]),
            hook("PreToolUse", 1100, ["tool": "Bash", "toolSummary": "npm publish", "toolUseId": "t1"]),
            reg([["pid": pid, "cwd": cwdShop, "entrypoint": "cli", "status": "waiting", "statusUpdatedAt": 1200]], 1250),
        ])
        XCTAssertEqual(try r.row().state, .needs)
        XCTAssertEqual(try r.row().needsReason, "Needs permission: Bash")
        let n = feed([hook("Notification", 7100, ["notificationType": "permission_prompt", "message": "Claude needs your permission to use Bash"])], start: r.sessions)
        XCTAssertEqual(alerts(n.effects), [.needs])
        XCTAssertEqual(try n.row().needsReason, "Claude needs your permission to use Bash")
        // The fallback tick must not alert a second time.
        XCTAssertEqual(alerts(feed([tick(1200 + needsFallbackMs + 1)], start: n.sessions).effects), [])
        let ok = feed([hook("PostToolUse", 9000, ["tool": "Bash", "toolUseId": "t1"])], start: n.sessions)
        XCTAssertEqual(try ok.row().state, .working)
        XCTAssertNil(try ok.row().needsReason)
    }

    func testNeedsYouAlertsOnTwelveSecondFallbackWhenNoNotificationComes() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("PreToolUse", 1100, ["tool": "AskUserQuestion", "toolSummary": "Which database?", "toolUseId": "q1"]),
            tick(1100 + needsFallbackMs - 1),
        ])
        XCTAssertEqual(try r.row().state, .needs)
        XCTAssertEqual(try r.row().needsReason, "Question: Which database?")
        XCTAssertEqual(alerts(r.effects), [])
        XCTAssertEqual(alerts(feed([tick(1100 + needsFallbackMs)], start: r.sessions).effects), [.needs])
    }

    func testQuestionAnsweredBeforeItsLateNotificationDoesNotAlert() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("PreToolUse", 1100, ["tool": "AskUserQuestion", "toolSummary": "Which?", "toolUseId": "q1"]),
            hook("PostToolUse", 3000, ["tool": "AskUserQuestion", "toolUseId": "q1"]),
            hook("Notification", 7100, ["notificationType": "permission_prompt", "message": "Claude needs your permission to use AskUserQuestion"]),
        ])
        XCTAssertEqual(try r.row().state, .working)
        XCTAssertEqual(alerts(r.effects), [])
    }

    func testAnotherToolFinishingDoesNotClearQuestion() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("PreToolUse", 1100, ["tool": "AskUserQuestion", "toolUseId": "q1"]),
            hook("PostToolUse", 1200, ["tool": "Read", "toolUseId": "r1"]),
        ])
        XCTAssertEqual(try r.row().state, .needs)
    }

    func testExitPlanModeNeedsYouWithPlanReason() throws {
        let r = feed([hook("UserPromptSubmit", 1000), hook("PreToolUse", 1100, ["tool": "ExitPlanMode", "toolUseId": "p1"])])
        XCTAssertEqual(try r.row().state, .needs)
        XCTAssertEqual(try r.row().needsReason, "Plan ready for review")
    }

    func testIdlePromptIsIgnoredSoFinishedTurnAlertsOnce() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("Stop", 2000),
            tick(2000 + doneDelayMs),
            hook("Notification", 65000, ["notificationType": "idle_prompt", "message": "Claude is waiting for your input"]),
            tick(70000),
        ])
        XCTAssertEqual(try r.row().state, .done)
        XCTAssertEqual(alerts(r.effects), [.done])
    }

    func testStopFailureIsErrorWithImmediateAlertClearedByNextPrompt() throws {
        let r = feed([hook("UserPromptSubmit", 1000), hook("StopFailure", 2000, ["message": "rate_limit"])])
        XCTAssertEqual(try r.row().state, .error)
        XCTAssertEqual(try r.row().error, "rate_limit")
        XCTAssertEqual(alerts(r.effects), [.error])
        XCTAssertEqual(try feed([hook("UserPromptSubmit", 3000)], start: r.sessions).row().state, .working)
    }

    func testSubagentToolCallsDoNotMoveMainSession() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("Stop", 2000),
            hook("PreToolUse", 2100, ["tool": "Grep", "agentId": "a1"]),
            hook("PostToolUse", 2200, ["tool": "Grep", "agentId": "a1"]),
        ])
        XCTAssertEqual(try r.row().state, .done)
    }

    func testLatePostToolUseThatLosesRaceWithStopKeepsRowDone() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("PreToolUse", 1900, ["tool": "Bash", "toolUseId": "t1"]),
            hook("Stop", 2000),
            hook("PostToolUse", 1950, ["tool": "Bash", "toolUseId": "t1"]), // arrived late, fired earlier
        ])
        XCTAssertEqual(try r.row().state, .done)
    }

    func testSpooledEventsReplayedOutOfOrderEndInRightStateWithNoAlerts() throws {
        let events = [
            hook("Stop", 5000, ["lastMessage": "second turn done"], replay: true),
            hook("UserPromptSubmit", 1000, ["prompt": "first"], replay: true),
            hook("Stop", 2000, replay: true),
            hook("UserPromptSubmit", 4000, ["prompt": "second"], replay: true),
        ].sorted { $0.now < $1.now }
        let r = feed(events + [tick(9000)])
        let row = try r.row()
        XCTAssertEqual(row.state, .done)
        XCTAssertEqual(row.lastMessage, "second turn done")
        XCTAssertEqual(row.firstPrompt, "first")
        XCTAssertEqual(alerts(r.effects), [])
        // A duplicate of an old event (POST timed out after delivery) changes nothing.
        let dup = feed([hook("UserPromptSubmit", 4000, ["prompt": "second"])], start: r.sessions)
        XCTAssertEqual(try dup.row().state, .done)
    }

    func testReplayedQuestionDoesNotAlertAfterTrayStarts() throws {
        let r = feed([
            hook("PreToolUse", 1000, ["tool": "AskUserQuestion", "toolUseId": "q"], replay: true),
            tick(1000 + needsFallbackMs * 2),
        ])
        XCTAssertEqual(try r.row().state, .needs)
        XCTAssertEqual(alerts(r.effects), [])
    }

    func testCompactKeepsStateClearGoesIdleAndStartsNewConversation() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000, ["prompt": "long job"]),
            hook("SessionStart", 1500, ["source": "compact"]),
        ])
        XCTAssertEqual(try r.row().state, .working)
        let c = feed([hook("Stop", 2000), hook("SessionStart", 3000, ["source": "clear", "sessionId": "s2"])], start: r.sessions)
        XCTAssertEqual(try c.row().state, .idle)
        XCTAssertEqual(try c.row().sessionId, "s2")
        XCTAssertNil(try c.row().firstPrompt)
        XCTAssertEqual(try feed([hook("UserPromptSubmit", 4000, ["prompt": "new topic", "sessionId": "s2"])], start: c.sessions).row().firstPrompt, "new topic")
    }

    func testRegistryHintsNeverOverrideDoneOrErrorAndStaleHintsAreIgnored() throws {
        let r = feed([hook("UserPromptSubmit", 1000), hook("Stop", 2000)])
        let idle = feed([reg([["pid": pid, "status": "idle", "statusUpdatedAt": 2100]], 2200)], start: r.sessions)
        XCTAssertEqual(try idle.row().state, .done)
        let busy = feed([reg([["pid": pid, "status": "busy", "statusUpdatedAt": 2100]], 2200)], start: r.sessions)
        XCTAssertEqual(try busy.row().state, .done)
        let stale = feed([reg([["pid": pid, "status": "waiting", "statusUpdatedAt": 1500]], 2200)], start: r.sessions)
        XCTAssertEqual(try stale.row().state, .done)
        let w = feed([hook("UserPromptSubmit", 3000), reg([["pid": pid, "status": "idle", "statusUpdatedAt": 3500]], 3600)], start: r.sessions)
        XCTAssertEqual(try w.row().state, .idle)
    }

    func testSessionThatStartedBeforeHooksShowsUpFromRegistry() throws {
        let r = feed([reg([[
            "pid": pid, "cwd": #"U:\proj"#, "entrypoint": "cli", "status": "busy", "statusUpdatedAt": 500,
            "startedAt": 100, "name": "my title", "nameSource": "user",
        ]], 1000)])
        XCTAssertEqual(try r.row().state, .working)
        XCTAssertEqual(try r.row().name, "my title")
        let labels = r.effects.filter { if case .needLabels = $0 { return true } else { return false } }
        XCTAssertEqual(labels, [.needLabels(pid: pid, cwd: #"U:\proj"#)])
        let derived = feed([reg([["pid": 7, "cwd": #"U:\p"#, "status": "idle", "name": "p-ab", "nameSource": "derived"]], 1000)])
        XCTAssertNil(derived.sessions["7"]?.name)
        // Claude Desktop writes its title with no nameSource.
        let desktop = feed([reg([["pid": 8, "cwd": "/p", "entrypoint": "claude-desktop", "name": "Ettin query embedder optimization"]], 1000)])
        XCTAssertEqual(desktop.sessions["8"]?.name, "Ettin query embedder optimization")
    }

    func testPromptTheAppInjectedDoesNotBecomeSessionName() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000, ["prompt": "<task-notification> <task-id>b1</task-id> done"]),
            hook("UserPromptSubmit", 2000, ["prompt": "speed up the embedder"]),
        ])
        XCTAssertEqual(try r.row().firstPrompt, "speed up the embedder")
        XCTAssertEqual(try r.row().lastPrompt, "speed up the embedder")
        let lt = feed([hook("UserPromptSubmit", 1000, ["prompt": "is a < b here?"])])
        XCTAssertEqual(try lt.row().firstPrompt, "is a < b here?")
    }

    func testVanishedRegistryFileEndsRowAfter3sDeadPidEndsItAtOnce() throws {
        let entry: [String: Any] = ["pid": pid, "status": "idle", "statusUpdatedAt": 100, "startedAt": 50]
        let r = feed([reg([entry], 1000), reg([], 2000), reg([], 4000)])
        XCTAssertEqual(try r.row().state, .idle)
        XCTAssertEqual(try feed([reg([], 5000)], start: r.sessions).row().state, .ended)
        // A failed read never ends anything.
        let failed = feed(
            [Step(input: .registry(RegistrySnapshot(ok: false, entries: [], present: [])), now: 9000)],
            start: feed([reg([entry], 1000), reg([], 2000)]).sessions
        )
        XCTAssertEqual(try failed.row().state, .idle)
        let dead = feed([hook("UserPromptSubmit", 1000), Step(input: .dead(pids: [pid]), now: 1500)])
        XCTAssertEqual(try dead.row().state, .ended)
        XCTAssertEqual(try dead.row().endReason, "process gone")
    }

    func testLingeringRegistryFileDoesNotReviveKilledSessionButPidReuseDoes() throws {
        let entry: [String: Any] = ["pid": pid, "status": "busy", "statusUpdatedAt": 100, "startedAt": 50]
        let ended = feed([reg([entry], 1000), Step(input: .dead(pids: [pid]), now: 2000)])
        let linger = feed([reg([entry], 3000)], start: ended.sessions)
        XCTAssertEqual(try linger.row().state, .ended)
        let reused = feed([reg([["pid": pid, "status": "idle", "statusUpdatedAt": 5000, "startedAt": 4000, "cwd": #"C:\other"#]], 6000)], start: ended.sessions)
        XCTAssertEqual(try reused.row().state, .idle)
        XCTAssertEqual(try reused.row().cwd, #"C:\other"#)
    }

    func testRecordEndedKeepsEachEndedSessionOnceNewestFirstUpToHistoryMax() throws {
        func ended(_ pid: Int, _ endedAt: Double, _ extra: [String: Any] = [:]) -> Row {
            var d: [String: Any] = ["pid": pid, "state": "ended", "endedAt": endedAt, "cwd": "/w/shop", "sessionId": "s\(pid)"]
            d.merge(extra) { _, new in new }
            return mk(d)
        }
        var history: [HistoryEntry] = []
        var sessions: Sessions = [:]
        for i in 1...(historyMax + 2) {
            let before = sessions
            sessions[String(i)] = ended(i, Double(i) * 1000)
            history = recordEnded(history, before, sessions)
        }
        XCTAssertEqual(history.count, historyMax)
        XCTAssertEqual(history[0].pid, historyMax + 2)
        XCTAssertEqual(history[history.count - 1].pid, 3)
        XCTAssertEqual(recordEnded(history, sessions, sessions), history, "nothing new returns the same list")
        // Two sessions ending in one step are both kept, newest first.
        let pair = recordEnded([], [:], ["1": ended(1, 1000), "2": ended(2, 3000)])
        XCTAssertEqual(pair.map { $0.pid }, [2, 1])
        // A row already recorded as ended is not recorded again.
        XCTAssertEqual(recordEnded(pair, ["2": ended(2, 3000)], ["2": ended(2, 3000)]), pair)
        // The entry keeps the alias the session had when it ended.
        let aliased = recordEnded([], [:], ["9": ended(9, 9000)], aliasOf: { _ in "nightly" })
        XCTAssertEqual(aliased[0].where, "shop · nightly")
    }

    func testHistoryEntryDefaultsSessionIdAndCwdWhenAbsent() throws {
        let json = #"{"id":"4242:9000","pid":4242,"where":"shop","name":"","endedAt":9000,"endReason":"exit","entrypoint":"cli","hidden":false}"#
        let entry = try JSONDecoder().decode(HistoryEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.sessionId, "")
        XCTAssertEqual(entry.cwd, "")
        XCTAssertEqual(entry.where, "shop")
    }

    func testSessionEndEndsRowEndedRowsPurgedAfter10Minutes() throws {
        let r = feed([hook("UserPromptSubmit", 1000), hook("SessionEnd", 2000, ["reason": "other"])])
        XCTAssertEqual(try r.row().state, .ended)
        XCTAssertNotNil(feed([tick(2000 + endedKeepMs - 1)], start: r.sessions).sessions["4242"])
        XCTAssertNil(feed([tick(2000 + endedKeepMs + 1)], start: r.sessions).sessions["4242"])
        // A new event after the end means a new process with the same pid.
        XCTAssertEqual(try feed([hook("UserPromptSubmit", 3000)], start: r.sessions).row().state, .working)
    }

    func testSeenTurnsDoneIntoIdleLabelsApplyOnlyToCurrentCwd() throws {
        let r = feed([hook("UserPromptSubmit", 1000), hook("Stop", 2000), Step(input: .seen(pid: pid), now: 2500)])
        XCTAssertEqual(try r.row().state, .idle)
        XCTAssertEqual(alerts(feed([tick(9000)], start: r.sessions).effects), [])
        let l = feed([
            Step(input: .labels(pid: pid, cwd: cwdShop, project: "shop", branch: "main"), now: 0),
            Step(input: .labels(pid: pid, cwd: #"C:\old"#, project: "old", branch: nil), now: 0),
        ], start: r.sessions)
        XCTAssertEqual(try l.row().project, "shop")
        XCTAssertEqual(try l.row().branch, "main")
    }

    func testSummarizeOrdersByUrgencyAndHidesSdkRunsUnlessAsked() throws {
        let s: Sessions = [
            "1": mk(["pid": 1, "state": "idle", "entrypoint": "cli", "lastActivity": 9]),
            "2": mk(["pid": 2, "state": "needs", "entrypoint": "cli", "lastActivity": 1]),
            "3": mk(["pid": 3, "state": "done", "entrypoint": "cli", "lastActivity": 5]),
            "4": mk(["pid": 4, "state": "needs", "entrypoint": "claude-desktop", "lastActivity": 5]),
            "5": mk(["pid": 5, "state": "ended", "entrypoint": "cli", "lastActivity": 5]),
            "6": mk(["pid": 6, "state": "done", "entrypoint": "sdk-cli", "lastActivity": 7]),
        ]
        let sum = summarize(s, showAll: false)
        XCTAssertEqual(sum.rows.map { $0.pid }, [4, 2, 3, 1])
        XCTAssertEqual(sum.badge, 3)
        XCTAssertEqual(sum.top, .needs)
        XCTAssertEqual(summarize(s, showAll: true).total, 5)
    }

    func testLabelsAndStateLinesReadWell() {
        let row = mk(["pid": 1, "state": "done", "since": 0, "project": "shop", "branch": "checkout",
                      "firstPrompt": String(repeating: "a", count: 60), "backgroundTasks": 2])
        XCTAssertEqual(rowLabel(row), RowLabel(where: "shop · checkout", name: String(repeating: "a", count: 39) + "…"))
        XCTAssertEqual(rowLabel(row, alias: "my alias"), RowLabel(where: "shop · my alias", name: ""))
        XCTAssertEqual(rowLabel(mk(["pid": 9, "cwd": #"C:\x\proj\"#]), alias: "tmp").where, "proj · tmp")
        XCTAssertEqual(rowLabel(mk(["pid": 9]), alias: "tmp").where, "tmp")
        XCTAssertEqual(rowLabel(mk(["pid": 9, "cwd": #"C:\x\proj\"#])).where, "proj")
        XCTAssertEqual(stateLine(row, now: 120000), "Done 2m ago · 2 background tasks")
        XCTAssertEqual(stateLine(mk(["pid": 1, "state": "working", "since": 0, "tool": "Edit"]), now: 360000), "Working 6m · Edit")
        XCTAssertEqual(stateLine(mk(["pid": 1, "state": "needs", "since": 0, "needsReason": "Needs permission: Bash"]), now: 60000), "Needs permission: Bash · 1m")
    }

    func testPruneLoadedDropsOldRowsAndNeverRepeatsAnAlert() throws {
        let now: Double = 100 * 3600 * 1000
        let loaded = pruneLoaded([
            "1": mk(["pid": 1, "state": "done", "lastActivity": now - 1000, "doneAlertDue": now - 500]),
            "2": mk(["pid": 2, "state": "idle", "lastActivity": now - 25 * 3600 * 1000]),
            "3": mk(["pid": 3, "state": "needs", "lastActivity": now - 1000, "needsAlerted": false]),
            "x": mk(["pid": 0, "state": "idle"]), // a key that is not a pid
        ], now: now)
        XCTAssertEqual(loaded.keys.sorted(), ["1", "3"])
        XCTAssertNil(loaded["1"]?.doneAlertDue)
        XCTAssertEqual(loaded["3"]?.needsAlerted, true)
    }

    func testForgetHidesLiveSessionUntilNextPromptAndDropsEndedOne() throws {
        let r = feed([
            hook("SessionStart", 1000),
            hook("UserPromptSubmit", 2000, ["prompt": "go"]),
            hook("Stop", 3000),
            Step(input: .forget(pid: pid), now: 0),
            tick(3000 + doneDelayMs + 10),
        ])
        XCTAssertEqual(try r.row().hidden, true)
        XCTAssertEqual(alerts(r.effects), [])
        XCTAssertEqual(summarize(r.sessions, showAll: true).total, 0)
        let back = feed([hook("UserPromptSubmit", 9000, ["prompt": "again"])], start: r.sessions)
        XCTAssertNil(try back.row().hidden)
        XCTAssertEqual(try back.row().state, .working)
        let ended = feed([hook("SessionEnd", 10000), Step(input: .forget(pid: pid), now: 0)], start: back.sessions)
        XCTAssertNil(ended.sessions["4242"])
        XCTAssertEqual(feed([Step(input: .forget(pid: 1), now: 0)]).effects.count, 0)
    }

    func testClaudeDesktopSessionKeepsIdItsClaudeLinkNeeds() throws {
        let entry: [String: Any] = ["pid": pid, "sessionId": "s1", "entrypoint": "claude-desktop", "hostSessionId": "local_abc-123", "startedAt": 1]
        let row = try feed([reg([entry], 1000)]).row()
        XCTAssertEqual(row.entrypoint, "claude-desktop")
        XCTAssertEqual(row.hostSessionId, "local_abc-123")
    }

    // MARK: - agents.test.js

    func testBackgroundRunIsListedFromLaunchAndFinishesOnSubagentStop() throws {
        var steps = [hook("UserPromptSubmit", 1000, ["prompt": "look around"])]
        steps += launch(1100, "a1", description: "List txt files", background: true)
        steps.append(hook("PreToolUse", 1300, ["tool": "Glob", "agentId": "a1", "agentType": "Explore", "toolUseId": "g1"]))
        let r = feed(steps)
        let row = try r.row()
        XCTAssertEqual(row.state, .working)
        XCTAssertEqual(lines(row), ["running Explore List txt files"])
        XCTAssertEqual(agentText(try XCTUnwrap(row.agents?["a1"])), "List txt files · Glob")
        XCTAssertEqual(row.agents?["a1"]?.background, true)
        XCTAssertEqual(needMeta(r.effects), [.needAgentMeta(pid: pid, agentId: "a1", path: metaPath("a1"))])

        let after = feed([hook("SubagentStop", 1500, ["agentId": "a1", "agentType": "Explore", "lastMessage": "a.txt"])], start: r.sessions)
        XCTAssertEqual(after.sessions["4242"]?.agents?["a1"]?.state, "done")
        XCTAssertEqual(after.sessions["4242"]?.agents?["a1"]?.lastMessage, "a.txt")
        XCTAssertEqual(after.sessions["4242"]?.state, .working, "a run finishing does not move the session")
    }

    func testSubagentEventsNeverMoveSessionOrItsHookClock() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "a1", description: "Background check", background: true)
        steps += [
            hook("Stop", 2000, ["backgroundAgents": ["a1"]]),
            hook("PreToolUse", 2400, ["tool": "Grep", "agentId": "a1", "toolUseId": "g1"]),
            hook("PostToolUse", 2500, ["tool": "Grep", "agentId": "a1", "toolUseId": "g1"]),
            hook("SubagentStop", 2600, ["agentId": "a1"]),
        ]
        let r = feed(steps)
        XCTAssertEqual(try r.row().state, .done)
        XCTAssertEqual(try r.row().lastHookTs, 2000)
        // A parent event that fired before the run's last event is not taken as late.
        let late = feed([hook("Notification", 1900, ["notificationType": "idle_prompt"])], start: r.sessions)
        XCTAssertEqual(try late.row().lastHookTs, 2000)
    }

    func testParallelRunsOfOneTypePairWithTheirAgentCallsInOrder() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("PreToolUse", 1100, ["tool": "Agent", "toolUseId": "tu1", "spawn": ["description": "First", "type": "Explore"]]),
            hook("PreToolUse", 1110, ["tool": "Agent", "toolUseId": "tu2", "spawn": ["description": "Second", "type": "Explore"]]),
            hook("SubagentStart", 1200, ["agentId": "a1", "agentType": "Explore"]),
            hook("SubagentStart", 1210, ["agentId": "a2", "agentType": "Explore"]),
        ])
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.description, "First")
        XCTAssertEqual(r.sessions["4242"]?.agents?["a2"]?.description, "Second")
        // The call's PostToolUse is the truth: it swaps a wrong guess.
        let fixed = feed([hook("PostToolUse", 1500, ["tool": "Agent", "toolUseId": "tu2", "spawn": ["description": "Second", "type": "Explore", "agentId": "a1", "status": "completed"]])], start: r.sessions)
        XCTAssertEqual(fixed.sessions["4242"]?.agents?["a1"]?.description, "Second")
        XCTAssertEqual(fixed.sessions["4242"]?.agents?["a1"]?.state, "done")
        XCTAssertEqual(fixed.sessions["4242"]?.agents?["a2"]?.description, "First")
    }

    func testSubagentStartThatArrivesBeforeItsAgentCallStillPairs() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("SubagentStart", 1100, ["agentId": "a1", "agentType": "Plan"]),
            hook("PreToolUse", 1050, ["tool": "Agent", "toolUseId": "tu1", "spawn": ["description": "Review the plan", "type": "Plan"]]),
        ])
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.description, "Review the plan")
    }

    func testMetaFileFillsInRunAndOutranksAGuess() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("SubagentStart", 1100, ["agentId": "a1", "agentType": "Explore", "agentMetaPath": metaPath("a1")]),
        ])
        XCTAssertEqual(agentRuns(try r.row()), [], "no description yet: hidden")
        let m = feed([meta("a1", ["agentType": "Explore", "description": "Map the auth module", "toolUseId": "tu1", "spawnDepth": 1, "requestShape": "foreground"])], start: r.sessions)
        XCTAssertEqual(lines(try m.row()), ["running Explore Map the auth module"])
        XCTAssertEqual(m.sessions["4242"]?.agents?["a1"]?.background, false)
    }

    func testAgentWithNoAgentCallAndNoMetaFileStaysHidden() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("SubagentStop", 1100, ["agentId": "x1", "agentType": "", "agentMetaPath": metaPath("x1")]),
            meta("x1", nil),
        ])
        XCTAssertEqual(agentRuns(try r.row()), [])
        XCTAssertEqual(r.sessions["4242"]?.agents?["x1"]?.state, "done")
    }

    func testMissingMetaFileIsAskedForAgainWhenRunStops() {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("SubagentStart", 1100, ["agentId": "a1", "agentType": "Explore", "agentMetaPath": metaPath("a1")]),
            meta("a1", nil),
            hook("PreToolUse", 1200, ["tool": "Glob", "agentId": "a1", "agentMetaPath": metaPath("a1"), "toolUseId": "g1"]),
            hook("SubagentStop", 1300, ["agentId": "a1", "agentMetaPath": metaPath("a1")]),
        ])
        XCTAssertEqual(needMeta(r.effects).count, 2)
    }

    func testNestedRunSitsUnderTheRunThatStartedIt() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "p1", description: "Nested spawn test", type: "general-purpose", background: true)
        steps += launch(1400, "c1", description: "Inner listing", by: "p1")
        steps += launch(1600, "a2", description: "Another top run", background: true)
        let r = feed(steps)
        let row = try r.row()
        XCTAssertEqual(lines(row), [
            "running general-purpose Nested spawn test",
            "  running Explore Inner listing",
            "running Explore Another top run",
        ])
        XCTAssertEqual(row.agents?["c1"]?.depth, 2)
    }

    func testParentStopClosesForegroundRunsAndRunsNoLongerInFlight() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "bg", description: "Still going", background: true)
        steps += launch(1200, "gone", description: "Missed its stop", background: true)
        steps += launch(1300, "kid", description: "Under the live one", by: "bg")
        steps += launch(1400, "fg", description: "Foreground")
        steps.append(hook("Stop", 2000, ["backgroundAgents": ["bg"], "backgroundTasks": 1]))
        let r = feed(steps)
        let states = Dictionary(uniqueKeysWithValues: (try r.row().agents ?? [:]).map { ($0.key, $0.value.state) })
        XCTAssertEqual(states, ["bg": "running", "gone": "done", "kid": "running", "fg": "done"])
    }

    func testBackgroundTaskNoticeEndsItsRunWithTheStatusItReports() throws {
        var steps = [hook("UserPromptSubmit", 1000, ["prompt": "sleep"])]
        steps += launch(1100, "a1", description: "Sleeper", type: "general-purpose", background: true)
        steps.append(hook("UserPromptSubmit", 1500, ["taskNotice": ["id": "a1", "status": "killed"]]))
        let r = feed(steps)
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.state, "stopped")
        XCTAssertEqual(try r.row().lastPrompt, "sleep", "a notice is not a prompt")
    }

    func testPromptTypedAfterInterruptedTurnStopsItsForegroundRunsOnly() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "fg", description: "Foreground")
        steps += launch(1200, "bg", description: "Background", background: true)
        steps.append(regStatus("idle", 1500, 1600))
        let r = feed(steps)
        XCTAssertEqual(try r.row().state, .idle)
        XCTAssertEqual(r.sessions["4242"]?.agents?["fg"]?.state, "stopped", "idle with no Stop is an interrupt")
        XCTAssertEqual(r.sessions["4242"]?.agents?["bg"]?.state, "running")
        var typedSteps = launch(1700, "fg2", description: "Again")
        typedSteps.append(hook("UserPromptSubmit", 1650))
        let typed = feed(typedSteps, start: r.sessions)
        XCTAssertEqual(typed.sessions["4242"]?.agents?["bg"]?.state, "running")
    }

    func testPromptSentMidTurnLeavesForegroundRunsRunning() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "fg", description: "Foreground")
        steps.append(hook("UserPromptSubmit", 1500, ["prompt": "also check the tests"]))
        let r = feed(steps)
        XCTAssertEqual(r.sessions["4242"]?.agents?["fg"]?.state, "running")
    }

    func testRunWaitingOnPermissionPromptShowsNeedsYouUntilItsToolFinishes() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "a1", description: "Edit config", type: "general-purpose")
        steps.append(hook("PreToolUse", 1300, ["tool": "Bash", "agentId": "a1", "toolUseId": "b1"]))
        steps.append(hook("Notification", 7300, ["agentId": "a1", "notificationType": "permission_prompt", "message": "Claude needs your permission to use Bash"]))
        let r = feed(steps)
        let run = try XCTUnwrap(r.sessions["4242"]?.agents?["a1"])
        XCTAssertEqual(run.state, "needs")
        XCTAssertEqual(try r.row().state, .needs)
        XCTAssertEqual(agentText(run), "Edit config")
        XCTAssertEqual(agentTime(run, now: 9000), "needs you")
        let ok = feed([hook("PostToolUse", 8000, ["tool": "Bash", "agentId": "a1", "toolUseId": "b1"])], start: r.sessions)
        XCTAssertEqual(ok.sessions["4242"]?.agents?["a1"]?.state, "running")
    }

    func testResumedRunReopens() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "a1", description: "Research", background: true)
        steps.append(hook("SubagentStop", 1500, ["agentId": "a1"]))
        steps.append(hook("SubagentStart", 3000, ["agentId": "a1", "agentType": "Explore"]))
        let r = feed(steps)
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.state, "running")
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.startedAt, 3000)
    }

    func testClearAndSessionEndClearOrStopTheRuns() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        steps += launch(1100, "a1", description: "Research", background: true)
        let r = feed(steps)
        let ended = feed([hook("SessionEnd", 2000, ["reason": "exit"])], start: r.sessions)
        XCTAssertEqual(ended.sessions["4242"]?.agents?["a1"]?.state, "stopped")
        let cleared = feed([hook("SessionStart", 2000, ["sessionId": "s2", "source": "clear"])], start: r.sessions)
        XCTAssertEqual(cleared.sessions["4242"]?.agents?.count ?? -1, 0)
    }

    func testFinishedRunsDropAfterKeepTimeAndSilentOnesStopUnderIdleSession() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
        ] + launch(1100, "done1", description: "Finished", background: true) + [
            hook("SubagentStop", 1200, ["agentId": "done1"]),
        ] + launch(1300, "quiet", description: "Went quiet", background: true) + [
            hook("Stop", 1400, ["backgroundAgents": ["quiet"]]),
        ])
        let kept = feed([tick(1200 + agentKeepMs)], start: r.sessions)
        XCTAssertNotNil(kept.sessions["4242"]?.agents?["done1"])
        let later = feed([tick(1450 + agentStaleMs + 1)], start: r.sessions)
        XCTAssertNil(later.sessions["4242"]?.agents?["done1"])
        XCTAssertEqual(later.sessions["4242"]?.agents?["quiet"]?.state, "stopped")
    }

    func testRowKeepsAtMostAgentsMaxRunsOpenOnesFirst() throws {
        var steps = [hook("UserPromptSubmit", 1000)]
        for i in 0..<(agentsMax + 5) {
            steps += launch(2000 + Double(i) * 1000, "a\(i)", description: "Run \(i)", background: true)
            if i > 0 {
                steps.append(hook("SubagentStop", 2500 + Double(i) * 1000, ["agentId": "a\(i)"]))
            }
        }
        steps.append(tick(60000))
        let r = feed(steps)
        let ids = Set((try r.row().agents ?? [:]).keys)
        XCTAssertEqual(ids.count, agentsMax)
        XCTAssertTrue(ids.contains("a0"), "the open run stays")
        XCTAssertFalse(ids.contains("a1"), "the oldest finished goes")
    }

    func testAgentTimeCountsUpWhileRunningAndSaysHowRunEnded() {
        XCTAssertEqual(agentTime(runOf(["state": "running", "startedAt": 0]), now: 40000), "40s")
        XCTAssertEqual(agentTime(runOf(["state": "running", "startedAt": 0]), now: 180000), "3m")
        XCTAssertEqual(agentTime(runOf(["state": "done", "endedAt": 0]), now: 10000), "just now")
        XCTAssertEqual(agentTime(runOf(["state": "stopped", "endedAt": 0]), now: 120000), "stopped 2m ago")
        XCTAssertEqual(agentTime(runOf(["state": "failed", "endedAt": 0]), now: 120000), "failed 2m ago")
    }

    func testRestartedTrayKeepsRunsAndLetsThemAskForMetaAgain() throws {
        let r = feed([
            hook("UserPromptSubmit", 1000),
            hook("SubagentStart", 1100, ["agentId": "a1", "agentType": "Explore", "agentMetaPath": metaPath("a1")]),
        ])
        XCTAssertEqual(r.sessions["4242"]?.agents?["a1"]?.metaAsked, true)
        let loaded = pruneLoaded(roundTrip(r.sessions), now: 2000)
        XCTAssertEqual(loaded["4242"]?.agents?["a1"]?.metaAsked, false)
        let again = feed([hook("PreToolUse", 2100, ["tool": "Glob", "agentId": "a1", "agentMetaPath": metaPath("a1"), "toolUseId": "g"])], start: loaded)
        XCTAssertEqual(needMeta(again.effects).count, 1)
    }
}

// MARK: - agents.test.js helpers

private func metaPath(_ id: String) -> String {
    #"C:\h\s1\subagents\agent-\#(id).meta.json"#
}

/// The parent's Agent call, then the run's start, as Claude Code sends them.
private func launch(_ ts: Double, _ id: String, description: String? = nil, type: String = "Explore",
                    background: Bool = false, by: String? = nil, toolUseId: String? = nil) -> [Step] {
    let tu = toolUseId ?? "tu-\(id)"
    var spawn: [String: Any] = ["type": type, "background": background]
    if let description { spawn["description"] = description }
    var parent: [String: Any] = [:]
    if let by {
        parent = ["agentId": by, "agentType": "general-purpose", "agentMetaPath": metaPath(by)]
    }
    var pre: [String: Any] = ["tool": "Agent", "toolUseId": tu, "spawn": spawn]
    if let description { pre["toolSummary"] = description }
    pre.merge(parent) { _, new in new }
    var out = [
        hook("PreToolUse", ts, pre),
        hook("SubagentStart", ts + 100, ["agentId": id, "agentType": type, "agentMetaPath": metaPath(id)]),
    ]
    if background {
        var spawnDone = spawn
        spawnDone["agentId"] = id
        spawnDone["status"] = "async_launched"
        var post: [String: Any] = ["tool": "Agent", "toolUseId": tu, "spawn": spawnDone]
        post.merge(parent) { _, new in new }
        out.append(hook("PostToolUse", ts + 150, post))
    }
    return out
}

private func meta(_ agentId: String, _ dict: [String: Any]?) -> Step {
    let m = dict.map { decode(AgentMeta.self, $0) }
    return Step(input: .agentMeta(pid: pid, agentId: agentId, meta: m), now: 0)
}

private func lines(_ row: Row) -> [String] {
    agentRuns(row).map { item in
        let indent = String(repeating: "  ", count: item.depth)
        return "\(indent)\(item.run.state) \(item.run.type ?? "") \(item.run.description ?? "")"
    }
}

private func needMeta(_ effects: [Effect]) -> [Effect] {
    effects.filter { if case .needAgentMeta = $0 { return true } else { return false } }
}
