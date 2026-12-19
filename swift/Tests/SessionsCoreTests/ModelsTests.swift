import XCTest
@testable import SessionsCore

final class ModelsTests: XCTestCase {
    func testDecodesPreToolUseEventFromReporter() throws {
        // Shape produced by reporter/report.js slim() for a PreToolUse Agent call.
        let json = """
        {"v":1,"ts":1766150400123,"event":"PreToolUse","sessionId":"s1","cwd":"/Users/me/work",
         "pid":4242,"entrypoint":"cli","termProgram":"iTerm.app","tool":"Agent",
         "toolSummary":"Find the config loader","toolUseId":"toolu_01",
         "spawn":{"description":"Find the config loader","type":"Explore","background":false}}
        """.data(using: .utf8)!

        let event = try JSONDecoder().decode(Event.self, from: json)
        XCTAssertEqual(event.v, 1)
        XCTAssertEqual(event.ts, 1766150400123)
        XCTAssertEqual(event.event, "PreToolUse")
        XCTAssertEqual(event.pid, 4242)
        XCTAssertEqual(event.tool, "Agent")
        XCTAssertEqual(event.toolUseId, "toolu_01")
        XCTAssertEqual(event.spawn?.type, "Explore")
        XCTAssertEqual(event.spawn?.background, false)
        XCTAssertNil(event.agentId)
        XCTAssertNil(event.prompt)
    }

    func testRowRoundTrips() throws {
        let run = AgentRun(id: "a1", state: "running", startedAt: 1000, endedAt: nil, lastTs: 1200,
                           depth: 1, pending: ["toolu_02"], tool: "Read", toolSummary: "config.swift",
                           type: "Explore", description: "Find loader", toolUseId: "toolu_01",
                           parentAgentId: nil, background: false, lastMessage: nil,
                           metaDone: true, metaAsked: true)
        let row = Row(pid: 4242, state: .needs, since: 1100, lastHookTs: 1100, lastRegistryTs: nil,
                      missingSince: nil, lastActivity: 1200, registrySeen: true, pending: ["toolu_02"],
                      sessionId: "s1", cwd: "/Users/me/work", project: "work", branch: "main",
                      entrypoint: "cli", termProgram: "iTerm.app", hostSessionId: nil, startedAt: 900,
                      procStart: "123", version: "2.1.0", model: "opus", name: "refactor",
                      regName: "refactor", firstPrompt: "Fix the loader", lastPrompt: nil,
                      lastMessage: nil, backgroundTasks: 0, tool: "AskUserQuestion",
                      toolSummary: "Which file?", error: nil, needsReason: "Question: Which file?",
                      needsTool: "AskUserQuestion", needsWeak: false, needsAlerted: true,
                      doneAlertDue: nil, doneAlerted: nil, seen: nil, endedAt: nil, endReason: nil,
                      hidden: nil, agents: ["a1": run],
                      spawns: [SpawnCall(toolUseId: "toolu_03", by: nil, ts: 1150, type: "Plan",
                                         description: "Plan", background: false)])

        let data = try JSONEncoder().encode(row)
        let decoded = try JSONDecoder().decode(Row.self, from: data)
        XCTAssertEqual(decoded, row)
        XCTAssertEqual(decoded.state, .needs)
        XCTAssertEqual(decoded.agents?["a1"]?.state, "running")
    }

    func testPathsUseGivenBase() {
        let base = URL(fileURLWithPath: "/tmp/fake-home", isDirectory: true)
        XCTAssertEqual(Paths.stateFile(base).path,
                       "/tmp/fake-home/Library/Application Support/ClaudeSessions/state.json")
        XCTAssertEqual(Paths.settingsFile(base).path, "/tmp/fake-home/.claude/settings.json")
    }
}
