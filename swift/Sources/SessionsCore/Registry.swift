import Foundation

// Reads Claude Code's per-process session files, ~/.claude/sessions/<pid>.json.
// The format is undocumented, so every field is optional and a file that does
// not parse is skipped. The <pid>.<hash>.key sidecars in the same folder are
// never opened. Ported from registry.js (the snapshot read only; the folder
// watcher is left to the app layer).

/// One normalized registry file.
public struct RegistryEntry: Codable, Equatable {
    public var pid: Int
    public var sessionId: String?
    public var cwd: String?
    public var startedAt: Double?
    public var procStart: String?
    public var version: String?
    public var kind: String?
    public var entrypoint: String?
    /// Claude Desktop's own id for a Code-tab session ("local_<id>"), when valid.
    public var hostSessionId: String?
    public var name: String?
    public var nameSource: String?
    /// One of "idle", "busy", "waiting", or nil when absent or unknown.
    public var status: String?
    public var statusUpdatedAt: Double?

    public init(pid: Int, sessionId: String? = nil, cwd: String? = nil, startedAt: Double? = nil,
                procStart: String? = nil, version: String? = nil, kind: String? = nil,
                entrypoint: String? = nil, hostSessionId: String? = nil, name: String? = nil,
                nameSource: String? = nil, status: String? = nil, statusUpdatedAt: Double? = nil) {
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.startedAt = startedAt
        self.procStart = procStart
        self.version = version
        self.kind = kind
        self.entrypoint = entrypoint
        self.hostSessionId = hostSessionId
        self.name = name
        self.nameSource = nameSource
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
    }
}

/// What one read of the sessions folder found.
public struct RegistrySnapshot: Equatable {
    /// False only when the folder exists but could not be read. A missing folder is ok with no entries.
    public var ok: Bool
    public var entries: [RegistryEntry]
    /// Every <pid>.json seen, including files that did not parse (mid-write),
    /// so a half-written file does not look like an ended session.
    public var present: [Int]

    public init(ok: Bool, entries: [RegistryEntry], present: [Int]) {
        self.ok = ok
        self.entries = entries
        self.present = present
    }
}

private func regString(_ v: JSONValue?) -> String? {
    guard let s = v?.stringValue, !s.isEmpty else { return nil }
    return s
}

private func regNumber(_ v: JSONValue?) -> Double? {
    v?.numberValue
}

/// True for "local_" followed by 1 to 100 ASCII letters, digits or hyphens.
private func isHostSessionId(_ s: String) -> Bool {
    let prefix = "local_"
    guard s.hasPrefix(prefix) else { return false }
    let rest = s.dropFirst(prefix.count)
    guard (1...100).contains(rest.count) else { return false }
    return rest.allSatisfy { ($0.isASCII && $0.isLetter) || ($0.isASCII && $0.isNumber) || $0 == "-" }
}

/// String(x) for the JSON values procStart may hold.
private func jsStringify(_ v: JSONValue) -> String {
    switch v {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let d):
        if d == d.rounded(), abs(d) < 1e18 { return String(Int64(d)) }
        return String(d)
    case .string(let s): return s
    case .array, .object: return "[object Object]"
    }
}

/// One registry file's data to a normalized entry, or nil when it is unusable.
/// `filePid` is the pid from the file name, used when the body has no pid.
public func parseRegistryEntry(_ data: Data, filePid: Int?) -> RegistryEntry? {
    guard let o = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else { return nil }
    let pid = o["pid"]?.intValue ?? filePid
    guard let p = pid, p > 0 else { return nil }
    let rawStatus = regString(o["status"])
    let status = ["idle", "busy", "waiting"].contains(rawStatus ?? "") ? rawStatus : nil
    var statusUpdatedAt = regNumber(o["statusUpdatedAt"])
    if statusUpdatedAt == nil || statusUpdatedAt == 0 {
        statusUpdatedAt = regNumber(o["updatedAt"])
    }
    var hostSessionId: String? = nil
    if let h = regString(o["hostSessionId"]), isHostSessionId(h) { hostSessionId = h }
    return RegistryEntry(
        pid: p,
        sessionId: regString(o["sessionId"]),
        cwd: regString(o["cwd"]),
        startedAt: regNumber(o["startedAt"]),
        procStart: o["procStart"].map(jsStringify),
        version: regString(o["version"]),
        kind: regString(o["kind"]),
        entrypoint: regString(o["entrypoint"]),
        hostSessionId: hostSessionId,
        name: regString(o["name"]),
        nameSource: regString(o["nameSource"]),
        status: status,
        statusUpdatedAt: statusUpdatedAt
    )
}

/// The pid from a "<digits>.json" file name, or nil for any other name.
private func pidFromFileName(_ name: String) -> Int? {
    guard name.hasSuffix(".json") else { return nil }
    let stem = name.dropLast(".json".count)
    guard !stem.isEmpty, stem.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return Int(stem)
}

/// Reads the sessions folder once. A missing folder reads as empty, not as an error.
public func readRegistrySnapshot(_ dir: URL) -> RegistrySnapshot {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
        return RegistrySnapshot(ok: !fm.fileExists(atPath: dir.path), entries: [], present: [])
    }
    var entries: [RegistryEntry] = []
    var present: [Int] = []
    for name in names.sorted() {
        guard let filePid = pidFromFileName(name) else { continue }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue } // deleted mid-read
        present.append(filePid)
        if let entry = parseRegistryEntry(data, filePid: filePid) { entries.append(entry) }
    }
    return RegistrySnapshot(ok: true, entries: entries, present: present)
}
