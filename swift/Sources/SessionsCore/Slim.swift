import Foundation

// Port of reporter/report.js: builds the event the tray receives from one hook's stdin JSON.
// JS semantics are kept on purpose: strings are UTF-16 code units (lone surrogates survive),
// object keys keep insertion order, and JSON.stringify is reproduced exactly, so the bytes on
// the wire and in spool.jsonl match what the Node reporter writes.

public typealias JSString = [UInt16]

/// A JSON value as the Node reporter sees it. `nil` stands for JS `undefined` (a missing key).
public enum JSValue: Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(JSString)
    case array([JSValue])
    case object([JSPair])
}

public struct JSPair: Equatable {
    public var key: JSString
    public var value: JSValue

    public init(key: JSString, value: JSValue) {
        self.key = key
        self.value = value
    }
}

extension JSValue {
    /// JS truthiness.
    public var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let d): return d != 0 && !d.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }

    public var asString: JSString? {
        if case .string(let s) = self { return s }
        return nil
    }

    /// True for `typeof x === 'object'` values that are not null (arrays included).
    public var isObjectLike: Bool {
        switch self {
        case .array, .object: return true
        default: return false
        }
    }

    /// Named property read. Arrays and scalars have no named properties here.
    public func prop(_ name: String) -> JSValue? {
        guard case .object(let pairs) = self else { return nil }
        let key = u16(name)
        return pairs.first(where: { $0.key == key })?.value
    }
}

extension Optional where Wrapped == JSValue {
    /// `x?.name` for a value that may be `undefined`.
    public func prop(_ name: String) -> JSValue? {
        guard let v = self else { return nil }
        return v.prop(name)
    }
}

fileprivate func u16(_ s: String) -> JSString { Array(s.utf16) }

fileprivate func jsv(_ s: JSString?) -> JSValue? {
    guard let s = s else { return nil }
    return .string(s)
}

/// Fields of an object in insertion order. A nil value is `undefined` and is left out, as JSON.stringify does.
fileprivate struct Fields {
    var pairs: [JSPair] = []

    mutating func set(_ key: String, _ value: JSValue?) {
        guard let value = value else { return }
        pairs.append(JSPair(key: u16(key), value: value))
    }
}

/// The task-notification summary: only the id and the status leave the reporter.
public struct TaskNotice: Equatable {
    public var id: JSString?
    public var status: JSString?

    public init(id: JSString?, status: JSString?) {
        self.id = id
        self.status = status
    }
}

public enum Slim {
    // MARK: - JS string helpers

