import Foundation

// Session state machine, ported from state.js.
//
// `reduce(sessions, input, now:)` returns the next sessions and a list of
// effects (alerts, label lookups, meta reads) for the app to run. It never
// reads the clock or the disk: `now` always comes in as an argument.
//
// Rows are keyed by the claude process id (as a decimal string, like the JS
// object keys): /clear and --resume change the session id while the terminal
// tab stays the same.
//
// Naming: JS SCREAMING_CASE constants are lowerCamel here (HISTORY_MAX ->
// historyMax, URGENCY -> urgency, NEEDS_FALLBACK_MS -> needsFallbackMs, ...).
//
// JS `undefined` is nil. JS falsy values ('' and 0) are handled by the
// `truthy*` helpers wherever state.js uses `||` or `if (x)`.

// MARK: - Public types

/// Sessions by process id, as a JS object keyed by pid.
public typealias Sessions = [String: Row]

/// Past sessions for the popup's history panel (state.js recordEnded).
public struct HistoryEntry: Codable, Equatable {
    public var id: String
    public var pid: Int
    /// Saved history may lack these two; they default to "".
    public var sessionId: String
    public var cwd: String
    public var `where`: String
    public var name: String
    public var endedAt: Double
    public var endReason: String
    public var entrypoint: String
    public var hidden: Bool
    /// Claude Desktop's own id for the session (`local_…`); lets an ended Desktop session reopen. Absent in older saves.
    public var hostSessionId: String

    public init(id: String, pid: Int, sessionId: String, cwd: String, `where`: String, name: String,
                endedAt: Double, endReason: String, entrypoint: String, hidden: Bool, hostSessionId: String = "") {
        self.hostSessionId = hostSessionId
        self.id = id
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.where = `where`
        self.name = name
        self.endedAt = endedAt
        self.endReason = endReason
        self.entrypoint = entrypoint
        self.hidden = hidden
    }

    enum CodingKeys: String, CodingKey {
        case id, pid, sessionId, cwd, `where`, name, endedAt, endReason, entrypoint, hidden, hostSessionId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        pid = try c.decode(Int.self, forKey: .pid)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        hostSessionId = try c.decodeIfPresent(String.self, forKey: .hostSessionId) ?? ""
        self.where = try c.decode(String.self, forKey: .where)
        name = try c.decode(String.self, forKey: .name)
        endedAt = try c.decode(Double.self, forKey: .endedAt)
        endReason = try c.decode(String.self, forKey: .endReason)
        entrypoint = try c.decode(String.self, forKey: .entrypoint)
        hidden = try c.decode(Bool.self, forKey: .hidden)
    }
}

/// What the app must do after a transition.
public enum AlertKind: String, Equatable {
    case needs, error, done
}

public enum Effect: Equatable {
    /// Look up the project and branch for a working folder (main.js label lookup).
    case needLabels(pid: Int, cwd: String)
    case new(pid: Int)
    case alert(kind: AlertKind, pid: Int)
    /// Read the meta file of a subagent run, then send `.agentMeta` back.
    case needAgentMeta(pid: Int, agentId: String, path: String)
}

/// One input to the reducer. `now` is passed to `reduce` alongside it.
public enum Input: Equatable {
    /// A hook event from the reporter. `replay` marks spooled events read at startup.
    case hook(Event, replay: Bool)
    case registry(RegistrySnapshot)
    case dead(pids: [Int])
    case seen(pid: Int)
    case labels(pid: Int, cwd: String, project: String?, branch: String?)
    case tick
    case agentMeta(pid: Int, agentId: String, meta: AgentMeta?)
    case forget(pid: Int)
}

public struct Reduction: Equatable {
    public var sessions: Sessions
    public var effects: [Effect]
}

/// Display label of a row: "where" is the project and branch (or alias), "name" the title.
public struct RowLabel: Equatable {
    public var `where`: String
    public var name: String

    public init(`where`: String, name: String) {
        self.where = `where`
        self.name = name
    }
}

/// Session counts per state, for visible rows.
public struct Counts: Equatable {
    public var needs = 0
    public var error = 0
    public var done = 0
    public var working = 0
    public var idle = 0

    public init(needs: Int = 0, error: Int = 0, done: Int = 0, working: Int = 0, idle: Int = 0) {
        self.needs = needs
        self.error = error
        self.done = done
        self.working = working
        self.idle = idle
    }
}

public struct Summary: Equatable {
    public var rows: [Row]
    public var counts: Counts
    public var total: Int
    public var top: SessionState?
    public var badge: Int
}

/// One line of the subagent list: a run and how deep it sits under its parent.
public struct AgentListItem: Equatable {
    public var run: AgentRun
    public var depth: Int
}

// MARK: - Constants

public let needsFallbackMs: Double = 12_000   // alert even if Claude Code never sends its Notification
public let doneDelayMs: Double = 1_500         // a Stop hook that forces a continuation cancels the alert
public let endedKeepMs: Double = 10 * 60 * 1000
public let historyMax = 20                     // past sessions kept for the popup's history panel
public let agentKeepMs: Double = 30 * 60 * 1000   // a finished subagent run stays listed this long
public let agentStaleMs: Double = 30 * 60 * 1000  // a silent run under an idle session is taken as stopped
public let agentsMax = 20

/// Higher is more urgent.
public let urgency: [SessionState: Int] = [.needs: 5, .error: 4, .done: 3, .working: 2, .idle: 1, .ended: 0]

private let registryMissingMs: Double = 3_000  // a vanished registry file must stay gone this long
private let jitterMs: Double = 250            // hook processes start 40-90 ms apart, so close events can swap
private let staleMs: Double = 24 * 3600 * 1000
private let pendingMax = 20
private let spawnLinkMs: Double = 3_000       // the Agent call and its SubagentStart arrive ~0.1 s apart
private let spawnsMax = 10

