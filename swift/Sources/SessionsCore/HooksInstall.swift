import Foundation

/// Adds and removes the tray's hooks in ~/.claude/settings.json, ported from
/// hooks-install.js. Every session on this machine reads that file, so: back
/// it up first, refuse to write when it does not parse, touch only entries
/// that are ours, and write it atomically. Every other hook stays as it is.
///
/// Ours means either the old Node-style entry (its path contains the reporter
/// marker) or a new entry whose command runs `cs-report`. The command to
/// install is a parameter, so tests use temp files and the app passes the
/// path to its own `cs-report` binary.
///
/// Key order and array order are kept on every read and write, as JSON.stringify
/// does for the JS version, so an uninstall leaves the file as it was.

// MARK: - Ordered JSON

public struct SettingsJSONMember: Equatable {
    public var key: String
    public var value: SettingsJSON

    public init(key: String, value: SettingsJSON) {
        self.key = key
        self.value = value
    }
}

/// A JSON value whose objects keep their key order.
public indirect enum SettingsJSON: Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SettingsJSON])
    case object([SettingsJSONMember])

    /// Builds an object from literal pairs, in the order given.
    public static func obj(_ pairs: KeyValuePairs<String, SettingsJSON>) -> SettingsJSON {
        .object(pairs.map { SettingsJSONMember(key: $0.key, value: $0.value) })
    }

    public var members: [SettingsJSONMember]? {
        if case .object(let m) = self { return m }
        return nil
    }

    public var items: [SettingsJSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    /// The value under `key` when this is an object.
    public func get(_ key: String) -> SettingsJSON? {
        members?.first { $0.key == key }?.value
    }
}

/// Settings-object edits that keep position: replace in place, or append.
extension Array where Element == SettingsJSONMember {
    mutating func setValue(_ key: String, _ value: SettingsJSON) {
        if let i = firstIndex(where: { $0.key == key }) {
            self[i].value = value
        } else {
            append(SettingsJSONMember(key: key, value: value))
        }
    }

    mutating func removeValue(_ key: String) {
        removeAll { $0.key == key }
    }

    func value(_ key: String) -> SettingsJSON? {
        first { $0.key == key }?.value
    }
}

public enum SettingsJSONCodec {
    public enum ParseError: Error, Equatable {
        case invalid(String)
    }

    /// Parses JSON text, keeping object key order. Rejects trailing garbage.
    public static func parse(_ text: String) throws -> SettingsJSON {
        var p = Parser(scalars: Array(text.unicodeScalars))
        p.skipSpace()
        let v = try p.value()
        p.skipSpace()
        guard p.atEnd else { throw ParseError.invalid("unexpected content at offset \(p.pos)") }
        return v
    }

    /// Mirrors JSON.stringify(value, null, 2): two-space indent, `"key": value`,
    /// empty containers on one line. The caller swaps newlines for CRLF if needed.
    public static func pretty(_ value: SettingsJSON) -> String {
        var out = ""
        write(value, indent: 0, into: &out)
        return out
    }

