import XCTest
@testable import SessionsCore

/// Port of test/reporter.test.js. Every assertion there has a counterpart here.
final class ReporterTests: XCTestCase {
    private func u(_ s: String) -> JSString { Array(s.utf16) }

    private func text(_ v: JSString?) -> String? {
        v.map { String(decoding: $0, as: UTF16.self) }
    }

    private func parse(_ json: String) -> JSValue {
        guard let v = JSJSON.parse(Array(json.utf8)) else {
            XCTFail("sample JSON does not parse: \(json)")
            return .null
        }
        return v
    }

    /// Common hook fields, like `base` in the Node test. `fields` is extra JSON members.
    private func payload(_ fields: String) -> JSValue {
        parse(#"{"session_id":"s1","cwd":"/Users/me/work","transcript_path":"x","permission_mode":"default",\#(fields)}"#)
    }

    private func slim(_ p: JSValue, env: [String: String] = [:], ppid: Int = 1, now: Double = 1) -> JSValue {
        Slim.slim(p, env: env, ppid: ppid, now: now)
    }

    private func json(_ v: JSValue?) -> String {
        guard let v = v else { return "undefined" }
        return String(decoding: JSJSON.stringify(v), as: UTF16.self)
    }

    private let transcript = #"C:\\Users\\u\\.claude\\projects\\C--work\\s1.jsonl"#

    // MARK: - slim

    func testSlimKeepsThePidFromClaudePidElseTheParentPid() {
        let ev = slim(payload(#""hook_event_name":"Stop""#), env: ["CLAUDE_PID": "4242"], ppid: 99, now: 1000)
        XCTAssertEqual(ev.prop("pid"), .number(4242))
        XCTAssertEqual(slim(payload(#""hook_event_name":"Stop""#), ppid: 99, now: 1000).prop("pid"), .number(99))
    }

    func testSlimNeverForwardsTheWholeToolInput() {
        let content = String(repeating: "x", count: 10000)
        let ev = slim(payload(#""hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"/Users/me/work/secret-plans.md","content":"\#(content)"},"tool_use_id":"t1""#),
                      ppid: 1, now: 1)
        XCTAssertEqual(text(ev.prop("tool")?.asString), "Write")
        XCTAssertEqual(text(ev.prop("toolSummary")?.asString), "secret-plans.md")
        XCTAssertLessThan(json(ev).count, 400)
        XCTAssertNil(ev.prop("tool_input"))
    }

    func testSlimClipsPromptsAndTakesTheFirstLineOfTheLastReply() {
        let longPrompt = String(repeating: "a", count: 500)
        let p = slim(payload(#""hook_event_name":"UserPromptSubmit","prompt":"\#(longPrompt)""#), ppid: 1, now: 1)
        XCTAssertEqual(p.prop("prompt")?.asString?.count, 160)
        let s = slim(payload(#""hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"\n**DONE** Fixed the bug.\n\nMore detail here.","background_tasks":[{},{}]"#),
                     ppid: 1, now: 1)
        XCTAssertEqual(text(s.prop("lastMessage")?.asString), "DONE Fixed the bug.")
        XCTAssertEqual(s.prop("backgroundTasks"), .number(2))
        XCTAssertEqual(s.prop("stopHookActive"), .bool(false))
    }

    func testToolSummaryDescribesQuestionsPlansAndCommands() {
        XCTAssertEqual(text(Slim.toolSummary(u("AskUserQuestion"), parse(#"{"questions":[{"question":"Which one?"}]}"#))), "Which one?")
        XCTAssertEqual(text(Slim.toolSummary(u("ExitPlanMode"), parse(#"{"plan":"..."}"#))), "Plan ready for review")
        XCTAssertEqual(text(Slim.toolSummary(u("Bash"), parse(#"{"command":"npm test","description":"Run tests"}"#))), "Run tests")
        XCTAssertNil(Slim.toolSummary(u("Bash"), .null))
    }

    func testNotificationAndSessionEndFieldsPassThrough() {
        let n = slim(payload(#""hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash""#), ppid: 1, now: 1)
        XCTAssertEqual(text(n.prop("notificationType")?.asString), "permission_prompt")
        XCTAssertEqual(text(n.prop("message")?.asString), "Claude needs your permission to use Bash")
        XCTAssertEqual(text(slim(payload(#""hook_event_name":"SessionEnd","reason":"other""#), ppid: 1, now: 1).prop("reason")?.asString), "other")
    }

    func testSubagentEventsCarryTheRunIdItsTypeAndWhereItsMetaFileIs() {
        let ev = slim(payload(#""transcript_path":"\#(transcript)","hook_event_name":"SubagentStart","agent_id":"a5f8fc021921d6fb4","agent_type":"Explore""#),
                      ppid: 1, now: 1)
        XCTAssertEqual(text(ev.prop("agentId")?.asString), "a5f8fc021921d6fb4")
        XCTAssertEqual(text(ev.prop("agentType")?.asString), "Explore")
        // path.join on posix, as the Node test computes it.
        XCTAssertEqual(text(ev.prop("agentMetaPath")?.asString),
                       #"C:\Users\u\.claude\projects\C--work\s1/subagents/agent-a5f8fc021921d6fb4.meta.json"#)
        let stop = slim(payload(#""transcript_path":"\#(transcript)","hook_event_name":"SubagentStop","agent_id":"a1","agent_type":"Explore","last_assistant_message":"Found **3** files.\nDetail""#),
                        ppid: 1, now: 1)
        XCTAssertEqual(text(stop.prop("lastMessage")?.asString), "Found 3 files.")
    }

    func testAgentMetaPathRefusesIdsThatCouldLeaveTheSubagentsFolder() {
        XCTAssertNil(Slim.agentMetaPath(u(#"C:\Users\u\.claude\projects\C--work\s1.jsonl"#), u(#"..\..\x"#)))
        XCTAssertNil(Slim.agentMetaPath(u("not-a-transcript"), u("a1")))
    }

    func testAnAgentCallReportsTheLaunchAndItsResultNamesTheRun() {
        let prompt = String(repeating: "x", count: 5000)
        let pre = slim(payload(#""hook_event_name":"PreToolUse","tool_name":"Agent","tool_use_id":"tu1","tool_input":{"description":"List txt files","subagent_type":"Explore","run_in_background":true,"prompt":"\#(prompt)"}"#),
                       env: [:], ppid: 1, now: 1)
        XCTAssertEqual(json(pre.prop("spawn")), #"{"description":"List txt files","type":"Explore","background":true}"#)
        XCTAssertLessThan(json(pre).count, 600, "the prompt stays behind")

        let post = slim(payload(#""hook_event_name":"PostToolUse","tool_name":"Agent","tool_use_id":"tu1","tool_input":{"description":"Nested spawn test","subagent_type":"general-purpose"},"tool_response":{"isAsync":true,"status":"async_launched","agentId":"a33fd6c846d77c8b0","prompt":"long"}"#),
                        env: [:], ppid: 1, now: 1)
        XCTAssertEqual(text(post.prop("spawn")?.prop("agentId")?.asString), "a33fd6c846d77c8b0")
        XCTAssertEqual(post.prop("spawn")?.prop("background"), .bool(true), "isAsync wins over the request")
        XCTAssertEqual(text(post.prop("spawn")?.prop("status")?.asString), "async_launched")
    }

    func testStopListsTheSubagentsStillInFlight() {
        let s = slim(payload(#""hook_event_name":"Stop","background_tasks":[{"id":"a33fd6c846d77c8b0","type":"subagent","status":"running","description":"Nested spawn test"},{"id":"b1","type":"shell","status":"running","command":"tail -f log"}]"#),
                     ppid: 1, now: 1)
        XCTAssertEqual(json(s.prop("backgroundAgents")), #"["a33fd6c846d77c8b0"]"#)
        XCTAssertEqual(s.prop("backgroundTasks"), .number(2))
        XCTAssertNil(slim(payload(#""hook_event_name":"Stop""#), ppid: 1, now: 1).prop("backgroundAgents"))
    }

    func testATaskNotificationSendsItsIdAndStatusNeverTheText() {
        let ev = slim(payload(#""hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>aedc600d08a5d20fe</task-id>\n<tool-use-id>tu</tool-use-id>\n<status>killed</status>\n<summary>Agent \"Sleeper\" was stopped</summary>\n<result>secret output</result>""#),
                      ppid: 1, now: 1)
        XCTAssertEqual(json(ev.prop("taskNotice")), #"{"id":"aedc600d08a5d20fe","status":"killed"}"#)
        XCTAssertNil(ev.prop("prompt"))
        let partial = Slim.taskNotice(.string(u("<task-notification>\n<status>completed</status>")))
        XCTAssertEqual(partial, TaskNotice(id: nil, status: u("completed")))
        XCTAssertNil(Slim.taskNotice(.string(u("hello"))))
    }

    // MARK: - Same output as reporter/report.js

    /// The expected strings come from running `slim()` in reporter/report.js on the same payloads,
    /// with CLAUDE_PID=777, CLAUDE_CODE_ENTRYPOINT=cli, TERM_PROGRAM=iTerm.app, ppid 4242 and now 1766150400123.
    func testSlimMatchesTheNodeReporterOnTheSameHookJSON() {
        let env = ["CLAUDE_PID": "777", "CLAUDE_CODE_ENTRYPOINT": "cli", "TERM_PROGRAM": "iTerm.app"]
        let pre = parse(#"{"session_id":"s1","cwd":"/Users/me/work","transcript_path":"/Users/me/.claude/projects/work/s1.jsonl","permission_mode":"default","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"npm test","description":"Run tests"},"tool_use_id":"toolu_01"}"#)
        XCTAssertEqual(json(slim(pre, env: env, ppid: 4242, now: 1766150400123)),
                       #"{"v":1,"ts":1766150400123,"event":"PreToolUse","sessionId":"s1","cwd":"/Users/me/work","pid":777,"entrypoint":"cli","termProgram":"iTerm.app","tool":"Bash","toolSummary":"Run tests","toolUseId":"toolu_01"}"#)

        let stop = parse(#"{"session_id":"s1","cwd":"/Users/me/work","transcript_path":"x","hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"\n**DONE** Fixed the `bug`.\n\nMore.","background_tasks":[{"id":"a1","type":"subagent"},{"id":"b1","type":"shell"}]}"#)
        XCTAssertEqual(json(slim(stop, env: env, ppid: 4242, now: 1766150400123)),
                       #"{"v":1,"ts":1766150400123,"event":"Stop","sessionId":"s1","cwd":"/Users/me/work","pid":777,"entrypoint":"cli","termProgram":"iTerm.app","stopHookActive":false,"lastMessage":"DONE Fixed the bug.","backgroundTasks":2,"backgroundAgents":["a1"]}"#)

        let sub = parse(#"{"session_id":"s1","transcript_path":"C:\\Users\\u\\.claude\\projects\\C--work\\s1.jsonl","hook_event_name":"SubagentStart","agent_id":"a5f8fc021921d6fb4","agent_type":"Explore"}"#)
        XCTAssertEqual(json(slim(sub, env: [:], ppid: 1, now: 1)),
                       #"{"v":1,"ts":1,"event":"SubagentStart","sessionId":"s1","pid":1,"agentId":"a5f8fc021921d6fb4","agentType":"Explore","agentMetaPath":"C:\\Users\\u\\.claude\\projects\\C--work\\s1/subagents/agent-a5f8fc021921d6fb4.meta.json"}"#)
    }

    // MARK: - cs-report process (the hook binary)

    private func reporterBinary() -> URL {
        Bundle(for: ReporterTests.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("cs-report")
    }

    /// Runs the hook binary with the payload on stdin. Returns its exit status and wall time in ms.
    private func runReporter(dir: URL, input: String, extraEnv: [String: String] = [:]) -> (status: Int32, ms: Double) {
        let process = Process()
        process.executableURL = reporterBinary()
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_SESSIONS_DIR"] = dir.path
        env["CLAUDE_PID"] = "777"
        for (k, v) in extraEnv { env[k] = v }
        process.environment = env
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let t0 = Date()
        do {
            try process.run()
        } catch {
            XCTFail("cannot run \(reporterBinary().path): \(error)")
            return (-1, 0)
        }
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        return (process.terminationStatus, Date().timeIntervalSince(t0) * 1000)
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-rep-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testWithNoTrayRunningTheEventGoesToTheSpoolAndTheHookExits0() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = runReporter(dir: dir, input: #"{"session_id":"s1","cwd":"/Users/me/work","transcript_path":"x","permission_mode":"default","hook_event_name":"Stop","stop_hook_active":false}"#)
        XCTAssertEqual(r.status, 0)
        let spool = try String(contentsOf: dir.appendingPathComponent("spool.jsonl"), encoding: .utf8)
        let lines = spool.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 1)
        let ev = try XCTUnwrap(JSJSON.parse(Array(String(lines[0]).utf8)))
        XCTAssertEqual(text(ev.prop("event")?.asString), "Stop")
        XCTAssertEqual(ev.prop("pid"), .number(777))
    }

    func testADeadPortInServerJsonSpoolsWithinTheTimeout() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{"port":1,"token":"x"}"#.write(to: dir.appendingPathComponent("server.json"), atomically: true, encoding: .utf8)
        let r = runReporter(dir: dir, input: #"{"session_id":"s1","cwd":"/Users/me/work","transcript_path":"x","permission_mode":"default","hook_event_name":"UserPromptSubmit","prompt":"hi"}"#)
        XCTAssertEqual(r.status, 0)
        XCTAssertLessThan(r.ms, 2500, "took \(r.ms) ms")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("spool.jsonl").path))
    }

    func testGarbageOnStdinExits0WithoutSpooling() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = runReporter(dir: dir, input: "not json")
        XCTAssertEqual(r.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("spool.jsonl").path))
    }
}
