import Foundation

// The data the popup window draws, built from the sessions and the config.
// Ported from popup-view.js. Pure, like TrayText: `now` is an argument (epoch
// milliseconds) and nothing here touches AppKit, so the result can be compared
// in tests and handed to the view as is.

public struct PopupModel: Codable, Equatable {
    /// Subagent lines shown before "+N earlier".
    public static let agentLines = 5

    public struct Header: Codable, Equatable {
        public var title: String
        public var counts: String
        public var top: SessionState?
        public var dnd: DND
    }

    public struct DND: Codable, Equatable {
        public var on: Bool
        public var until: String
    }

    public var header: Header
    public var hooksInstalled: Bool
    public var showAll: Bool
    public var openAtLogin: Bool
    public var rows: [RowModel]
    public var history: [HistoryModel]
    public var groups: [PickerGroup]
    /// Whole percent, 0 to 100.
    public var volume: Int

    /// Everything the popup shows: the header, live rows (most urgent first),
    /// the history of past sessions (newest first, up to historyMax), the
    /// sound picker's groups and the volume.
    public static func build(sessions: Sessions, history: [HistoryEntry] = [], config: StoreConfig,
                             catalog: [SoundEntry] = Sounds.builtIn, now: Double,
                             hooksInstalled: Bool = true, openAtLogin: Bool = false) -> PopupModel {
        let summary = summarize(sessions, showAll: config.showAll)
        let past = history
            .filter { historyVisible($0, showAll: config.showAll) }
            .prefix(historyMax)
            .map { historyModel($0, now: now) }
        let dndOn = config.dndUntil > now
        let volume = config.volume.isFinite ? min(1, max(0, config.volume)) : 0.8
        return PopupModel(
            header: Header(
                title: summary.total > 0 ? "\(summary.total) session\(summary.total == 1 ? "" : "s")" : "No sessions",
                counts: TrayText.countsText(summary.counts),
                top: summary.top,
                dnd: DND(on: dndOn, until: dndOn ? TrayText.hhmm(config.dndUntil) : "")
            ),
            hooksInstalled: hooksInstalled,
            showAll: config.showAll,
            openAtLogin: openAtLogin,
            rows: summary.rows.map { rowModel($0, config: config, catalog: catalog, now: now, dimmed: false) },
            history: Array(past),
            groups: Sounds.pickerGroups(catalog).map { group in
                PickerGroup(name: group.name, sounds: group.sounds.map { PickerSound(id: $0.id, label: $0.label) })
            },
            volume: Int(floor(volume * 100 + 0.5))
        )
    }

    /// What a row's state line says for a moment when its window did not come forward.
    public static func focusNotice(_ reason: String?, row: Row?) -> String {
        let r = reason ?? ""
        if r == "no process" || r == "process gone" { return "Its process has ended" }
        if r.hasPrefix("no window") {
            let background = row.map(isBackground) ?? false
            return background ? "It runs in the background, with no window" : "Couldn't find its window"
        }
        return "Couldn't show its window"
    }

    /// What the popup says for a moment after a preview, from player.js's result code.
    public static func soundNotice(_ code: String?) -> String {
        switch code {
        case "output": return "No sound: the audio output didn't start"
        case "no-answer": return "No sound: the sound player didn't answer"
        case "file": return "Couldn't play that sound file"
        case "volume": return "Volume is at 0%"
        default: return "Couldn't play that sound"
        }
    }

    // MARK: - Building blocks

    static func or(_ s: String?, _ fallback: String) -> String {
        guard let s, !s.isEmpty else { return fallback }
        return s
    }

