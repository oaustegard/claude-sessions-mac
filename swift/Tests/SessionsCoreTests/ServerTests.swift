import Foundation
import Network
import XCTest
@testable import SessionsCore

/// Ported from test/server.test.js. These tests need a loopback listener, so they run outside a sandbox.
final class ServerTests: XCTestCase {

    /// Thread-safe collector for events delivered on the server's queue.
    private final class Collected {
        private let lock = NSLock()
        private var items: [ServerEvent] = []
        func add(_ e: ServerEvent) { lock.lock(); items.append(e); lock.unlock() }
        var all: [ServerEvent] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// Sends one raw HTTP request to 127.0.0.1 and returns the status code, or nil when the connection failed.
    private func send(port: UInt16, raw: Data) async -> Int? {
        await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let queue = DispatchQueue(label: "test-client")
            var finished = false
            func finish(_ code: Int?) {
                guard !finished else { return }
                finished = true
                conn.cancel()
                cont.resume(returning: code)
            }
            func receive(_ buffer: Data) {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                    var buf = buffer
                    if let data = data { buf.append(data) }
                    if let text = String(data: buf, encoding: .utf8), let eol = text.range(of: "\r\n") {
                        let parts = text[text.startIndex..<eol.lowerBound].split(separator: " ")
                        finish(parts.count >= 2 ? Int(parts[1]) : nil)
                    } else if complete || error != nil {
                        finish(nil)
                    } else {
                        receive(buf)
                    }
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: raw, completion: .contentProcessed { err in
                        if err != nil { finish(nil) }
                    })
                    receive(Data())
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    /// POST /event with a body and headers. Host defaults to the server's own address, as http.request does.
    private func post(_ port: UInt16, body: Data, headers: [String: String] = [:]) async -> Int? {
        var h: [String: String] = [
            "host": "127.0.0.1:\(port)",
            "content-type": "application/json",
            "content-length": "\(body.count)",
            "connection": "close",
        ]
        for (k, v) in headers { h[k.lowercased()] = v }
        let lines = h.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\r\n")
        var raw = Data("POST /event HTTP/1.1\r\n\(lines)\r\n\r\n".utf8)
        raw.append(body)
        return await send(port: port, raw: raw)
    }

    private func post(_ port: UInt16, json: [String: Any], headers: [String: String] = [:]) async -> Int? {
        await post(port, body: try! JSONSerialization.data(withJSONObject: json), headers: headers)
    }

    func testTokenMatchesComparesExactly() {
        XCTAssertTrue(EventServer.tokenMatches("abc", "abc"))
        XCTAssertFalse(EventServer.tokenMatches("abd", "abc"))
        XCTAssertFalse(EventServer.tokenMatches("ab", "abc"))
        XCTAssertFalse(EventServer.tokenMatches(nil, "abc"))
        XCTAssertEqual(EventServer.newToken().count, 48)
    }

    func testServerAcceptsOnlyTokenBearingEvents() async throws {
        let token = EventServer.newToken()
        let got = Collected()
        let srv = LoopbackEventServer(token: token, onEvent: { got.add($0) })
        let port = try await srv.listen(firstPort: 0)
        defer { srv.close() }

        let ev: [String: Any] = ["event": "Stop", "pid": 12, "ts": 1]
        let status403a = await post(port, json: ev)
        XCTAssertEqual(status403a, 403)
        let status403b = await post(port, json: ev, headers: ["x-cs-token": "wrong"])
        XCTAssertEqual(status403b, 403)
        let status400a = await post(port, body: Data("nope".utf8), headers: ["x-cs-token": token])
        XCTAssertEqual(status400a, 400)
        let status400b = await post(port, json: ["event": "Stop"], headers: ["x-cs-token": token])
        XCTAssertEqual(status400b, 400)
        let status204 = await post(port, json: ev, headers: ["x-cs-token": token])
        XCTAssertEqual(status204, 204)
        // Over the 64 KB cap the server answers 413 and may drop the connection, which the test accepts too.
        let big: [String: Any] = ["event": "x", "pid": 1, "pad": String(repeating: "y", count: 70000)]
        let status413 = await post(port, json: big, headers: ["x-cs-token": token])
        XCTAssertTrue(status413 == 413 || status413 == nil)

        // Events are delivered on the server queue after the 204; wait briefly for the callback.
        try await Task.sleep(nanoseconds: 200_000_000)
        let delivered = got.all
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.event, "Stop")
        XCTAssertEqual(delivered.first?.pid, 12)
        XCTAssertEqual(delivered.first?.fields["ts"] as? Int, 1)
    }

    func testRequestWithForeignHostHeaderIsRefused() async throws {
        let token = EventServer.newToken()
        let srv = LoopbackEventServer(token: token, onEvent: { _ in })
        let port = try await srv.listen(firstPort: 0)
        defer { srv.close() }
        let status = await post(port, json: ["event": "Stop", "pid": 1],
                                headers: ["x-cs-token": token, "host": "evil.example"])
        XCTAssertEqual(status, 403)
    }

    func testListenMovesToNextPortWhenOneIsTaken() async throws {
        let a = LoopbackEventServer(token: "t", onEvent: { _ in })
        let first = try await a.listen(firstPort: 0)
        defer { a.close() }
        let b = LoopbackEventServer(token: "t", onEvent: { _ in })
        defer { b.close() }
        let second = try await b.listen(firstPort: first, tries: 5)
        XCTAssertNotEqual(second, first)
    }

    /// The built `cs-report` delivers to a live server end to end. Needs `swift build` to have built it.
    func testReporterDeliversToLiveServerEndToEnd() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("cs-e2e-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let token = EventServer.newToken()
        let got = Collected()
        let srv = LoopbackEventServer(token: token, onEvent: { got.add($0) })
        let port = try await srv.listen(firstPort: 0)
        defer { srv.close() }
        try ServerFile.write(dataDir: dir, port: port, token: token, pid: 1)

        let reporter = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent().appendingPathComponent("cs-report")
        try XCTSkipUnless(fm.isExecutableFile(atPath: reporter.path), "cs-report is not built: run `swift build` first")
        let process = Process()
        process.executableURL = reporter
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_SESSIONS_DIR"] = dir.path
        env["CLAUDE_PID"] = "555"
        process.environment = env
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let body: [String: Any] = [
            "session_id": "s", "cwd": "C:\\x", "hook_event_name": "Notification",
            "notification_type": "permission_prompt", "message": "needs you",
        ]
        let payload = try JSONSerialization.data(withJSONObject: body)
        let exited = await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            process.terminationHandler = { p in cont.resume(returning: p.terminationStatus) }
            do {
                try process.run()
                stdin.fileHandleForWriting.write(payload)
                try stdin.fileHandleForWriting.close()
            } catch {
                cont.resume(returning: -1)
            }
        }

        XCTAssertEqual(exited, 0)
        try await Task.sleep(nanoseconds: 200_000_000)
        let delivered = got.all
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.pid, 555)
        XCTAssertEqual(delivered.first?.fields["notificationType"] as? String, "permission_prompt")
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("spool.jsonl").path))
    }

    func testServerFileWritesAndRemovesOnlyOwnToken() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("cs-serverfile-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try ServerFile.write(dataDir: dir, port: 4321, token: "mine", pid: 77)
        let file = dir.appendingPathComponent("server.json")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(obj?["port"] as? Int, 4321)
        XCTAssertEqual(obj?["token"] as? String, "mine")
        XCTAssertEqual(obj?["pid"] as? Int, 77)

        ServerFile.remove(dataDir: dir, token: "someone-else")
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        ServerFile.remove(dataDir: dir, token: "mine")
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }
}
