import Foundation
import SessionsCore

// Claude Code hook command: forwards one hook event to the Claude Sessions tray.
// It runs on every hook of every session, so it waits at most 500 ms for the tray,
// appends to spool.jsonl when the tray is down, and exits 0 whatever happens.
// Port of reporter/report.js; the event is built by SessionsCore.Slim.

signal(SIGPIPE, SIG_IGN)
// Hard stop: a hook must never hold up a session.
DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(0) }

let postTimeoutNs: UInt64 = 500_000_000
let spoolMaxBytes = 5 * 1024 * 1024

struct ServerInfo {
    let port: Int
    let token: String
}

func readServer(_ url: URL) -> ServerInfo? {
    guard let data = try? Data(contentsOf: url), let v = JSJSON.parse([UInt8](data)) else { return nil }
    guard case .number(let port)? = v.prop("port"), port >= 1, port <= 65535, port == port.rounded(.towardZero),
          case .string(let token)? = v.prop("token"), !token.isEmpty else { return nil }
    return ServerInfo(port: Int(port), token: String(decoding: token, as: UTF16.self))
}

func statusCode(_ bytes: [UInt8]) -> Int? {
    guard let eol = bytes.firstIndex(of: 0x0A) else { return nil }
    let line = String(decoding: bytes[0..<eol], as: UTF8.self)
    let parts = line.split(separator: " ")
    guard parts.count >= 2, parts[0].hasPrefix("HTTP/") else { return nil }
    return Int(parts[1])
}

func waitFor(_ fd: Int32, _ events: Int32, _ deadline: UInt64) -> Bool {
    let now = DispatchTime.now().uptimeNanoseconds
    guard now < deadline else { return false }
    var pfd = pollfd(fd: fd, events: Int16(events), revents: 0)
    let ms = Int32((deadline - now) / 1_000_000) + 1
    return poll(&pfd, 1, ms) > 0
}

func socketError(_ fd: Int32) -> Int32 {
    var err: Int32 = 0
    var len = socklen_t(MemoryLayout<Int32>.size)
    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
    return err
}

/// POST /event to 127.0.0.1 with the tray's token. True only for a 2xx answer within 500 ms.
func post(_ body: [UInt8], _ server: ServerInfo) -> Bool {
    let deadline = DispatchTime.now().uptimeNanoseconds + postTimeoutNs
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

    var addr = sockaddr_in()
    #if os(macOS)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(server.port).bigEndian
    _ = inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
    let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if rc != 0 {
        guard errno == EINPROGRESS, waitFor(fd, Int32(POLLOUT), deadline), socketError(fd) == 0 else { return false }
    }

    let head = "POST /event HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\n"
        + "content-type: application/json\r\ncontent-length: \(body.count)\r\n"
        + "x-cs-token: \(server.token)\r\nconnection: close\r\n\r\n"
    let out = Array(head.utf8) + body
    var sent = 0
    while sent < out.count {
        let n = out.withUnsafeBytes { raw in write(fd, raw.baseAddress! + sent, out.count - sent) }
        if n > 0 {
            sent += n
            continue
        }
        guard errno == EAGAIN, waitFor(fd, Int32(POLLOUT), deadline) else { return false }
    }

    var reply: [UInt8] = []
    var buf = [UInt8](repeating: 0, count: 1024)
    while true {
        let n = read(fd, &buf, buf.count)
        if n > 0 {
            reply += buf[0..<n]
            if let status = statusCode(reply) { return (200..<300).contains(status) }
            continue
        }
        if n == 0 {
            return statusCode(reply).map { (200..<300).contains($0) } ?? false
        }
        guard errno == EAGAIN, waitFor(fd, Int32(POLLIN), deadline) else { return false }
    }
}

/// Appends one line to spool.jsonl unless the file is already at the cap.
func spool(_ body: [UInt8], dir: URL, file: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
    let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
    guard size < spoolMaxBytes else { return }
    let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o666)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let line = body + [0x0A]
    _ = line.withUnsafeBytes { raw in write(fd, raw.baseAddress, line.count) }
}

let env = ProcessInfo.processInfo.environment
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let payload = JSJSON.parse([UInt8](input)) else { exit(0) }
let now = (Date().timeIntervalSince1970 * 1000).rounded(.down)
let event = Slim.slim(payload, env: env, ppid: Int(getppid()), now: now)
guard event.prop("event")?.isTruthy == true else { exit(0) }

let body = Array(String(decoding: JSJSON.stringify(event), as: UTF16.self).utf8)
if let server = readServer(Paths.serverFile()), post(body, server) {
    exit(0)
}
spool(body, dir: Paths.dataDir(), file: Paths.spoolFile())
exit(0)
