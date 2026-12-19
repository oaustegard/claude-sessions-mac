import XCTest
@testable import SessionsCore

final class DesktopSessionsTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("acct/ws"), withIntermediateDirectories: true)
        return root
    }

    func testFindsTheDesktopIdFromTheCliSessionId() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        try #"{"cliSessionId":"cli-1","title":"a"}"#.write(to: root.appendingPathComponent("acct/ws/local_aaa-111.json"), atomically: true, encoding: .utf8)
        try #"{"cliSessionId":"cli-2"}"#.write(to: root.appendingPathComponent("acct/ws/local_bbb-222.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(DesktopSessions.hostSessionId(forCliSession: "cli-2", root: root), "local_bbb-222")
        XCTAssertEqual(DesktopSessions.hostSessionId(forCliSession: "cli-1", root: root), "local_aaa-111")
    }

    func testMatchesTheLastAssistantSessionAndIgnoresBadFiles() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        try "not json".write(to: root.appendingPathComponent("acct/ws/local_bad.json"), atomically: true, encoding: .utf8)
        try #"{"cliSessionId":"old","lastAssistantCliSessionId":"cli-9"}"#.write(to: root.appendingPathComponent("acct/ws/local_ccc-333.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(DesktopSessions.hostSessionId(forCliSession: "cli-9", root: root), "local_ccc-333")
    }

    func testNilWhenUnknownEmptyOrRootMissing() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(DesktopSessions.hostSessionId(forCliSession: "nope", root: root))
        XCTAssertNil(DesktopSessions.hostSessionId(forCliSession: "", root: root))
        XCTAssertNil(DesktopSessions.hostSessionId(forCliSession: "x", root: root.appendingPathComponent("missing")))
    }
}
