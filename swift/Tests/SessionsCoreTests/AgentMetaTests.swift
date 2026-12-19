import XCTest
@testable import SessionsCore

final class AgentMetaTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cs-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testReadAgentMetaKeepsTheFieldsTheTrayUses() throws {
        let dir = root.appendingPathComponent("s1/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("agent-af0c2bb51a7a272ab.meta.json").path
        let body = #"{"agentType":"Explore","isBuiltIn":false,"description":"Inner listing","toolUseId":"tu1","parentAgentId":"a33","spawnDepth":2,"requestShape":"foreground","requestNonInteractive":true}"#
        try body.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(readAgentMeta(file), AgentMeta(agentType: "Explore", description: "Inner listing", toolUseId: "tu1",
                                                      parentAgentId: "a33", spawnDepth: 2, requestShape: "foreground"))
        try "{ half".write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertNil(readAgentMeta(file))
        XCTAssertNil(readAgentMeta(dir.appendingPathComponent("agent-missing.meta.json").path))
    }

    func testOnlyAMetaFileInsideASubagentsFolderIsRead() {
        XCTAssertTrue(isMetaPath("/Users/h/s1/subagents/agent-a1.meta.json"))
        XCTAssertFalse(isMetaPath("/Users/h/s1/agent-a1.meta.json"))
        XCTAssertFalse(isMetaPath("/Users/h/s1/subagents/settings.json"))
        XCTAssertFalse(isMetaPath("subagents/agent-a1.meta.json"), "relative")
    }

    /// Runs scheduled work when told, and records the delays asked for.
    private final class ManualClock {
        var queue: [() -> Void] = []
        var delays: [Double] = []
        func schedule(_ work: @escaping () -> Void, _ ms: Double) {
            delays.append(ms)
            queue.append(work)
        }
        func drain() {
            while !queue.isEmpty { queue.removeFirst()() }
        }
    }

    func testLookupRetriesUntilTheFileAppearsThenAnswersOnce() {
        let clock = ManualClock()
        var reads = 0
        let lookup = AgentMetaLookup(read: { _ in
            reads += 1
            return reads >= 3 ? AgentMeta(description: "x") : nil
        }, delays: [0, 500, 2000, 5000], schedule: clock.schedule)
        var answers: [AgentMeta?] = []
        lookup.lookup(key: "k", file: "f") { answers.append($0) }
        lookup.lookup(key: "k", file: "f") { answers.append($0) } // already running: dropped
        clock.drain()
        XCTAssertEqual(answers, [AgentMeta(description: "x")])
        XCTAssertEqual(clock.delays, [0, 500, 1500])
    }

    func testLookupGivesUpWithNilAfterTheLastTry() {
        let clock = ManualClock()
        let lookup = AgentMetaLookup(read: { _ in nil }, delays: [0, 10, 20], schedule: clock.schedule)
        var answers: [AgentMeta?] = []
        lookup.lookup(key: "k", file: "f") { answers.append($0) }
        clock.drain()
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(answers[0])
        lookup.lookup(key: "k", file: "f") { answers.append($0) } // free to ask again
        clock.drain()
        XCTAssertEqual(answers.count, 2)
    }
}