    private static func write(_ v: SettingsJSON, indent: Int, into out: inout String) {
        switch v {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let d): out += formatNumber(d)
        case .string(let s): out += quote(s)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += String(repeating: " ", count: indent + 2)
                write(item, indent: indent + 2, into: &out)
                out += i < items.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: " ", count: indent) + "]"
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            out += "{\n"
            for (i, m) in members.enumerated() {
                out += String(repeating: " ", count: indent + 2) + quote(m.key) + ": "
                write(m.value, indent: indent + 2, into: &out)
                out += i < members.count - 1 ? ",\n" : "\n"
            }
            out += String(repeating: " ", count: indent) + "}"
        }
    }

    private static func formatNumber(_ d: Double) -> String {
        if d.isFinite, d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var pos = 0

        var atEnd: Bool { pos >= scalars.count }

        mutating func skipSpace() {
            while pos < scalars.count, [" ", "\t", "\n", "\r"].contains(scalars[pos]) { pos += 1 }
        }

        mutating func value() throws -> SettingsJSON {
            guard pos < scalars.count else { throw ParseError.invalid("unexpected end") }
            switch scalars[pos] {
            case "{": return try object()
            case "[": return try array()
            case "\"": return .string(try string())
            case "t": try literal("true"); return .bool(true)
            case "f": try literal("false"); return .bool(false)
            case "n": try literal("null"); return .null
            default: return .number(try number())
            }
        }

        mutating func literal(_ word: String) throws {
            for u in word.unicodeScalars {
                guard pos < scalars.count, scalars[pos] == u else { throw ParseError.invalid("bad literal at \(pos)") }
                pos += 1
            }
        }

        mutating func object() throws -> SettingsJSON {
            pos += 1
            var members: [SettingsJSONMember] = []
            skipSpace()
            if pos < scalars.count, scalars[pos] == "}" { pos += 1; return .object(members) }
            while true {
                skipSpace()
                guard pos < scalars.count, scalars[pos] == "\"" else { throw ParseError.invalid("expected key at \(pos)") }
                let key = try string()
                skipSpace()
                guard pos < scalars.count, scalars[pos] == ":" else { throw ParseError.invalid("expected : at \(pos)") }
                pos += 1
                skipSpace()
                // Duplicate keys: the last one wins, in the first one's place, as JSON.parse does.
                let v = try value()
                if let i = members.firstIndex(where: { $0.key == key }) {
                    members[i].value = v
                } else {
                    members.append(SettingsJSONMember(key: key, value: v))
                }
                skipSpace()
                guard pos < scalars.count else { throw ParseError.invalid("unterminated object") }
                if scalars[pos] == "," { pos += 1; continue }
                if scalars[pos] == "}" { pos += 1; return .object(members) }
                throw ParseError.invalid("expected , or } at \(pos)")
            }
        }

        mutating func array() throws -> SettingsJSON {
            pos += 1
            var items: [SettingsJSON] = []
            skipSpace()
            if pos < scalars.count, scalars[pos] == "]" { pos += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try value())
                skipSpace()
                guard pos < scalars.count else { throw ParseError.invalid("unterminated array") }
                if scalars[pos] == "," { pos += 1; continue }
                if scalars[pos] == "]" { pos += 1; return .array(items) }
                throw ParseError.invalid("expected , or ] at \(pos)")
            }
        }

        mutating func string() throws -> String {
            pos += 1
            var out = String.UnicodeScalarView()
            while pos < scalars.count {
                let u = scalars[pos]
                pos += 1
                if u == "\"" { return String(out) }
                if u == "\\" {
                    guard pos < scalars.count else { break }
                    let e = scalars[pos]
                    pos += 1
                    switch e {
                    case "\"", "\\", "/": out.append(e)
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "b": out.append("\u{08}")
                    case "f": out.append("\u{0C}")
                    case "u":
                        guard pos + 4 <= scalars.count,
                              let code = UInt32(String(String.UnicodeScalarView(scalars[pos..<pos + 4])), radix: 16)
                        else { throw ParseError.invalid("bad \\u escape") }
                        pos += 4
                        out.append(Unicode.Scalar(code) ?? "\u{FFFD}")
                    default: throw ParseError.invalid("bad escape")
                    }
                } else {
                    out.append(u)
                }
            }
            throw ParseError.invalid("unterminated string")
        }

        mutating func number() throws -> Double {
            let start = pos
            while pos < scalars.count, "+-.eE0123456789".unicodeScalars.contains(scalars[pos]) { pos += 1 }
            let text = String(String.UnicodeScalarView(scalars[start..<pos]))
            guard let d = Double(text) else { throw ParseError.invalid("bad number at \(start)") }
            return d
        }
    }
}

// MARK: - Pure edits

