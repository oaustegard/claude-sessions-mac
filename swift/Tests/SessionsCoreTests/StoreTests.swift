import XCTest
@testable import SessionsCore

final class StoreTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private struct Sess: Codable, Equatable { let pid: Int }

    private struct SpoolEvent: Decodable, Equatable {
        let event: String
        let pid: Int
        let ts: Double?
    }

    func testConfigFallsBackToDefaultsAndRoundTrips() throws {
        let file = dir.appendingPathComponent("sub/config.json")
        XCTAssertEqual(loadConfig(file), StoreConfig.defaults)
        XCTAssertEqual(StoreConfig.defaults, StoreConfig(showAll: false, dndUntil: 0, volume: 0.8,
                                                         aliases: [:], projectSounds: [:], sessionSounds: [:], muted: [:]))

        let full = StoreConfig(showAll: true, dndUntil: 5, volume: 0.4, aliases: ["s1": "api"],
                               projectSounds: ["shop": "synth:bell"], sessionSounds: ["s1": "mac:Glass.aiff"],
                               muted: ["s2": true])
        try saveConfig(file, full)
        XCTAssertEqual(loadConfig(file), full)

        // Out-of-range volume is clamped on load; wrong-typed maps are dropped.
        try #"{"volume":7,"aliases":["x"],"muted":null}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(loadConfig(file), StoreConfig(volume: 1))

        try saveConfig(file, StoreConfig(volume: -2))
        XCTAssertEqual(loadConfig(file).volume, 0)

        try "{broken".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(loadConfig(file), StoreConfig.defaults)
    }

    func testHistorySavedWithSessionsLoadsNewestFirstAndKeeps20() throws {
        let file = dir.appendingPathComponent("state.json")
        let saver = StateSaver<Sess>(file: file, delay: 60)
        let hist: StoredHistory = (0..<25).map { i in
            ["id": .string("\(i)"), "endedAt": .number(Double(1000 + i))]
        }
        saver.save(["7": Sess(pid: 7)], history: hist + [["id": .string("bad")]])
        saver.flush()

        XCTAssertEqual(loadState(file, as: Sess.self), ["7": Sess(pid: 7)])
        let back = loadHistory(file)
        XCTAssertEqual(back.count, 20)
        XCTAssertEqual(back[0]["id"], .string("0"))
        XCTAssertEqual(loadHistory(dir.appendingPathComponent("nope.json")), [])

        try #"{"sessions":{},"history":"nope"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(loadHistory(file), [])
    }

    func testStateSaverBatchesWritesAndFlushWritesNow() throws {
        let file = dir.appendingPathComponent("state.json")
        let saver = StateSaver<Sess>(file: file, delay: 60)
        saver.save(["1": Sess(pid: 1)])
        saver.save(["2": Sess(pid: 2)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        saver.flush()
        XCTAssertEqual(loadState(file, as: Sess.self), ["2": Sess(pid: 2)])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
        XCTAssertEqual(loadState(dir.appendingPathComponent("nope.json"), as: Sess.self), [:])
    }

    func testServerFileIsRemovedOnlyByTheTrayThatWroteIt() throws {
        let file = dir.appendingPathComponent("server.json")
        try writeServerFile(file, ["port": JSONValue.number(47860), "token": .string("mine"), "pid": .number(1)])
        removeServerFile(file, token: "other")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        removeServerFile(file, token: "mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testDrainSpoolReturnsOldestFirstIncludingCrashedDrainAndEmptiesFolder() throws {
        let spool = dir.appendingPathComponent("spool.jsonl")
        let lines = [
            #"{"event":"Stop","pid":1,"ts":30}"#,
            #"{"event":"Stop","pid":"#, // cut off
            #"{"event":"UserPromptSubmit","pid":1,"ts":10}"#,
            #"{"event":"x"}"#, // no pid
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: spool, atomically: true, encoding: .utf8)
        try (#"{"event":"SessionStart","pid":1,"ts":5}"# + "\n").write(to: dir.appendingPathComponent("spool.123.jsonl"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("server.json"), atomically: true, encoding: .utf8)

        let events = drainSpool(spool, as: SpoolEvent.self)
        XCTAssertEqual(events.compactMap { $0.ts }, [5, 10, 30])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["server.json"])
        XCTAssertEqual(drainSpool(spool, as: SpoolEvent.self), [])
    }

    func testWriteAtomicLeavesNoTempFile() throws {
        let file = dir.appendingPathComponent("deep/one.json")
        try writeAtomic(Data("{}".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{}")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("deep").path), ["one.json"])
    }
}