    /// ECMAScript WhiteSpace and LineTerminator, the set that \s and trim() use.
    static func isJSSpace(_ c: UInt16) -> Bool {
        switch c {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A,
             0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    public static func jsTrim(_ s: JSString) -> JSString {
        var a = 0
        var b = s.count
        while a < b && isJSSpace(s[a]) { a += 1 }
        while b > a && isJSSpace(s[b - 1]) { b -= 1 }
        return Array(s[a..<b])
    }

    /// clip(s, n): collapse whitespace, trim, and cut to n units with an ellipsis at n-1.
    public static func clip(_ v: JSString?, _ n: Int) -> JSString? {
        guard let raw = v else { return nil }
        var collapsed: JSString = []
        var inSpace = false
        for c in raw {
            if isJSSpace(c) {
                if !inSpace { collapsed.append(0x20) }
                inSpace = true
            } else {
                collapsed.append(c)
                inSpace = false
            }
        }
        let s = jsTrim(collapsed)
        if s.isEmpty { return nil }
        if s.count > n { return Array(s[0..<(n - 1)]) + [0x2026] }
        return s
    }

    /// firstLine(s): the first non-blank line, trimmed, with ** __ and backticks removed.
    public static func firstLine(_ v: JSString?) -> JSString? {
        guard let s = v else { return nil }
        var line: JSString? = nil
        for piece in s.split(separator: 0x0A, omittingEmptySubsequences: false) {
            let t = jsTrim(Array(piece))
            if !t.isEmpty {
                line = t
                break
            }
        }
        guard let l = line else { return nil }
        var out: JSString = []
        var i = 0
        while i < l.count {
            let c = l[i]
            let next: UInt16 = i + 1 < l.count ? l[i + 1] : 0
            if (c == 0x2A || c == 0x5F) && next == c {
                i += 2
                continue
            }
            if c == 0x60 {
                i += 1
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// id(s): at most 64 units, and nothing for an empty or non-string value.
    public static func idText(_ v: JSString?) -> JSString? {
        guard let s = v, !s.isEmpty else { return nil }
        return Array(s.prefix(64))
    }

    static func id(_ v: JSValue?) -> JSString? {
        idText(v?.asString)
    }

    /// Node's path.basename for posix paths.
    static func basename(_ p: JSString) -> JSString {
        var end = p.count
        while end > 0 && p[end - 1] == 0x2F { end -= 1 }
        if end == 0 { return [] }
        var start = end
        while start > 0 && p[start - 1] != 0x2F { start -= 1 }
        return Array(p[start..<end])
    }

    /// Node's path.join for posix paths: drop empty parts, join with "/", resolve "." and "..".
    static func joinPath(_ parts: [JSString]) -> JSString {
        let nonEmpty = parts.filter { !$0.isEmpty }
        if nonEmpty.isEmpty { return [0x2E] }
        var joined: JSString = []
        for (n, part) in nonEmpty.enumerated() {
            if n > 0 { joined.append(0x2F) }
            joined += part
        }
        let isAbs = joined.first == 0x2F
        let dots: JSString = [0x2E, 0x2E]
        var stack: [JSString] = []
        for seg in joined.split(separator: 0x2F, omittingEmptySubsequences: true) {
            let part = Array(seg)
            if part == [0x2E] { continue }
            if part == dots {
                if let last = stack.last, last != dots {
                    stack.removeLast()
                } else if !isAbs {
                    stack.append(part)
                }
                continue
            }
            stack.append(part)
        }
        var out: JSString = isAbs ? [0x2F] : []
        out += Array(stack.joined(separator: [0x2F]))
        return out.isEmpty ? [0x2E] : out
    }

    // MARK: - Tool and subagent helpers

    /// toolSummary(name, input): the question asked, the file touched, or the command run.
    public static func toolSummary(_ name: JSString?, _ input: JSValue?) -> JSString? {
        guard let inp = input, inp.isObjectLike else { return nil }
        if name == u16("AskUserQuestion") {
            guard case .array(let questions)? = inp.prop("questions") else { return clip(nil, 120) }
            let first: JSValue? = questions.first
            return clip(first.prop("question")?.asString, 120)
        }
        if name == u16("ExitPlanMode") { return u16("Plan ready for review") }
        let file: JSValue? = inp.prop("file_path")?.isTruthy == true ? inp.prop("file_path") : inp.prop("notebook_path")
        if let f = file?.asString {
            return clip(basename(f), 80)
        }
        for key in ["description", "command", "pattern", "url", "query", "prompt"] {
            if let v = inp.prop(key), v.isTruthy {
                return clip(v.asString, 80)
            }
        }
        return nil
    }

    private static func endsWithJsonl(_ t: JSString) -> Bool {
        let tail = Array(t.suffix(6)).map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 | 0x20 : $0 }
        return tail == u16(".jsonl")
    }

    /// Where Claude Code keeps a subagent's meta file, next to the session transcript.
    public static func agentMetaPath(_ transcript: JSString?, _ agentId: JSString?) -> JSString? {
        guard let t = transcript, endsWithJsonl(t) else { return nil }
        guard let a = agentId, !a.isEmpty else { return nil }
        let word = a.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2D
        }
        guard word else { return nil }
        let base = Array(t[0..<(t.count - 6)])
        return joinPath([base, u16("subagents"), u16("agent-") + a + u16(".meta.json")])
    }

    /// A background task reporting back arrives as a prompt; only its id and status leave the reporter.
    public static func taskNotice(_ prompt: JSValue?) -> TaskNotice? {
        guard let s = prompt?.asString, startsWith(s, 0, u16("<task-notification>")) else { return nil }
        func tag(_ name: String) -> JSString? {
            let open = u16("<\(name)>")
            let close = u16("</\(name)>")
            var pos = 0
            while let at = indexOf(s, open, from: pos) {
                let start = at + open.count
                var end = start
                while end < s.count && s[end] != 0x3C { end += 1 }
                let length = end - start
                if length >= 1 && length <= 100 && startsWith(s, end, close) {
                    return jsTrim(Array(s[start..<end]))
                }
                pos = at + 1
            }
            return nil
        }
        return TaskNotice(id: idText(tag("task-id")), status: idText(tag("status")))
    }

    private static func startsWith(_ s: JSString, _ at: Int, _ prefix: JSString) -> Bool {
        guard at + prefix.count <= s.count else { return false }
        return Array(s[at..<(at + prefix.count)]) == prefix
    }

    private static func indexOf(_ s: JSString, _ needle: JSString, from: Int) -> Int? {
        guard !needle.isEmpty, s.count >= needle.count else { return nil }
        var i = from
        while i + needle.count <= s.count {
            if startsWith(s, i, needle) { return i }
            i += 1
        }
        return nil
    }

    /// The parent's side of a subagent launch: what it asked for and, once known, the agent it got.
    static func spawnInfo(_ p: JSValue?) -> JSValue {
        let input: JSValue? = p.prop("tool_input").flatMap { $0.isObjectLike ? $0 : nil }
        let res: JSValue? = p.prop("tool_response").flatMap { $0.isObjectLike ? $0 : nil }
        let background = res.prop("isAsync") == .bool(true) || input.prop("run_in_background") == .bool(true)
        var f = Fields()
        f.set("description", jsv(clip(input.prop("description")?.asString, 120)))
        f.set("type", jsv(id(input.prop("subagent_type"))))
        f.set("background", .bool(background))
        f.set("agentId", jsv(id(res.prop("agentId"))))
        f.set("status", jsv(id(res.prop("status"))))
        return .object(f.pairs)
    }

    private static func taskNoticeValue(_ t: TaskNotice) -> JSValue {
        var f = Fields()
        f.set("id", jsv(t.id))
        f.set("status", jsv(t.status))
        return .object(f.pairs)
    }

    // MARK: - CLAUDE_PID

    /// JS Number(text) for the env var. NaN means it did not parse.
    static func jsNumber(_ s: String) -> Double {
        let t = String(decoding: jsTrim(u16(s)), as: UTF16.self)
        if t.isEmpty { return 0 }
        let lower = t.lowercased()
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where lower.hasPrefix(prefix) {
            let body = lower.dropFirst(2)
            guard !body.isEmpty, let v = UInt64(body, radix: radix) else { return .nan }
            return Double(v)
        }
        if t == "Infinity" || t == "+Infinity" { return .infinity }
        if t == "-Infinity" { return -.infinity }
        let pattern = "^[+-]?(\\d+\\.?\\d*|\\.\\d+)([eE][+-]?\\d+)?$"
        guard t.range(of: pattern, options: .regularExpression) != nil else { return .nan }
        return Double(t) ?? .nan
    }

    static func pidValue(_ raw: String?, ppid: Int) -> Double {
        let n = raw.map(jsNumber) ?? .nan
        return (n.isNaN || n == 0) ? Double(ppid) : n
    }

    // MARK: - slim()

    /// The fields the tray uses, built from one hook payload. Mirrors report.js slim().
    public static func slim(_ p: JSValue, env: [String: String], ppid: Int, now: Double) -> JSValue {
        let pv: JSValue? = p
        let event = pv.prop("hook_event_name")
        var ev = Fields()
        ev.set("v", .number(1))
        ev.set("ts", .number(now))
        ev.set("event", event)
        ev.set("sessionId", pv.prop("session_id"))
        ev.set("cwd", pv.prop("cwd"))
        ev.set("pid", .number(pidValue(env["CLAUDE_PID"], ppid: ppid)))
        ev.set("entrypoint", env["CLAUDE_CODE_ENTRYPOINT"].map { JSValue.string(u16($0)) })
        ev.set("termProgram", env["TERM_PROGRAM"].map { JSValue.string(u16($0)) })
        ev.set("agentId", jsv(id(pv.prop("agent_id"))))
        ev.set("agentType", jsv(id(pv.prop("agent_type"))))
        if id(pv.prop("agent_id")) != nil {
            ev.set("agentMetaPath", jsv(agentMetaPath(pv.prop("transcript_path")?.asString, pv.prop("agent_id")?.asString)))
        }

        let kind: String? = event?.asString.map { String(decoding: $0, as: UTF16.self) }
        switch kind {
        case "SessionStart"?:
            ev.set("source", pv.prop("source"))
            ev.set("model", pv.prop("model"))
        case "UserPromptSubmit"?:
            let notice = taskNotice(pv.prop("prompt"))
            ev.set("taskNotice", notice.map(taskNoticeValue))
            if notice == nil {
                ev.set("prompt", jsv(clip(pv.prop("prompt")?.asString, 160)))
            }
        case "PreToolUse"?, "PostToolUse"?, "PermissionRequest"?:
            let toolName = pv.prop("tool_name")
            ev.set("tool", toolName)
            ev.set("toolSummary", jsv(toolSummary(toolName?.asString, pv.prop("tool_input"))))
            ev.set("toolUseId", jsv(pv.prop("tool_use_id")?.asString.map { Array($0.prefix(64)) }))
            if toolName?.asString == u16("Agent") || toolName?.asString == u16("Task") {
                ev.set("spawn", spawnInfo(pv))
            }
        case "SubagentStop"?:
            ev.set("lastMessage", jsv(clip(firstLine(pv.prop("last_assistant_message")?.asString), 200)))
        case "Notification"?:
            ev.set("notificationType", pv.prop("notification_type"))
            ev.set("message", jsv(clip(pv.prop("message")?.asString, 200)))
        case "Stop"?:
            ev.set("stopHookActive", .bool(pv.prop("stop_hook_active")?.isTruthy ?? false))
            ev.set("lastMessage", jsv(clip(firstLine(pv.prop("last_assistant_message")?.asString), 200)))
            let tasks = pv.prop("background_tasks")
            if case .array(let list)? = tasks {
                ev.set("backgroundTasks", .number(Double(list.count)))
                let agents = list
                    .filter { $0.isTruthy && $0.prop("type")?.asString == u16("subagent") }
                    .compactMap { id($0.prop("id")) }
                    .prefix(50)
                ev.set("backgroundAgents", .array(agents.map { JSValue.string($0) }))
            } else {
                ev.set("backgroundTasks", .number(0))
            }
        case "StopFailure"?:
            let err: JSValue? = pv.prop("error") != nil ? pv.prop("error") : pv.prop("message")
            var text: JSString?
            if let e = err {
                if case .string(let s) = e {
                    text = s
                } else {
                    text = JSJSON.stringify(e)
                }
            }
            ev.set("message", jsv(clip(text, 200)))
        case "SessionEnd"?:
            ev.set("reason", pv.prop("reason"))
        default:
            break
        }
        return .object(ev.pairs)
    }
}