public enum HooksInstall {
    public static let marker = "claudesessions/reporter/report.js"
    /// The new binary's name. A command that runs it is ours too.
    public static let binaryName = "cs-report"
    public static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification",
                                "Stop", "StopFailure", "SessionEnd", "SubagentStart", "SubagentStop"]
    public static let hookTimeoutSeconds = 10

    /// A hook removed from one event, with the group's matcher it sat under.
    public struct Removed: Equatable {
        public let event: String
        public let matcher: SettingsJSON?
        public let hook: SettingsJSON
    }

    /// A hook 0.1.0 moved aside in its stash file.
    public struct Stashed: Equatable {
        public let event: String
        public let matcher: SettingsJSON?
        public let hook: SettingsJSON
    }

    public struct Status: Equatable {
        public let installed: Bool
        public let partial: Bool
        public let events: [String]
    }

    /// Text a hook runs, as one string: its command, then its string args.
    static func hookText(_ h: SettingsJSON?) -> String {
        guard let h = h else { return "" }
        var parts: [String] = []
        if let c = h.get("command")?.stringValue { parts.append(c) }
        for a in h.get("args")?.items ?? [] {
            if let s = a.stringValue { parts.append(s) }
        }
        return parts.joined(separator: " ")
    }

    /// True for the tray's own hooks: the old Node reporter path, or a command
    /// whose executable is `cs-report`. Any other hook is not ours.
    public static func isOurs(_ h: SettingsJSON?) -> Bool {
        let text = hookText(h).replacingOccurrences(of: "\\", with: "/").lowercased()
        if text.contains(marker) { return true }
        // cs-report as its own path segment or token, with optional quotes or .exe.
        let pattern = #"(^|[/"'\s])cs-report(\.exe)?(["'\s]|$)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Removes hooks matching `pred` from every event, returning the removed ones.
    static func removeHooks(_ hooks: inout [SettingsJSONMember], _ pred: (SettingsJSON) -> Bool) -> [Removed] {
        var removed: [Removed] = []
        for member in hooks {
            guard case .array(let groups) = member.value else { continue }
            var kept: [SettingsJSON] = []
            for group in groups {
                guard let gm = group.members, let inner = group.get("hooks")?.items else {
                    kept.append(group)
                    continue
                }
                var stay: [SettingsJSON] = []
                for h in inner {
                    if pred(h) {
                        removed.append(Removed(event: member.key, matcher: group.get("matcher"), hook: h))
                    } else {
                        stay.append(h)
                    }
                }
                if !stay.isEmpty {
                    var updated = gm
                    updated.setValue("hooks", .array(stay))
                    kept.append(.object(updated))
                }
            }
            if !kept.isEmpty {
                hooks.setValue(member.key, .array(kept))
            } else {
                hooks.removeValue(member.key)
            }
        }
        return removed
    }

    static func hooksObject(_ settings: SettingsJSON) -> [SettingsJSONMember] {
        settings.get("hooks")?.members ?? []
    }

    static func ourGroup(command: String) -> SettingsJSON {
        .obj([
            "hooks": .array([.obj([
                "type": .string("command"),
                "command": .string(command),
                "async": .bool(true),
                "timeout": .number(Double(hookTimeoutSeconds)),
            ])]),
        ])
    }

    /// Settings with the tray's hooks added, replacing any older copy (Node or cs-report).
    public static func applyInstall(_ settings: SettingsJSON, command: String) -> SettingsJSON {
        var out = settings.members ?? []
        var hooks = hooksObject(settings)
        _ = removeHooks(&hooks, isOurs)
        for event in events {
            var list: [SettingsJSON] = []
            if case .array(let existing)? = hooks.value(event) { list = existing }
            list.append(ourGroup(command: command))
            hooks.setValue(event, .array(list))
        }
        out.setValue("hooks", .object(hooks))
        return .object(out)
    }

    /// Settings with the tray's hooks removed and any hooks 0.1.0 stashed put back.
    public static func applyUninstall(_ settings: SettingsJSON, stashed: [Stashed] = [])
        -> (settings: SettingsJSON, removed: Int, restored: Int) {
        var out = settings.members ?? []
        let hadHooksKey = out.value("hooks") != nil
        var hooks = hooksObject(settings)
        let removed = removeHooks(&hooks, isOurs)
        var restored = 0
        for s in stashed.reversed() {
            var groups: [SettingsJSON] = []
            if case .array(let existing)? = hooks.value(s.event) { groups = existing }
            let text = hookText(s.hook)
            let already = groups.contains { g in
                (g.get("hooks")?.items ?? []).contains { hookText($0) == text }
            }
            if already { continue }
            var group: [SettingsJSONMember] = []
            if let m = s.matcher { group.append(SettingsJSONMember(key: "matcher", value: m)) }
            group.append(SettingsJSONMember(key: "hooks", value: .array([s.hook])))
            hooks.setValue(s.event, .array([.object(group)] + groups))
            restored += 1
        }
        if hadHooksKey || !hooks.isEmpty { out.setValue("hooks", .object(hooks)) }
        return (.object(out), removed.count, restored)
    }

    public static func hookStatus(_ settings: SettingsJSON) -> Status {
        let hooks = hooksObject(settings)
        let present = events.filter { ev in
            guard case .array(let groups)? = hooks.value(ev) else { return false }
            return groups.contains { g in (g.get("hooks")?.items ?? []).contains(where: isOurs) }
        }
        return Status(installed: present.count == events.count,
                      partial: !present.isEmpty && present.count < events.count,
                      events: present)
    }
}

// MARK: - Disk

public enum HooksInstallError: Error, Equatable, CustomStringConvertible {
    case notParsing(String)
    case notObject(String)
    case changedWhileInstalling(String)
    case notOurs(String)

