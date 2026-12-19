import XCTest
@testable import SessionsCore

final class RegistryTests: XCTestCase {
    // Shape copied from a real ~/.claude/sessions/<pid>.json (values changed).
    private let real = """
    {"pid":31337,"sessionId":"0f6c1a2e-1111-2222-3333-444455556666","cwd":"U:\\\\work\\\\agents",
     "startedAt":1760900000000,"procStart":"134055000000000000","version":"2.9.1","kind":"interactive",
     "entrypoint":"cli","name":"shop-3fa","nameSource":"derived","status":"waiting",
     "statusUpdatedAt":1760900005000,"updatedAt":1760900005000}
    """

    func testParseEntryReadsTheRealShape() {
        let e = parseRegistryEntry(Data(real.utf8), filePid: 31337)
        XCTAssertEqual(e?.pid, 31337)
        XCTAssertEqual(e?.entrypoint, "cli")
        XCTAssertEqual(e?.status, "waiting")
        XCTAssertEqual(e?.statusUpdatedAt, 1760900005000)
        XCTAssertEqual(e?.nameSource, "derived")
        XCTAssertEqual(e?.procStart, "134055000000000000")
        XCTAssertNil(e?.hostSessionId)
    }

    func testParseEntryKeepsADesktopSessionIdAndDropsAMalformedOne() {
        func withHost(_ host: String) -> Data {
            Data(#"{"pid":31337,"entrypoint":"claude-desktop","hostSessionId":"\#(host)"}"#.utf8)
        }
        XCTAssertEqual(parseRegistryEntry(withHost("local_f8746d1a-0ad8-4ffa-8bda-9fd7ca8189ab"), filePid: 31337)?.hostSessionId,
                       "local_f8746d1a-0ad8-4ffa-8bda-9fd7ca8189ab")
        XCTAssertNil(parseRegistryEntry(withHost("local_x&rm=1"), filePid: 31337)?.hostSessionId)
        XCTAssertNil(parseRegistryEntry(Data(#"{"pid":31337,"hostSessionId":42}"#.utf8), filePid: 31337)?.hostSessionId)
    }

    func testParseEntryToleratesMissingFieldsAndRejectsJunk() {
        let e = parseRegistryEntry(Data(#"{"cwd":"C:\\x","status":"sleeping","updatedAt":5}"#.utf8), filePid: 77)
        XCTAssertEqual(e?.pid, 77)
        XCTAssertNil(e?.status)
        XCTAssertEqual(e?.statusUpdatedAt, 5)
        XCTAssertNil(parseRegistryEntry(Data(#"{"pid": 12"#.utf8), filePid: 12))
        XCTAssertNil(parseRegistryEntry(Data("[]".utf8), filePid: 0))
        XCTAssertNil(parseRegistryEntry(Data("null".utf8), filePid: 5))
    }

    func testSnapshotSkipsKeyFilesAndCountsUnparseableFilesAsPresent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-reg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try real.write(to: dir.appendingPathComponent("31337.json"), atomically: true, encoding: .utf8)
        try #"{"pid": 4"#.write(to: dir.appendingPathComponent("400.json"), atomically: true, encoding: .utf8) // mid-write
        try "SECRET".write(to: dir.appendingPathComponent("31337.abc123.key"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("notes.json"), atomically: true, encoding: .utf8)

        let snap = readRegistrySnapshot(dir)
        XCTAssertTrue(snap.ok)
        XCTAssertEqual(snap.entries.map { $0.pid }, [31337])
        XCTAssertEqual(snap.present.sorted(), [400, 31337])
    }

    func testMissingSessionsFolderReadsAsEmptyNotAnError() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("cs-no-such-dir-\(UUID().uuidString)")
        XCTAssertEqual(readRegistrySnapshot(missing), RegistrySnapshot(ok: true, entries: [], present: []))
    }
}