    /// A session's subagent runs for its pill and its expanded list; nil when there are none to show.
    static func agentsModel(_ row: Row, now: Double) -> AgentsModel? {
        let list = agentRuns(row)
        if list.isEmpty { return nil }
        let open = list.filter { isAgentOpen($0.run) }
        let items = list.map { item -> AgentItem in
            let run = item.run
            let tip = [
                "\(or(run.type, "Agent")): \(run.description ?? "")",
                run.background == true ? "Runs in the background" : "",
                run.state == "running" && !(run.toolSummary ?? "").isEmpty ? "\(run.tool ?? ""): \(run.toolSummary ?? "")" : "",
                !(run.lastMessage ?? "").isEmpty ? "Last reply: \(run.lastMessage ?? "")" : "",
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            return AgentItem(
                id: run.id,
                state: run.state,
                type: or(run.type, "Agent"),
                text: agentText(run),
                time: agentTime(run, now: now),
                depth: min(item.depth, 2),
                title: tip
            )
        }
        let finished = list.count - open.count
        let parts = [open.isEmpty ? "" : "\(open.count) running", finished == 0 ? "" : "\(finished) finished"]
        return AgentsModel(
            total: list.count,
            running: open.count,
            needs: open.contains { $0.run.state == "needs" },
            items: items,
            shown: agentLines,
            title: "Subagents: \(parts.filter { !$0.isEmpty }.joined(separator: ", "))"
        )
    }

    static func rowModel(_ row: Row, config: StoreConfig, catalog: [SoundEntry], now: Double, dimmed: Bool) -> RowModel {
        let sid = row.sessionId ?? ""
        let alias = sid.isEmpty ? "" : (config.aliases[sid] ?? "")
        let label = rowLabel(row, alias: alias)
        let sound = Sounds.resolveSound(
            SoundConfig(projectSounds: config.projectSounds, sessionSounds: config.sessionSounds),
            row: SoundRowInfo(sessionId: row.sessionId, project: row.project),
            catalog: catalog
        )
        return RowModel(
            key: String(row.pid),
            state: row.state,
            where: label.where,
            name: label.name,
            alias: alias,
            line: stateLine(row, now: now),
            project: row.project ?? "",
            sound: SoundChip(id: sound.id, label: Sounds.soundLabel(catalog, id: sound.id), from: SoundFrom(sound.from)),
            muted: !sid.isEmpty && config.muted[sid] == true,
            hasSession: !sid.isEmpty,
            resume: sid.isEmpty ? "" : "claude --resume \(sid)",
            cwd: row.cwd ?? "",
            dimmed: dimmed,
            background: isBackground(row),
            desktop: row.entrypoint == "claude-desktop",
            agents: dimmed ? nil : agentsModel(row, now: now)
        )
    }

    static let endReasons: [String: String] = [
        "process gone": "process ended",
        "registry": "closed",
        "exit": "exited",
        "prompt_input_exit": "exited",
        "logout": "logged out",
        "clear": "cleared",
    ]

    /// One line of the history panel: where the session was, and when and how it ended.
    static func historyModel(_ entry: HistoryEntry, now: Double) -> HistoryModel {
        let elapsed = ago(now - entry.endedAt)
        return HistoryModel(
            key: entry.id,
            resumable: !entry.sessionId.isEmpty,
            where: entry.where,
            name: entry.name,
            when: elapsed == "now" ? "just now" : "\(elapsed) ago",
            reason: endReasons[entry.endReason] ?? "ended"
        )
    }

    /// The same visibility rule as state.js isVisible, for a history entry.
    static func historyVisible(_ e: HistoryEntry, showAll: Bool) -> Bool {
        if e.hidden { return false }
        if showAll { return true }
        if e.entrypoint.isEmpty { return true }
        return ["cli", "claude-desktop"].contains(e.entrypoint)
    }
}

/// A session row as the popup draws it.
public struct RowModel: Codable, Equatable {
    public var key: String
    public var state: SessionState
    public var `where`: String
    public var name: String
    public var alias: String
    public var line: String
    public var project: String
    public var sound: SoundChip
    public var muted: Bool
    public var hasSession: Bool
    public var resume: String
    public var cwd: String
    public var dimmed: Bool
    public var background: Bool
    public var desktop: Bool
    public var agents: AgentsModel?
}

public struct AgentsModel: Codable, Equatable {
    public var total: Int
    public var running: Int
    public var needs: Bool
    public var items: [AgentItem]
    public var shown: Int
    public var title: String
}

public struct AgentItem: Codable, Equatable {
    public var id: String
    public var state: String
    public var type: String
    public var text: String
    public var time: String
    public var depth: Int
    public var title: String
}

public struct HistoryModel: Codable, Equatable {
    public var key: String
    public var resumable: Bool
    public var `where`: String
    public var name: String
    public var when: String
    public var reason: String
}

/// Where a sound came from, as the popup names it.
public enum SoundFrom: String, Codable, Equatable {
    case session, project, `default`

    init(_ source: SoundSource) {
        switch source {
        case .session: self = .session
        case .project: self = .project
        case .default: self = .default
        }
    }
}

public struct SoundChip: Codable, Equatable {
    public var id: String
    public var label: String
    public var from: SoundFrom
}

/// A picker group, without file paths.
public struct PickerGroup: Codable, Equatable {
    public var name: String
    public var sounds: [PickerSound]
}

public struct PickerSound: Codable, Equatable {
    public var id: String
    public var label: String
}
