import Foundation

/// Session states used by state.js (URGENCY table and enter() calls).
public enum SessionState: String, Codable, Equatable, CaseIterable {
    case needs
    case error
    case done
    case working
    case idle
    case ended
}

/// One line of reporter/report.js output, as written to the tray's server or spool.
/// Keys match report.js `slim()`. Only the fields set for the event's kind are present.
public struct Event: Codable, Equatable {
    public var v: Int?
    public var ts: Double
    public var event: String
    public var sessionId: String?
    public var cwd: String?
    public var pid: Int
    public var entrypoint: String?
    public var termProgram: String?
    public var agentId: String?
    public var agentType: String?
    public var agentMetaPath: String?
    // SessionStart
    public var source: String?
    public var model: String?
    // UserPromptSubmit
    public var prompt: String?
    public var taskNotice: TaskNotice?
    // PreToolUse / PostToolUse / PermissionRequest
    public var tool: String?
    public var toolSummary: String?
    public var toolUseId: String?
    public var spawn: Spawn?
    // SubagentStop / Stop
    public var lastMessage: String?
    // Notification / StopFailure
    public var notificationType: String?
    public var message: String?
    // Stop
    public var stopHookActive: Bool?
    public var backgroundTasks: Int?
    public var backgroundAgents: [String]?
    // SessionEnd
    public var reason: String?

    public struct TaskNotice: Codable, Equatable {
        public var id: String?
        public var status: String?
    }

    /// The parent's side of a subagent launch (Agent or Task tool call).
    public struct Spawn: Codable, Equatable {
        public var description: String?
        public var type: String?
        public var background: Bool?
        public var agentId: String?
        public var status: String?
    }
}

/// A session row, as state.js keeps it (state.json holds these, keyed by pid).
public struct Row: Codable, Equatable {
    public var pid: Int
    public var state: SessionState
    public var since: Double
    public var lastHookTs: Double?
    public var lastRegistryTs: Double?
    public var missingSince: Double?
    public var lastActivity: Double?
    public var registrySeen: Bool?
    public var pending: [String]?

    public var sessionId: String?
    public var cwd: String?
    public var project: String?
    public var branch: String?
    public var entrypoint: String?
    public var termProgram: String?
    public var hostSessionId: String?
    public var startedAt: Double?
    public var procStart: String?
    public var version: String?
    public var model: String?

    /// Display name from the registry (`name`), and the raw name used for terminal-title matching (`regName`).
    public var name: String?
    public var regName: String?

    public var firstPrompt: String?
    public var lastPrompt: String?
    public var lastMessage: String?
    public var backgroundTasks: Int?
    public var tool: String?
    public var toolSummary: String?
    public var error: String?

    public var needsReason: String?
    public var needsTool: String?
    public var needsWeak: Bool?
    public var needsAlerted: Bool?
    public var doneAlertDue: Double?
    public var doneAlerted: Bool?
    public var seen: Bool?

    public var endedAt: Double?
    public var endReason: String?
    public var hidden: Bool?

    /// Subagent runs by agent id.
    public var agents: [String: AgentRun]?
    /// Recent Agent tool calls waiting to be paired with a run.
    public var spawns: [SpawnCall]?
}

/// A subagent run inside a session row (row.agents[id] in state.js).
public struct AgentRun: Codable, Equatable {
    public var id: String
    public var state: String
    public var startedAt: Double?
    public var endedAt: Double?
    public var lastTs: Double?
    public var depth: Int?
    public var pending: [String]?
    public var tool: String?
    public var toolSummary: String?
    public var type: String?
    public var description: String?
    public var toolUseId: String?
    public var parentAgentId: String?
    public var background: Bool?
    public var lastMessage: String?
    public var metaDone: Bool?
    public var metaAsked: Bool?
}

/// An Agent tool call the session made, kept until its run shows up (row.spawns in state.js).
public struct SpawnCall: Codable, Equatable {
    public var toolUseId: String
    public var by: String?
    public var ts: Double
    public var type: String?
    public var description: String?
    public var background: Bool?
}