private let needsNotifications: Set<String> = ["permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input"]
private let needsTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
private let agentOpenStates: Set<String> = ["running", "needs"]
private let noticeStates: [String: String] = ["completed": "done", "killed": "stopped", "failed": "failed"]
/// Sessions with a window you work in: terminal runs and Claude Desktop's Code tab.
private let foregroundEntrypoints: Set<String> = ["cli", "claude-desktop"]

// MARK: - JS helpers

/// JS truthiness for a string: undefined, null and '' are falsy.
private func truthy(_ s: String?) -> Bool {
    guard let s else { return false }
    return !s.isEmpty
}

/// JS truthiness for a number: undefined, null, 0 and NaN are falsy.
private func truthy(_ n: Double?) -> Bool {
    guard let n else { return false }
    return n != 0 && !n.isNaN
}

/// JS Math.round: halves round toward +infinity.
private func jsRound(_ x: Double) -> Double {
    floor(x + 0.5)
}

/// JS string length and slice count UTF-16 code units; so do these.
private func jsPrefix(_ s: String, _ n: Int) -> String {
    if n <= 0 { return "" }
    return String(decoding: Array(s.utf16.prefix(n)), as: UTF16.self)
}

/// JS String(number): integers print without ".0".
private func jsNumber(_ d: Double) -> String {
    if d == d.rounded(.towardZero), abs(d) < 1e21 { return String(Int64(d)) }
    return String(d)
}

/// Object keys that are integers come first in ascending order, as JS orders them.
private func orderedKeys<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
    keys.sorted { a, b in
        switch (Int(a), Int(b)) {
        case let (x?, y?): return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a < b
        }
    }
}

private func sortedKeys(_ sessions: Sessions) -> [String] {
    orderedKeys(sessions.keys)
}

private func sortedValues(_ sessions: Sessions) -> [Row] {
    sortedKeys(sessions).map { sessions[$0]! }
}

// MARK: - Row helpers

private func newRow(_ pid: Int, _ now: Double) -> Row {
    Row(pid: pid, state: .idle, since: now, lastHookTs: 0, lastRegistryTs: 0,
        lastActivity: now, registrySeen: false, pending: [])
}

private func resetConversation(_ row: inout Row) {
    row.firstPrompt = nil
    row.lastPrompt = nil
    row.lastMessage = nil
    row.backgroundTasks = 0
    row.error = nil
    row.pending = []
    row.agents = [:]
    row.spawns = []
}

private func enter(_ row: inout Row, _ state: SessionState, _ ts: Double) {
    if row.state == state { return }
    if row.state == .needs {
        row.needsReason = nil
        row.needsTool = nil
        row.needsWeak = nil
        row.needsAlerted = false
    }
    if row.state == .done { row.doneAlertDue = nil }
    if state == .working { row.doneAlerted = false }
    row.state = state
    row.since = ts
}

/// `weak`: the reason is a guess (from the registry) that a hook may replace.
private func enterNeeds(_ row: inout Row, _ ts: Double, _ reason: String, _ tool: String?, _ weak: Bool) {
    if row.state != .needs {
        enter(&row, .needs, ts)
        row.needsAlerted = false
    }
    if !truthy(row.needsReason) || (row.needsWeak == true && !weak) {
        row.needsReason = reason
        row.needsWeak = weak
    }
    if truthy(tool) && !truthy(row.needsTool) { row.needsTool = tool }
}

private func endRow(_ row: inout Row, _ ts: Double, _ reason: String) {
    enter(&row, .ended, ts)
    row.endedAt = ts
    row.endReason = reason
    row.doneAlertDue = nil
    finishAgents(&row, ts, "stopped") { _, _ in true }
}

