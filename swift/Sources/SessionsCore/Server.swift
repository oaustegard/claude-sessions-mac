import Foundation
import Network
import Security

/// Loopback HTTP endpoint the hook reporter posts to, ported from server.js.
/// It listens on 127.0.0.1 only and checks a per-run token, so a web page in a
/// browser cannot post fake sessions to it.
public enum EventServer {
    public static let maxBody = 64 * 1024
    static let maxHeader = 16 * 1024

    /// True for the errors that mean "this port is not ours to use", so the next port is tried.
    static func isPortTaken(_ error: Error) -> Bool {
        if case NWError.posix(let code)? = error as? NWError { return code == .EADDRINUSE || code == .EACCES }
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EADDRINUSE) || ns.code == Int(EACCES))
    }

    /// 24 random bytes as 48 hex characters.
    public static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Exact match in constant time for equal lengths, as crypto.timingSafeEqual.
    public static func tokenMatches(_ given: String?, _ expected: String) -> Bool {
        guard let given = given else { return false }
        let a = Array(given.utf8)
        let b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

/// One accepted event: its `event` name, its integer `pid`, and every field of the body.
public struct ServerEvent {
    public let event: String
    public let pid: Int
    public let fields: [String: Any]
}

/// Server listening on 127.0.0.1. `onEvent` runs on the server's queue, after the 204 is sent.
public final class LoopbackEventServer {
    private let token: String
    private let onEvent: (ServerEvent) -> Void
    private let queue = DispatchQueue(label: "claude-sessions.event-server")
    private var listener: NWListener?
    /// The bound port; 0 until listen() succeeds.
    public private(set) var port: UInt16 = 0

    public init(token: String, onEvent: @escaping (ServerEvent) -> Void) {
        self.token = token
        self.onEvent = onEvent
    }

    /// Tries `firstPort` and the next `tries - 1` ports when one is taken
    /// (EADDRINUSE or EACCES). Port 0 lets the system pick. Returns the bound port.
    public func listen(firstPort: UInt16, tries: Int = 10) async throws -> UInt16 {
        var lastError: Error = NWError.posix(.EADDRINUSE)
        for i in 0..<tries {
            let candidate = firstPort == 0 ? 0 : Int(firstPort) + i
            if candidate > Int(UInt16.max) { break }
            do {
                let bound = try await listenOn(UInt16(candidate))
                port = bound
                return bound
            } catch {
                guard EventServer.isPortTaken(error) else { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    public func close() {
        queue.sync {
            listener?.cancel()
            listener = nil
        }
    }

    private func listenOn(_ p: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        // Only the loopback interface, and only IPv4: that is 127.0.0.1.
        params.requiredInterfaceType = .loopback
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: p) ?? .any)
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    self?.listener = listener
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    guard once.claim() else { return }
                    listener.cancel()
                    cont.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    // MARK: - requests

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        var buffer = Data()
        func readMore() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self = self else { conn.cancel(); return }
                if let data = data { buffer.append(data) }
                switch Request.parse(buffer, maxHeader: EventServer.maxHeader) {
                case .incomplete:
                    if buffer.count > EventServer.maxHeader + EventServer.maxBody || isComplete || error != nil {
                        self.reply(conn, 400)
                    } else {
                        readMore()
                    }
                case .failed(let code):
                    self.reply(conn, code)
                case .complete(let req):
                    self.handle(req, conn: conn)
                }
            }
        }
        readMore()
    }

    private func handle(_ req: Request, conn: NWConnection) {
        let host = req.headers["host"] ?? ""
        if host != "127.0.0.1:\(port)" && host != "localhost:\(port)" { return reply(conn, 403) }
        if req.method != "POST" || req.target != "/event" { return reply(conn, 404) }
        if !EventServer.tokenMatches(req.headers["x-cs-token"], token) { return reply(conn, 403) }
        if req.chunked { return reply(conn, 411) }
        if req.contentLength > EventServer.maxBody || req.body.count > EventServer.maxBody { return reply(conn, 413) }
        guard let obj = try? JSONSerialization.jsonObject(with: req.body, options: [.fragmentsAllowed]) as? [String: Any],
              let event = obj["event"] as? String,
              let pid = LoopbackEventServer.integerValue(obj["pid"])
        else { return reply(conn, 400) }
        reply(conn, 204)
        onEvent(ServerEvent(event: event, pid: pid, fields: obj))
    }

    /// An integer JSON number (not a boolean, not a fraction), as Number.isInteger.
    static func integerValue(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber else { return nil }
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, abs(d) < 9.0e15 else { return nil }
        return Int(d)
    }

    private func reply(_ conn: NWConnection, _ code: Int) {
        let reason: String
        switch code {
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 411: reason = "Length Required"
        case 413: reason = "Payload Too Large"
        default: reason = "Error"
        }
        let head = "HTTP/1.1 \(code) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8), contentContext: .defaultMessage, isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }
}

/// A minimal HTTP/1.1 request, enough for the reporter's POST.
struct Request {
    enum Parsed {
        case incomplete
        case complete(Request)
        case failed(Int)
    }

    let method: String
    let target: String
    let headers: [String: String]   // lower-case names; first value wins
    let body: Data
    let contentLength: Int
    let chunked: Bool

    static func parse(_ data: Data, maxHeader: Int) -> Parsed {
        let terminator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: terminator) else {
            return data.count > maxHeader ? .failed(431) : .incomplete
        }
        guard let head = String(data: data.subdata(in: data.startIndex..<range.lowerBound), encoding: .utf8) else {
            return .failed(400)
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .failed(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .failed(400) }
            let name = line[line.startIndex..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] == nil { headers[name] = value }
        }
        let chunked = (headers["transfer-encoding"] ?? "").lowercased().contains("chunked")
        var contentLength = 0
        if let raw = headers["content-length"] {
            guard let n = Int(raw), n >= 0 else { return .failed(400) }
            contentLength = n
        }
        let bodyStart = range.upperBound
        if !chunked && contentLength > EventServer.maxBody {
            return .complete(Request(method: String(requestLine[0]), target: String(requestLine[1]),
                                     headers: headers, body: Data(), contentLength: contentLength, chunked: false))
        }
        let available = data.count - bodyStart
        if !chunked && available < contentLength { return .incomplete }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        return .complete(Request(method: String(requestLine[0]), target: String(requestLine[1]),
                                 headers: headers, body: body, contentLength: contentLength, chunked: chunked))
    }
}

/// server.json: where the reporter finds the port and token. Ported from store.js.
public enum ServerFile {
    /// Writes `<dataDir>/server.json` atomically with port, token and pid.
    public static func write(dataDir: URL, port: UInt16, token: String, pid: Int32) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let info: [String: Any] = ["port": Int(port), "token": token, "pid": Int(pid)]
        let data = try JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])
        try data.write(to: dataDir.appendingPathComponent("server.json"), options: .atomic)
    }

    /// Removes server.json only if it still carries `token`: a second tray may have taken over.
    public static func remove(dataDir: URL, token: String) {
        let file = dataDir.appendingPathComponent("server.json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["token"] as? String == token
        else { return }
        try? FileManager.default.removeItem(at: file)
    }
}

/// Lets exactly one caller win: a continuation is resumed once even when the
/// listener reports several states from its queue.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    /// True for the first call only.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
