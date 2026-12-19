import Foundation

// Files the tray keeps: state.json (sessions from the last day), config.json
// (choices the user made), server.json (where the reporter posts) and the
// spool the reporter writes while the tray is down. Every write goes to a
// temp file first and is renamed into place, so a crash never leaves half a
// file behind. Ported from store.js.

/// A loosely typed JSON value, used where the stored data is not fixed in shape.
public enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let d = try? c.decode(Double.self) {
            self = .number(d)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    /// The number when it is a whole number, as JS Number.isInteger would accept it.
    public var intValue: Int? {
        guard let d = numberValue, d.isFinite, d == d.rounded(), abs(d) < 9.0e15 else { return nil }
        return Int(d)
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}

/// Past sessions, newest first, as saved. Entries are kept loosely typed.
public typealias StoredHistory = [[String: JSONValue]]

/// Matches state.HISTORY_MAX in the JS app.
public let historyKeep = 20

/// Renames with a few retries, in case another process holds the file for a moment.
func renameRetry(_ from: URL, _ to: URL) throws {
    let tries = 5
    var i = 0
    while true {
        if rename(from.path, to.path) == 0 { return }
        let code = errno
        let retryable = [EPERM, EBUSY, EACCES].contains(code)
        if i >= tries - 1 || !retryable {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        usleep(useconds_t(30_000 * (i + 1)))
        i += 1
    }
}

/// Writes data to a temp file beside `file`, then renames it into place.
public func writeAtomic(_ data: Data, to file: URL) throws {
    let dir = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let tmp = dir.appendingPathComponent("\(file.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
    try data.write(to: tmp)
    do {
        try renameRetry(tmp, file)
    } catch {
        try? FileManager.default.removeItem(at: tmp)
        throw error
    }
}

/// The file's JSON, or nil when it is missing or does not parse.
func readJSONValue(_ file: URL) -> JSONValue? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(JSONValue.self, from: data)
}

private func encodePretty<T: Encodable>(_ value: T) throws -> Data {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try enc.encode(value)
}

// MARK: - config

/// The choices the user made. Defaults match DEFAULT_CONFIG in store.js.
/// The string and bool maps drop values of any other type on load.
public struct StoreConfig: Codable, Equatable {
    public var showAll: Bool
    public var dndUntil: Double
    public var volume: Double
    public var aliases: [String: String]
    public var projectSounds: [String: String]
    public var sessionSounds: [String: String]
    public var muted: [String: Bool]

    public init(showAll: Bool = false, dndUntil: Double = 0, volume: Double = 0.8,
                aliases: [String: String] = [:], projectSounds: [String: String] = [:],
                sessionSounds: [String: String] = [:], muted: [String: Bool] = [:]) {
        self.showAll = showAll
        self.dndUntil = dndUntil
        self.volume = volume
        self.aliases = aliases
        self.projectSounds = projectSounds
        self.sessionSounds = sessionSounds
        self.muted = muted
    }

    public static let defaults = StoreConfig()
}

/// Config from the file, or the defaults for anything missing or unreadable.
public func loadConfig(_ file: URL) -> StoreConfig {
    let c = readJSONValue(file)?.objectValue ?? [:]
    var out = StoreConfig.defaults
    out.showAll = c["showAll"]?.boolValue == true
    if let d = c["dndUntil"]?.numberValue { out.dndUntil = d }
    if let v = c["volume"]?.numberValue { out.volume = min(1, max(0, v)) }
    out.aliases = c["aliases"]?.objectValue?.compactMapValues { $0.stringValue } ?? [:]
    out.projectSounds = c["projectSounds"]?.objectValue?.compactMapValues { $0.stringValue } ?? [:]
    out.sessionSounds = c["sessionSounds"]?.objectValue?.compactMapValues { $0.stringValue } ?? [:]
    out.muted = c["muted"]?.objectValue?.compactMapValues { $0.boolValue } ?? [:]
    return out
}

public func saveConfig(_ file: URL, _ config: StoreConfig) throws {
    try writeAtomic(try encodePretty(config), to: file)
}

// MARK: - state and history

/// Sessions keyed by pid. Each value that does not decode as S is dropped.
public func loadState<S: Decodable>(_ file: URL, as type: S.Type) -> [String: S] {
    guard let sessions = readJSONValue(file)?.objectValue?["sessions"]?.objectValue else { return [:] }
    var out: [String: S] = [:]
    for (key, value) in sessions {
        guard let data = try? JSONEncoder().encode(value),
              let s = try? JSONDecoder().decode(S.self, from: data) else { continue }
        out[key] = s
    }
    return out
}

/// Past sessions, newest first. Entries that are not objects, or lack a
/// finite endedAt, are dropped; at most historyKeep are returned.
public func loadHistory(_ file: URL) -> StoredHistory {
    guard let s = readJSONValue(file)?.objectValue,
          case .array(let items)? = s["history"] else { return [] }
    let kept: StoredHistory = items.compactMap { item in
        guard let o = item.objectValue, o["endedAt"]?.numberValue != nil else { return nil }
        return o
    }
    return Array(kept.prefix(historyKeep))
}

private struct StateFile<S: Encodable>: Encodable {
    let v: Int
    let savedAt: Double
    let sessions: [String: S]
    let history: StoredHistory
}

/// Saves at most once per `delay` seconds; flush() writes the pending state now.
/// All work runs on the saver's own serial queue.
public final class StateSaver<S: Encodable> {
    private let file: URL
    private let delay: TimeInterval
    private let queue: DispatchQueue
    private let now: () -> Double
    private var pending: (sessions: [String: S], history: StoredHistory)?
    private var work: DispatchWorkItem?

    public init(file: URL, delay: TimeInterval = 1.0, now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.file = file
        self.delay = delay
        self.queue = DispatchQueue(label: "ClaudeSessions.StateSaver")
        self.now = now
    }

    public func save(_ sessions: [String: S], history: StoredHistory = []) {
        queue.async {
            self.pending = (sessions, history)
            if self.work == nil {
                let w = DispatchWorkItem { self.flushNow() }
                self.work = w
                self.queue.asyncAfter(deadline: .now() + self.delay, execute: w)
            }
        }
    }

    /// Writes the pending state now, if there is any.
    public func flush() {
        queue.sync { flushNow() }
    }

    private func flushNow() {
        work?.cancel()
        work = nil
        guard let p = pending else { return }
        pending = nil
        do {
            let body = StateFile(v: 1, savedAt: now(), sessions: p.sessions, history: p.history)
            try writeAtomic(try encodePretty(body), to: file)
        } catch {
            FileHandle.standardError.write(Data("state save failed: \(error.localizedDescription)\n".utf8))
        }
    }
}

// MARK: - server file

/// Writes server.json (or any file the reporter reads) atomically.
public func writeServerFile<T: Encodable>(_ file: URL, _ info: T) throws {
    try writeAtomic(try JSONEncoder().encode(info), to: file)
}

/// Removes server.json only if it is still ours: a second tray may have taken over.
public func removeServerFile(_ file: URL, token: String) {
    guard readJSONValue(file)?.objectValue?["token"]?.stringValue == token else { return }
    try? FileManager.default.removeItem(at: file)
}

// MARK: - spool

/// Takes every event the reporter spooled, oldest first. The live spool is
/// renamed before reading, so a reporter that appends meanwhile starts a new
/// file instead of losing its line. Leftovers from a drain that crashed are
/// picked up too. A line counts only with an integer pid and a string event;
/// each kept line is decoded as E, and lines that fail are skipped.
public func drainSpool<E: Decodable>(_ spoolFile: URL, as type: E.Type,
                                     nowMs: Double = Date().timeIntervalSince1970 * 1000) -> [E] {
    let fm = FileManager.default
    let dir = spoolFile.deletingLastPathComponent()
    let base = spoolFile.deletingPathExtension().lastPathComponent
    if fm.fileExists(atPath: spoolFile.path) {
        let dest = dir.appendingPathComponent("\(base).\(Int64(nowMs)).jsonl")
        do {
            try renameRetry(spoolFile, dest)
        } catch {
            FileHandle.standardError.write(Data("spool rename failed: \(error.localizedDescription)\n".utf8))
        }
    }
    guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }

    func isLeftover(_ name: String) -> Bool {
        let prefix = base + "."
        let suffix = ".jsonl"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return false }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        return middle.allSatisfy { $0.isASCII && $0.isNumber }
    }

    var kept: [(ts: Double, seq: Int, event: E)] = []
    for name in names.filter(isLeftover).sorted() {
        let file = dir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: file) else { continue }
        let text = String(decoding: data, as: UTF8.self)
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let lineData = line.data(using: .utf8),
                  let obj = (try? JSONDecoder().decode(JSONValue.self, from: lineData))?.objectValue,
                  obj["pid"]?.intValue != nil,
                  obj["event"]?.stringValue != nil,
                  let event = try? JSONDecoder().decode(E.self, from: lineData) else { continue }
            kept.append((obj["ts"]?.numberValue ?? 0, kept.count, event))
        }
        try? fm.removeItem(at: file)
    }
    return kept.sorted { $0.ts != $1.ts ? $0.ts < $1.ts : $0.seq < $1.seq }.map { $0.event }
}