private func toolFromMessage(_ msg: String?) -> String? {
    guard let msg, let re = try? NSRegularExpression(pattern: "permission to use ([A-Za-z0-9_]+)", options: [.caseInsensitive]) else {
        return nil
    }
    let ns = msg as NSString
    guard let m = re.firstMatch(in: msg, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else {
        return nil
    }
    return ns.substring(with: m.range(at: 1))
}

/// Tool calls that started and have not finished: a permission prompt needs one.
private func pendingId(_ ev: Event) -> String {
    if truthy(ev.toolUseId) { return ev.toolUseId! }
    return "tool:\(ev.tool ?? "undefined")"
}

private func addPending(_ row: inout Row, _ ev: Event) {
    let id = pendingId(ev)
    let list = (row.pending ?? []).filter { $0 != id } + [id]
    row.pending = Array(list.suffix(pendingMax))
}

private func removePending(_ row: inout Row, _ ev: Event) {
    var list = row.pending ?? []
    var i = -1
    if truthy(ev.toolUseId), let idx = list.firstIndex(of: ev.toolUseId!) { i = idx }
    if i < 0, let idx = list.firstIndex(of: "tool:\(ev.tool ?? "undefined")") { i = idx }
    if i >= 0 { list.remove(at: i) }
    row.pending = list
}

/// True for a prompt the app wrote rather than the person: Claude Desktop
/// submits background-task results and similar as XML-tagged turns, such as
/// "<task-notification> …". Those make a poor session name.
private let injectedRegex = try! NSRegularExpression(pattern: "^\\s*<[a-z][A-Za-z0-9_-]*[\\s>]", options: [.caseInsensitive])

private func isInjected(_ prompt: String?) -> Bool {
    let s = prompt ?? ""
    return injectedRegex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
}

// MARK: - Subagent runs
//
// row.agents holds the session's subagent runs by agent id. A run is changed
// through `putAgent`, which replaces the run in row.agents and leaves the
// earlier value alone.

/// Applies `patch` to the run with `id`, creating it first if missing.
@discardableResult
private func putAgent(_ row: inout Row, _ id: String, _ ts: Double, _ patch: (inout AgentRun) -> Void) -> AgentRun {
    var run: AgentRun
    if let prev = row.agents?[id] {
        run = prev
    } else {
        run = AgentRun(id: id, state: "running", startedAt: ts, lastTs: ts, depth: 1, pending: [])
    }
    patch(&run)
    var agents = row.agents ?? [:]
    agents[id] = run
    row.agents = agents
    return run
}

/// Ends an open run. `extra` sets the fields the end also changes.
private func finishAgent(_ row: inout Row, _ id: String, _ ts: Double, _ state: String,
                         extra: (inout AgentRun) -> Void = { _ in }) {
    guard let run = row.agents?[id], agentOpenStates.contains(run.state) else { return }
    putAgent(&row, id, ts) { r in
        r.state = state
        r.endedAt = ts
        r.tool = nil
        r.toolSummary = nil
        r.pending = []
        extra(&r)
    }
}

/// Ends the open runs that `pick` selects and that started no later than `ts`.
/// `pick` sees the row as it is at each step.
private func finishAgents(_ row: inout Row, _ ts: Double, _ state: String, _ pick: (AgentRun, Row) -> Bool) {
    let snapshot = Array((row.agents ?? [:]).values)
    for run in snapshot {
        if agentOpenStates.contains(run.state) && (run.startedAt ?? 0) <= ts && pick(run, row) {
            finishAgent(&row, run.id, ts, state)
        }
    }
}

/// The run and the runs above it, nearest first.
private func lineage(_ row: Row, _ run: AgentRun) -> [AgentRun] {
    var out: [AgentRun] = []
    var seen = Set<String>()
    var r: AgentRun? = run
    while let cur = r, !seen.contains(cur.id) {
        seen.insert(cur.id)
        out.append(cur)
        if truthy(cur.parentAgentId) {
            r = row.agents?[cur.parentAgentId!]
        } else {
            r = nil
        }
    }
    return out
}

/// A run the session's own turn waits on: no background run in its lineage.
private func isTiedToTurn(_ run: AgentRun, _ row: Row) -> Bool {
    lineage(row, run).allSatisfy { $0.background != true }
}

private func depthUnder(_ row: Row, _ by: String?) -> Int {
    guard truthy(by), let parent = row.agents?[by!] else { return 1 }
    // `(parent.depth || 1) + 1`: a missing or zero depth counts as 1.
    let d = (parent.depth == nil || parent.depth == 0) ? 1 : parent.depth!
    return d + 1
}

/// What a spawn tells about its run; the meta file, once read, outranks it.
/// `toolUseId` and `parentAgentId` are always applied (undefined clears them);
/// the other fields are applied only when set.
private struct SpawnFields {
    var toolUseId: String?
    var parentAgentId: String?
    var description: String?
    var type: String?
    var background: Bool?
    var depth: Int?

    func apply(to run: inout AgentRun) {
        run.toolUseId = toolUseId
        run.parentAgentId = parentAgentId
        if let description { run.description = description }
        if let type { run.type = type }
        if let background { run.background = background }
        if let depth { run.depth = depth }
    }
}

private func spawnFields(_ row: Row, toolUseId: String?, by: String?, type: String?,
                         description: String?, background: Bool?) -> SpawnFields {
    SpawnFields(
        toolUseId: toolUseId,
        parentAgentId: truthy(by) ? by : nil,
        description: truthy(description) ? description : nil,
        type: truthy(type) ? type : nil,
        background: background == true ? true : nil,
        depth: depthUnder(row, by)
    )
}

/// Pairs runs that have no description yet with Agent calls made just before
/// them, oldest first and by agent type. A wrong pair is fixed by the call's
/// PostToolUse or by the meta file.
private func linkSpawns(_ row: inout Row) {
    var spawns = row.spawns ?? []
    if spawns.isEmpty { return }
    let runs = Array((row.agents ?? [:]).values)
        .filter { !truthy($0.toolUseId) && $0.metaDone != true }
        .sorted { ($0.startedAt ?? 0) < ($1.startedAt ?? 0) }
    for run in runs {
        let runStart = run.startedAt ?? 0
        guard let i = spawns.firstIndex(where: { s in
            (!truthy(s.type) || !truthy(run.type) || s.type == run.type) && abs(runStart - s.ts) <= spawnLinkMs
        }) else { continue }
        let s = spawns.remove(at: i)
        var f = spawnFields(row, toolUseId: s.toolUseId, by: s.by, type: s.type,
                            description: s.description, background: s.background)
        if truthy(run.description) { f.description = nil }
        putAgent(&row, run.id, run.lastTs ?? 0) { f.apply(to: &$0) }
    }
    row.spawns = spawns
}

/// An Agent tool call by the session (by: nil) or by one of its runs.
private func applySpawn(_ row: inout Row, _ ev: Event, _ ts: Double, _ by: String?) {
    guard let s = ev.spawn else { return }
    if ev.event == "PreToolUse" {
        guard let toolUseId = ev.toolUseId, !toolUseId.isEmpty else { return }
        let kept = (row.spawns ?? []).filter { $0.toolUseId != toolUseId && ts - $0.ts <= spawnLinkMs * 3 }
        let call = SpawnCall(toolUseId: toolUseId, by: by, ts: ts, type: s.type,
                             description: s.description, background: s.background)
        row.spawns = Array((kept + [call]).suffix(spawnsMax))
        linkSpawns(&row)
        return
    }
    guard ev.event == "PostToolUse", let agentId = s.agentId, !agentId.isEmpty else { return }
    row.spawns = (row.spawns ?? []).filter { $0.toolUseId != ev.toolUseId }
    let runs = row.agents ?? [:]
    let target = runs[agentId]
    // The run that was paired with this call by guess gets the guess that was made for target.
    let swapped = runs.values.first { $0.toolUseId == ev.toolUseId && $0.id != agentId }
    if let swapped, let target, swapped.metaDone != true {
        putAgent(&row, swapped.id, swapped.lastTs ?? 0) { r in
            r.toolUseId = target.toolUseId
            r.description = target.description
            r.type = truthy(target.type) ? target.type : swapped.type
        }
    } else if let swapped, swapped.metaDone != true {
        putAgent(&row, swapped.id, swapped.lastTs ?? 0) { r in
            r.toolUseId = nil
            r.description = nil
        }
    }
    var f = spawnFields(row, toolUseId: ev.toolUseId, by: by, type: s.type,
                        description: s.description, background: s.background)
    if let target, target.metaDone == true {
        f.description = nil
        f.depth = nil
    }
    putAgent(&row, agentId, ts) { f.apply(to: &$0) }
    if s.status == "completed" { finishAgent(&row, agentId, ts, "done") }
}

/// Asks for a run's meta file once; the run's SubagentStop asks again if it is still missing.
private func wantMeta(_ row: inout Row, _ id: String, _ ev: Event, _ effects: inout [Effect]) {
    guard let run = row.agents?[id] else { return }
    guard let path = ev.agentMetaPath, !path.isEmpty, run.metaDone != true, run.metaAsked != true else { return }
    putAgent(&row, id, run.lastTs ?? 0) { $0.metaAsked = true }
    effects.append(.needAgentMeta(pid: row.pid, agentId: id, path: path))
}

/// Hook events a subagent fired. They describe its run and never move the session's own state.
private func applyAgentEvent(_ row: inout Row, _ ev: Event, _ ts: Double, _ effects: inout [Effect]) {
    guard let id = ev.agentId else { return }
    let prev = row.agents?[id]
    switch ev.event {
    case "SubagentStart":
        let reopen = prev == nil || !agentOpenStates.contains(prev!.state)
        let startedAt: Double? = reopen ? ts : prev?.startedAt
        let type: String? = truthy(ev.agentType) ? ev.agentType : prev?.type
        putAgent(&row, id, ts) { r in
            r.state = "running"
            r.startedAt = startedAt
            r.endedAt = nil
            r.lastTs = ts
            r.type = type
        }
        linkSpawns(&row)
        wantMeta(&row, id, ev, &effects)
        return

    case "SubagentStop":
        // A stop with no start: the tray missed the start, or Claude Code ran one
        // of its own agents, which has no meta file and so stays hidden.
        if prev == nil {
            putAgent(&row, id, ts) { r in
                r.type = ev.agentType
                r.startedAt = ts
            }
        }
        finishAgent(&row, id, ts, "done") { $0.lastMessage = ev.lastMessage }
        if let prev, !agentOpenStates.contains(prev.state), truthy(ev.lastMessage) {
            putAgent(&row, id, prev.lastTs ?? 0) { $0.lastMessage = ev.lastMessage }
        }
        // The meta file exists by the time a run stops, so look again if earlier tries found nothing.
        if row.agents?[id]?.metaDone != true {
            putAgent(&row, id, ts) { $0.metaAsked = false }
        }
        wantMeta(&row, id, ev, &effects)
        return

    case "PreToolUse", "PostToolUse":
        if let prev, !agentOpenStates.contains(prev.state) { return } // a late event of a finished run
        let run: AgentRun
        if let prev {
            run = prev
        } else {
            run = putAgent(&row, id, ts) { $0.type = ev.agentType }
        }
        let isPre = ev.event == "PreToolUse"
        var pending: [String]
        if isPre {
            var list = (run.pending ?? []).filter { $0 != ev.toolUseId }.filter { !$0.isEmpty }
            if let t = ev.toolUseId, !t.isEmpty { list.append(t) }
            pending = Array(list.suffix(pendingMax))
        } else {
            pending = (run.pending ?? []).filter { $0 != ev.toolUseId }
        }
        let lastTs = max(run.lastTs ?? 0, ts)
        let wasNeeds = run.state == "needs"
        putAgent(&row, id, ts) { r in
            r.pending = pending
            r.lastTs = lastTs
            if isPre {
                r.tool = ev.tool
                r.toolSummary = ev.toolSummary
            } else if wasNeeds {
                r.state = "running"
            }
        }
        if ev.spawn != nil { applySpawn(&row, ev, ts, id) }
        wantMeta(&row, id, ev, &effects)
        return

    default:
        return
    }
}

/// A permission prompt or question inside a run; the session row handles its own needs-you.
private func agentNeeds(_ row: inout Row, _ ev: Event, _ ts: Double) {
    guard let id = ev.agentId, let run = row.agents?[id], agentOpenStates.contains(run.state) else { return }
    if ev.notificationType == "permission_prompt" && run.state != "needs" && (run.pending ?? []).isEmpty { return }
    let lastTs = max(run.lastTs ?? 0, ts)
    putAgent(&row, id, ts) { r in
        r.state = "needs"
        r.lastTs = lastTs
    }
}

private func applyAgentMeta(_ row: Row, _ agentId: String, _ meta: AgentMeta?) -> Row {
    guard let run = row.agents?[agentId], let meta else { return row } // no file yet: only the run's SubagentStop asks again
    var next = row
    putAgent(&next, agentId, run.lastTs ?? 0) { r in
        r.metaDone = true
        if truthy(meta.description) { r.description = jsPrefix(meta.description!, 200) }
        if truthy(meta.agentType) { r.type = jsPrefix(meta.agentType!, 64) }
        if truthy(meta.toolUseId) { r.toolUseId = meta.toolUseId }
        if truthy(meta.parentAgentId) { r.parentAgentId = meta.parentAgentId }
        if let d = meta.spawnDepth, d > 0 { r.depth = d }
        if truthy(meta.requestShape) { r.background = meta.requestShape == "background" }
    }
    return next
}

/// Drops runs that finished long ago, stops silent ones, and keeps the newest agentsMax.
/// Returns nil when nothing changed.
private func tidyAgents(_ row: Row, _ now: Double) -> Row? {
    let runs = Array((row.agents ?? [:]).values)
    if runs.isEmpty { return nil }
    var changed = false
    var next = row
    for run in runs {
        if agentOpenStates.contains(run.state) && row.state != .working && now - (run.lastTs ?? 0) > agentStaleMs {
            finishAgent(&next, run.id, now, "stopped")
            changed = true
        }
    }
    var kept = Array((next.agents ?? [:]).values).filter {
        agentOpenStates.contains($0.state) || now - ($0.endedAt ?? 0) <= agentKeepMs
    }
    if kept.count > agentsMax {
        func endKey(_ r: AgentRun) -> Double {
            truthy(r.endedAt) ? r.endedAt! : (r.lastTs ?? 0)
        }
        kept = Array(kept.sorted { a, b in
            let ao = agentOpenStates.contains(a.state)
            let bo = agentOpenStates.contains(b.state)
            if ao != bo { return ao }
            let ka = endKey(a), kb = endKey(b)
            if ka != kb { return ka > kb }
            return a.id < b.id
        }.prefix(agentsMax))
    }
    if kept.count != (next.agents ?? [:]).count {
        next.agents = Dictionary(kept.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        changed = true
    }
    return changed ? next : nil
}

// MARK: - Hook events

private func applyHook(_ out: inout Sessions, _ ev: Event, replay: Bool, _ effects: inout [Effect]) {
    let key = String(ev.pid)
    let ts = ev.ts
    var existing = out[key]
    if let r = existing, r.state == .ended, ev.event != "SessionEnd", ts > (r.endedAt ?? 0) {
        existing = nil // pid reused
    }
    if existing == nil && ev.event == "SessionEnd" { return }
    // A subagent's events run beside the main turn: they describe its run and
    // must not undo the session's done state or count as its latest hook.
    let fromAgent = truthy(ev.agentId) && ev.event != "Notification"
    let isNew = existing == nil
    if !fromAgent, let r = existing, ts < (r.lastHookTs ?? 0) - jitterMs, ev.event != "SessionEnd" {
        return // replayed or late
    }
    var row: Row = isNew ? newRow(ev.pid, ts) : existing!
    // An event older than the current state's start updates details but never
    // the state: a PostToolUse that loses the race with its Stop stays done.
    let canMove = isNew || ts >= row.since

    if truthy(ev.sessionId), ev.sessionId != row.sessionId {
        if truthy(row.sessionId) { resetConversation(&row) }
        row.sessionId = ev.sessionId
    }
    if truthy(ev.cwd), ev.cwd != row.cwd {
        row.cwd = ev.cwd
        effects.append(.needLabels(pid: ev.pid, cwd: ev.cwd!))
    }
    if row.registrySeen != true && truthy(ev.entrypoint) { row.entrypoint = ev.entrypoint }
    if truthy(ev.termProgram) { row.termProgram = ev.termProgram }
    row.lastActivity = max(row.lastActivity ?? 0, ts)
    if fromAgent {
        applyAgentEvent(&row, ev, ts, &effects)
        if isNew { effects.append(.new(pid: ev.pid)) }
        out[key] = row
        return
    }
    row.lastHookTs = max(row.lastHookTs ?? 0, ts)

    switch ev.event {
    case "SessionStart":
        if truthy(ev.model) { row.model = ev.model }
        // startup: a new row starts idle, and an existing one (made from the
        // registry a moment earlier) keeps its state. compact: mid-turn, no change.
        if canMove && (ev.source == "clear" || ev.source == "resume") { enter(&row, .idle, ts) }

    case "UserPromptSubmit":
        if truthy(ev.prompt) {
            row.lastPrompt = ev.prompt
            if !truthy(row.firstPrompt) && !isInjected(ev.prompt) { row.firstPrompt = ev.prompt }
        }
        if let notice = ev.taskNotice, truthy(notice.id), let st = noticeStates[notice.status ?? ""] {
            finishAgent(&row, notice.id!, ts, st)
        } else if ev.taskNotice == nil && row.state != .working {
            // A prompt typed after the turn ended: a foreground run still open was interrupted.
            finishAgents(&row, ts, "stopped", isTiedToTurn)
        }
        row.pending = []
        row.hidden = nil // a forgotten session comes back when you use it
        if !canMove { break }
        row.tool = nil
        row.toolSummary = nil
        row.error = nil
        enter(&row, .working, ts)

    case "PreToolUse":
        addPending(&row, ev)
        if ev.spawn != nil { applySpawn(&row, ev, ts, nil) }
        if !canMove { break }
        row.tool = ev.tool
        row.toolSummary = ev.toolSummary
        if let tool = ev.tool, needsTools.contains(tool) {
            let reason = tool == "AskUserQuestion"
                ? "Question: \(truthy(ev.toolSummary) ? ev.toolSummary! : "Claude is asking you something")"
                : "Plan ready for review"
            enterNeeds(&row, ts, reason, tool, false)
        } else if row.state != .needs {
            enter(&row, .working, ts)
        }

    case "PostToolUse":
        removePending(&row, ev)
        if ev.spawn != nil { applySpawn(&row, ev, ts, nil) }
        if !canMove { break }
        // With parallel tool calls another tool can finish while a prompt is up;
        // only the tool that asked clears needs-you.
        if row.state == .needs && truthy(row.needsTool) && row.needsTool != ev.tool { break }
        enter(&row, .working, ts)

    case "Notification":
        guard let nt = ev.notificationType, needsNotifications.contains(nt) else { break } // idle_prompt and the rest
        if truthy(ev.agentId) { agentNeeds(&row, ev, ts) }
        // Claude Code sends permission_prompt ~6 s after the prompt opens, even
        // when you answered sooner. With no tool call open, nothing is waiting.
        let stale = nt == "permission_prompt" && row.state != .needs && (row.pending ?? []).isEmpty
        if stale || !canMove { break }
        let reason = truthy(ev.message) ? ev.message! : "Claude needs you"
        enterNeeds(&row, ts, reason, toolFromMessage(ev.message), false)
        if row.needsAlerted != true {
            row.needsAlerted = true
            if !replay { effects.append(.alert(kind: .needs, pid: ev.pid)) }
        }

    case "Stop":
        row.pending = []
        // Runs still open that Claude Code no longer lists as in flight have finished.
        if let live = ev.backgroundAgents {
            let liveSet = Set(live)
            for id in live {
                if let run = row.agents?[id], run.background != true {
                    putAgent(&row, id, run.lastTs ?? 0) { $0.background = true }
                }
            }
            finishAgents(&row, ts, "done") { run, r in
                !lineage(r, run).contains { liveSet.contains($0.id) }
            }
        } else {
            finishAgents(&row, ts, "done", isTiedToTurn)
        }
        if !canMove { break }
        let wasDone = row.state == .done
        row.lastMessage = ev.lastMessage
        row.backgroundTasks = ev.backgroundTasks ?? 0
        enter(&row, .done, ts)
        if !wasDone { row.seen = false }
        if !replay && !(wasDone && (row.doneAlerted == true || truthy(row.doneAlertDue))) {
            row.doneAlertDue = ts + doneDelayMs
        }

    case "StopFailure":
        row.pending = []
        finishAgents(&row, ts, "stopped", isTiedToTurn)
        if !canMove { break }
        row.error = truthy(ev.message) ? ev.message : "The turn ended with an API error"
        enter(&row, .error, ts)
        if !replay { effects.append(.alert(kind: .error, pid: ev.pid)) }

    case "SessionEnd":
        endRow(&row, ts, truthy(ev.reason) ? ev.reason! : "exit")

    default:
        break
    }
    // Replayed events describe the past: never alert for them later either.
    if replay && row.state == .needs { row.needsAlerted = true }
    if isNew { effects.append(.new(pid: ev.pid)) }
    out[key] = row
}

// MARK: - Registry

private func applyRegistry(_ out: inout Sessions, _ snapshot: RegistrySnapshot?, _ now: Double, _ effects: inout [Effect]) {
    guard let snapshot, snapshot.ok else { return }
    let present = Set(snapshot.present)
    for e in snapshot.entries {
        let key = String(e.pid)
        var existing: Row? = out[key]
        if let r = existing, r.state == .ended {
            // The file of a killed process lingers; only a process that started
            // after the row ended (pid reuse) gets a fresh row.
            if !(truthy(e.startedAt) && truthy(r.endedAt) && e.startedAt! > r.endedAt!) { continue }
            existing = nil
        }
        if let r = existing, truthy(r.startedAt), truthy(e.startedAt), r.startedAt != e.startedAt {
            existing = nil // pid reused
        }
        let isNew = existing == nil
        var cur: Row = existing ?? newRow(e.pid, now)
        cur.registrySeen = true
        cur.missingSince = nil
        if truthy(e.sessionId) && !truthy(cur.sessionId) { cur.sessionId = e.sessionId } // hooks own the session id after that
        if truthy(e.cwd) && !truthy(cur.cwd) {
            cur.cwd = e.cwd
            effects.append(.needLabels(pid: e.pid, cwd: e.cwd!))
        }
        if truthy(e.entrypoint) { cur.entrypoint = e.entrypoint }
        if truthy(e.startedAt) { cur.startedAt = e.startedAt }
        if truthy(e.procStart) { cur.procStart = e.procStart }
        if truthy(e.hostSessionId) { cur.hostSessionId = e.hostSessionId }
        if truthy(e.version) { cur.version = e.version }
        // A derived name is a slug of the folder; any other is a real title.
        // Claude Desktop writes its titles with no nameSource at all.
        cur.name = truthy(e.name) && e.nameSource != "derived" ? e.name : nil
        cur.regName = truthy(e.name) ? e.name : nil // Claude Code puts it in the terminal title, so focus matches on it

        // The registry status is a hint: it applies only when it is newer than the
        // last hook event, because only hooks report done and why you are needed.
        let sts = e.statusUpdatedAt ?? 0
        if truthy(e.status) && (isNew || (sts > (cur.lastHookTs ?? 0) && sts > (cur.lastRegistryTs ?? 0))) {
            let at = truthy(sts) ? sts : now
            cur.lastRegistryTs = max(cur.lastRegistryTs ?? 0, sts)
            let settled = cur.state == .done || cur.state == .error // only hooks move these
            switch e.status! {
            case "waiting":
                let reason = truthy(cur.tool) ? "Needs permission: \(cur.tool!)" : "Waiting for you"
                enterNeeds(&cur, at, reason, nil, true)
            case "busy" where !settled:
                if cur.state != .working { enter(&cur, .working, at) }
            case "idle" where !settled:
                enter(&cur, .idle, at)
                // Idle with no Stop means the turn was interrupted, and its foreground runs with it.
                finishAgents(&cur, at, "stopped") { run, r in
                    (run.lastTs ?? 0) < at && isTiedToTurn(run, r)
                }
            default:
                break
            }
            cur.lastActivity = max(cur.lastActivity ?? 0, at)
        }
        if isNew { effects.append(.new(pid: e.pid)) }
        out[key] = cur
    }
    for key in sortedKeys(out) {
        guard let row = out[key] else { continue }
        if row.registrySeen != true || row.state == .ended || present.contains(row.pid) { continue }
        if !truthy(row.missingSince) {
            var next = row
            next.missingSince = now
            out[key] = next
        } else if now - row.missingSince! >= registryMissingMs {
            var next = row
            endRow(&next, now, "registry")
            out[key] = next
        }
    }
}

// MARK: - Tick

private func applyTick(_ out: inout Sessions, _ now: Double, _ effects: inout [Effect]) {
    for key in sortedKeys(out) {
        guard var row = out[key] else { continue }
        if row.state == .ended {
            if now - (row.endedAt ?? 0) > endedKeepMs { out[key] = nil }
            continue
        }
        if row.state == .needs && row.needsAlerted != true && now - row.since >= needsFallbackMs {
            row.needsAlerted = true
            out[key] = row
            effects.append(.alert(kind: .needs, pid: row.pid))
        } else if row.state == .done && truthy(row.doneAlertDue) && now >= row.doneAlertDue! {
            row.doneAlertDue = nil
            row.doneAlerted = true
            out[key] = row
            effects.append(.alert(kind: .done, pid: row.pid))
        }
        if let tidied = tidyAgents(out[key]!, now) { out[key] = tidied }
    }
}

// MARK: - Reducer

/// The next sessions and the effects for one input. Pure: `now` is the only clock.
public func reduce(_ sessions: Sessions, _ input: Input, now: Double) -> Reduction {
    var out = sessions
    var effects: [Effect] = []
    switch input {
    case let .hook(ev, replay):
        applyHook(&out, ev, replay: replay, &effects)

    case let .registry(snapshot):
        applyRegistry(&out, snapshot, now, &effects)

    case let .dead(pids):
        for pid in pids {
            let key = String(pid)
            if let row = out[key], row.state != .ended {
                var next = row
                endRow(&next, now, "process gone")
                out[key] = next
            }
        }

    case let .seen(pid):
        let key = String(pid)
        if let row = out[key], row.state == .done {
            var next = row
            next.seen = true
            next.doneAlertDue = nil
            enter(&next, .idle, now)
            out[key] = next
        }

    case let .labels(pid, cwd, project, branch):
        let key = String(pid)
        if let row = out[key], row.cwd == cwd {
            var next = row
            next.project = project
            next.branch = branch
            out[key] = next
        }

    case .tick:
        applyTick(&out, now, &effects)

    case let .agentMeta(pid, agentId, meta):
        let key = String(pid)
        if let row = out[key], truthy(agentId) {
            out[key] = applyAgentMeta(row, agentId, meta)
        }

    case let .forget(pid):
        // An ended row goes; a live one hides until its next prompt.
        let key = String(pid)
        if let row = out[key] {
            if row.state == .ended {
                out[key] = nil
            } else {
                var next = row
                next.hidden = true
                next.doneAlertDue = nil
                out[key] = next
            }
        }
    }
    return Reduction(sessions: out, effects: effects)
}

// MARK: - History

/// The history after `after` replaces `before`: each session that has just
/// ended goes on the front, newest first, and the list keeps historyMax.
/// Returns `history` itself when nothing ended. `aliasOf(sessionId)` gives a
/// session's alias, so the entry keeps the name it had when it ended.
public func recordEnded(_ history: [HistoryEntry], _ before: Sessions, _ after: Sessions,
                        aliasOf: (String?) -> String = { _ in "" }) -> [HistoryEntry] {
    let seen = Set(history.map { $0.id })
    var added: [HistoryEntry] = []
    for row in sortedValues(after) {
        guard row.state == .ended else { continue }
        if let was = before[String(row.pid)], was.state == .ended, was.endedAt == row.endedAt { continue }
        let id = "\(row.pid):\(jsNumber(row.endedAt ?? 0))"
        if seen.contains(id) { continue }
        let label = rowLabel(row, alias: aliasOf(row.sessionId))
        added.append(HistoryEntry(
            id: id,
            pid: row.pid,
            sessionId: row.sessionId ?? "",
            cwd: row.cwd ?? "",
            where: label.where,
            name: label.name,
            endedAt: row.endedAt ?? 0,
            endReason: row.endReason ?? "",
            entrypoint: row.entrypoint ?? "",
            hidden: row.hidden == true,
            hostSessionId: row.hostSessionId ?? ""
        ))
    }
    if added.isEmpty { return history }
    // Newest first; equal end times keep the order of the sessions.
    let sorted = added.enumerated().sorted { a, b in
        if a.element.endedAt != b.element.endedAt { return a.element.endedAt > b.element.endedAt }
        return a.offset < b.offset
    }.map { $0.element }
    return Array((sorted + history).prefix(historyMax))
}

// MARK: - Display

public func isVisible(_ row: Row, showAll: Bool) -> Bool {
    if row.hidden == true { return false }
    if showAll { return true }
    guard truthy(row.entrypoint) else { return true }
    return foregroundEntrypoints.contains(row.entrypoint!)
}

/// Remote Control bridges and SDK runs (`sdk-cli`, `sdk-py`) run with no window to show.
public func isBackground(_ row: Row) -> Bool {
    (row.entrypoint ?? "").hasPrefix("sdk-")
}

/// Visible live rows, most urgent first, then most recently active.
public func visibleRows(_ sessions: Sessions, showAll: Bool) -> [Row] {
    sortedValues(sessions)
        .filter { $0.state != .ended && isVisible($0, showAll: showAll) }
        .sorted { a, b in
            let ua = urgency[a.state] ?? 0, ub = urgency[b.state] ?? 0
            if ua != ub { return ua > ub }
            let la = a.lastActivity ?? 0, lb = b.lastActivity ?? 0
            if la != lb { return la > lb }
            return a.pid < b.pid
        }
}

public func summarize(_ sessions: Sessions, showAll: Bool) -> Summary {
    let rows = visibleRows(sessions, showAll: showAll)
    var counts = Counts()
    for r in rows {
        switch r.state {
        case .needs: counts.needs += 1
        case .error: counts.error += 1
        case .done: counts.done += 1
        case .working: counts.working += 1
        case .idle: counts.idle += 1
        case .ended: break
        }
    }
    return Summary(
        rows: rows,
        counts: counts,
        total: rows.count,
        top: rows.first?.state,
        badge: counts.needs + counts.error + counts.done
    )
}

/// Compact elapsed time: "now", "5m", "3h", "2d".
public func ago(_ ms: Double) -> String {
    let s = max(0, jsRound(ms / 1000))
    if s < 45 { return "now" }
    let m = jsRound(s / 60)
    if m < 60 { return "\(Int(m))m" }
    let h = jsRound(m / 60)
    if h < 36 { return "\(Int(h))h" }
    return "\(Int(jsRound(h / 24)))d"
}

private func clipText(_ s: String?, _ n: Int) -> String {
    guard let s, !s.isEmpty else { return "" }
    return s.utf16.count > n ? jsPrefix(s, n - 1) + "…" : s
}

private func folderName(_ cwd: String?) -> String {
    guard truthy(cwd) else { return "" }
    return cwd!.components(separatedBy: CharacterSet(charactersIn: "\\/")).last(where: { !$0.isEmpty }) ?? ""
}

/// "shop · checkout" and a name: the session's own title or its first prompt.
/// An alias you set takes the branch's place, "shop · my alias", so a long
/// project and branch can't push it out of sight.
public func rowLabel(_ row: Row, alias: String? = nil) -> RowLabel {
    let folder = folderName(row.cwd)
    if truthy(alias) {
        let place = truthy(row.project) ? row.project! : folder
        let text = truthy(place) ? "\(place) · \(alias!)" : alias!
        return RowLabel(where: text, name: "")
    }
    let text: String
    if truthy(row.project) {
        text = truthy(row.branch) ? "\(row.project!) · \(row.branch!)" : row.project!
    } else {
        text = truthy(folder) ? folder : "pid \(row.pid)"
    }
    let name = truthy(row.name) ? row.name! : clipText(row.firstPrompt, 40)
    return RowLabel(where: text, name: name)
}

public func stateLine(_ row: Row, now: Double) -> String {
    let t = ago(now - row.since)
    switch row.state {
    case .needs:
        let reason = truthy(row.needsReason) ? row.needsReason! : "Needs you"
        return "\(reason) · \(t)"
    case .error:
        return "Error: \(truthy(row.error) ? row.error! : "turn failed")"
    case .done:
        let n = row.backgroundTasks ?? 0
        let bg = n != 0 ? " · \(n) background task\(n > 1 ? "s" : "")" : ""
        return "Done \(t == "now" ? "just now" : t + " ago")\(bg)"
    case .working:
        let tool = truthy(row.tool) ? " · \(row.tool!)" : ""
        return "Working \(t)\(tool)"
    case .idle:
        return "Idle \(t)"
    case .ended:
        return "Ended \(t == "now" ? "just now" : t + " ago")"
    }
}

/// The session's subagent runs to list, each followed by the runs it started:
/// open runs first in the order they started, then the newest finished. A run
/// with no description yet is left out.
public func agentRuns(_ row: Row) -> [AgentListItem] {
    let runs = Array((row.agents ?? [:]).values).filter { truthy($0.description) }
    let ids = Set(runs.map { $0.id })
    let order: (AgentRun, AgentRun) -> Bool = { a, b in
        let ao = agentOpenStates.contains(a.state)
        let bo = agentOpenStates.contains(b.state)
        if ao != bo { return ao }
        if ao {
            let x = a.startedAt ?? 0, y = b.startedAt ?? 0
            if x != y { return x < y }
        } else {
            let x = a.endedAt ?? 0, y = b.endedAt ?? 0
            if x != y { return x > y }
        }
        return a.id < b.id
    }
    var children: [String: [AgentRun]] = [:]
    var roots: [AgentRun] = []
    for r in runs {
        if truthy(r.parentAgentId), let p = r.parentAgentId, p != r.id, ids.contains(p) {
            children[p, default: []].append(r)
        } else {
            roots.append(r)
        }
    }
    var out: [AgentListItem] = []
    var seen = Set<String>()
    func walk(_ list: [AgentRun], _ depth: Int) {
        for r in list.sorted(by: order) {
            if seen.contains(r.id) { continue }
            seen.insert(r.id)
            out.append(AgentListItem(run: r, depth: depth))
            walk(children[r.id] ?? [], depth + 1)
        }
    }
    walk(roots, 0)
    for r in runs where !seen.contains(r.id) {
        out.append(AgentListItem(run: r, depth: 0)) // a parent cycle
    }
    return out
}

public func isAgentOpen(_ run: AgentRun) -> Bool {
    agentOpenStates.contains(run.state)
}

public func agentText(_ run: AgentRun) -> String {
    let d = run.description ?? ""
    return run.state == "running" && truthy(run.tool) ? "\(d) · \(run.tool!)" : d
}

/// The right-hand column, which a long description can't push out of sight:
/// elapsed time while running, how it ended and when after.
public func agentTime(_ run: AgentRun, now: Double) -> String {
    func at(_ t: Double?) -> Double { t ?? now }
    if run.state == "needs" { return "needs you" }
    if run.state == "running" {
        let s = max(0, jsRound((now - at(run.startedAt)) / 1000))
        return s < 60 ? "\(Int(s))s" : ago(s * 1000)
    }
    let t = ago(now - at(run.endedAt))
    let when = t == "now" ? "just now" : "\(t) ago"
    if run.state == "failed" { return "failed \(when)" }
    if run.state == "stopped" { return "stopped \(when)" }
    return when
}

/// Drops rows a restarted tray should not resurrect, and alerts it should not repeat.
public func pruneLoaded(_ sessions: Sessions, now: Double) -> Sessions {
    var out: Sessions = [:]
    for key in orderedKeys(sessions.keys) {
        // A key that is not a pid cannot name a row (JS: row.pid must be an integer).
        guard let row = sessions[key], Int(key) != nil else { continue }
        if row.state == .ended && now - (row.endedAt ?? 0) > endedKeepMs { continue }
        if now - (row.lastActivity ?? 0) > staleMs { continue }
        var next = row
        next.doneAlertDue = nil
        if row.state == .needs { next.needsAlerted = true }
        next.pending = row.pending ?? []
        // Meta lookups in flight died with the old tray, so let runs ask again.
        next.agents = (row.agents ?? [:]).mapValues { run in
            var r = run
            r.metaAsked = false
            return r
        }
        next.spawns = []
        out[key] = next
    }
    return out
}
