import Foundation

// Reads the meta file Claude Code writes for each subagent run. It appears
// a few seconds after the run starts, so a lookup tries again for a while.
// Ported from agent-meta.js.

/// The fields the tray uses from a subagent's meta file.
public struct AgentMeta: Codable, Equatable {
    public var agentType: String?
    public var description: String?
    public var toolUseId: String?
    public var parentAgentId: String?
    public var spawnDepth: Int?
    public var requestShape: String?

    public init(agentType: String? = nil, description: String? = nil, toolUseId: String? = nil,
                parentAgentId: String? = nil, spawnDepth: Int? = nil, requestShape: String? = nil) {
        self.agentType = agentType
        self.description = description
        self.toolUseId = toolUseId
        self.parentAgentId = parentAgentId
        self.spawnDepth = spawnDepth
        self.requestShape = requestShape
    }
}

/// Retry delays in ms after the first attempt, as in the JS app.
public let agentMetaRetryMs: [Double] = [0, 500, 2000, 5000, 10000, 20000]
/// A meta file bigger than this is ignored.
let agentMetaMaxBytes = 64 * 1024

/// True only for an absolute path to agent-<id>.meta.json inside a `subagents` folder.
public func isMetaPath(_ file: String) -> Bool {
    guard file.hasPrefix("/") else { return false }
    let normalized = (file as NSString).standardizingPath
    let parts = normalized.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" })
    guard parts.count >= 3 else { return false }
    let name = String(parts[parts.count - 1])
    guard String(parts[parts.count - 2]) == "subagents" else { return false }
    let prefix = "agent-"
    let suffix = ".meta.json"
    guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return false }
    let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
    return middle.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" || $0 == "-" }
}

/// The file's fields, or nil when the path is not a meta path, or the file is
/// missing, too big or not a JSON object.
public func readAgentMeta(_ file: String) -> AgentMeta? {
    guard isMetaPath(file) else { return nil }
    let url = URL(fileURLWithPath: file)
    guard let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int,
          size <= agentMetaMaxBytes else { return nil }
    guard let data = try? Data(contentsOf: url),
          let m = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else { return nil }
    func str(_ v: JSONValue?) -> String? {
        guard let s = v?.stringValue, !s.isEmpty else { return nil }
        return s
    }
    return AgentMeta(
        agentType: str(m["agentType"]),
        description: str(m["description"]),
        toolUseId: str(m["toolUseId"]),
        parentAgentId: str(m["parentAgentId"]),
        spawnDepth: m["spawnDepth"]?.intValue,
        requestShape: str(m["requestShape"])
    )
}

/// Looks up a meta file with retries. Each key runs one lookup at a time; a
/// second request for a key still running is dropped.
public final class AgentMetaLookup {
    private let read: (String) -> AgentMeta?
    private let delays: [Double]
    private let schedule: (@escaping () -> Void, Double) -> Void
    private var running: Set<String> = []

    public init(read: @escaping (String) -> AgentMeta? = { readAgentMeta($0) },
                delays: [Double] = agentMetaRetryMs,
                schedule: @escaping (@escaping () -> Void, Double) -> Void = { work, ms in
                    DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: work)
                }) {
        self.read = read
        self.delays = delays
        self.schedule = schedule
    }

    /// Calls done once: with the meta as soon as it can be read, or with nil after the last try.
    public func lookup(key: String, file: String, done: @escaping (AgentMeta?) -> Void) {
        guard !running.contains(key) else { return }
        running.insert(key)
        var i = 0
        func attempt() {
            let meta = self.read(file)
            if meta != nil || i >= self.delays.count - 1 {
                self.running.remove(key)
                done(meta)
                return
            }
            i += 1
            self.schedule(attempt, self.delays[i] - self.delays[i - 1])
        }
        schedule(attempt, delays[0])
    }
}