    public var description: String {
        switch self {
        case .notParsing(let f): return "\(f) does not parse; not touching it"
        case .notObject(let f): return "\(f) is not a JSON object; not touching it"
        case .changedWhileInstalling(let f): return "\(f) changed while installing; try again"
        case .notOurs(let c): return "hook command \(c) is not recognised as ours; it could never be removed"
        }
    }
}

public enum HooksInstallFiles {
    /// Reads settings.json. A missing file is an empty object with no text; a
    /// file that does not parse throws, so nothing gets written.
    public static func readSettings(_ file: URL) throws -> (text: String?, settings: SettingsJSON) {
        guard FileManager.default.fileExists(atPath: file.path) else { return (nil, .object([])) }
        let raw = try String(contentsOf: file, encoding: .utf8)
        let text = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        let settings: SettingsJSON
        do {
            settings = try SettingsJSONCodec.parse(text)
        } catch {
            throw HooksInstallError.notParsing(file.path)
        }
        guard case .object = settings else { throw HooksInstallError.notObject(file.path) }
        return (raw, settings)
    }

    /// `2026-12-19-101112`, UTC, as the JS stamp() makes it.
    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: date)
    }

    /// Writes settings unless the file changed since `before` was read. Backs up
    /// an existing file first, keeps CRLF line endings, and writes atomically.
    static func writeSettings(_ file: URL, before: String?, settings: SettingsJSON) throws {
        let fm = FileManager.default
        let now = fm.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : nil
        guard now == before else { throw HooksInstallError.changedWhileInstalling(file.path) }
        if before != nil {
            let backup = file.deletingLastPathComponent()
                .appendingPathComponent("\(file.lastPathComponent).bak-claudesessions-\(stamp())")
            try Data(contentsOf: file).write(to: backup)
        }
        let eol = (before ?? "").contains("\r\n") ? "\r\n" : "\n"
        let body = SettingsJSONCodec.pretty(settings).replacingOccurrences(of: "\n", with: eol) + eol
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Reads the hooks a 0.1.0 install stashed; none when there is no stash file.
    public static func readStash(_ file: URL) -> [HooksInstall.Stashed] {
        guard let data = try? Data(contentsOf: file),
              let root = try? SettingsJSONCodec.parse(String(decoding: data, as: UTF8.self)),
              let items = root.get("hooks")?.items
        else { return [] }
        return items.compactMap { s in
            guard let event = s.get("event")?.stringValue, let hook = s.get("hook") else { return nil }
            return HooksInstall.Stashed(event: event, matcher: s.get("matcher"), hook: hook)
        }
    }

    /// Adds the tray's hooks with `command`. Returns whether the file changed.
    @discardableResult
    public static func install(settingsFile: URL, command: String) throws -> Bool {
        // Hooks are found again by this command; one without our marker could never be removed.
        guard HooksInstall.isOurs(.obj(["command": .string(command)])) else {
            throw HooksInstallError.notOurs(command)
        }
        let (text, settings) = try readSettings(settingsFile)
        let next = HooksInstall.applyInstall(settings, command: command)
        if next == settings { return false }
        try writeSettings(settingsFile, before: text, settings: next)
        return true
    }

    /// Removes the tray's hooks and puts back stashed ones; deletes the stash file.
    public static func uninstall(settingsFile: URL, stashFile: URL)
        throws -> (removed: Int, restored: Int) {
        let (text, settings) = try readSettings(settingsFile)
        let result = HooksInstall.applyUninstall(settings, stashed: readStash(stashFile))
        if result.settings != settings {
            try writeSettings(settingsFile, before: text, settings: result.settings)
        }
        try? FileManager.default.removeItem(at: stashFile)
        return (result.removed, result.restored)
    }

    public static func status(settingsFile: URL) throws -> HooksInstall.Status {
        HooksInstall.hookStatus(try readSettings(settingsFile).settings)
    }

    /// Brings an install up to date with `command`. Does nothing when the hooks
    /// were never installed or were removed, so hooks you took out stay out.
    public static func upgrade(settingsFile: URL, command: String)
        throws -> (upgraded: Bool, reason: String, settingsChanged: Bool?) {
        let (_, settings) = try readSettings(settingsFile)
        let s = HooksInstall.hookStatus(settings)
        if !s.installed && !s.partial { return (false, "not installed", nil) }
        let current = HooksInstall.applyInstall(settings, command: command) == settings
        if s.installed && current { return (false, "current", nil) }
        let changed = try install(settingsFile: settingsFile, command: command)
        return (true, s.partial ? "events" : "command", changed)
    }
}
