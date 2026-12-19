import Foundation

// Is a session's claude process still running? A dead PID, or a live PID whose
// process started at a different time from the one the registry recorded
// (the system reused the number), both mean the session is gone. Ported from
// liveness.js; the process-table lookups (ps lstart) are injected as closures
// by the caller. The start-time parsing and comparison from focus.js live here.

public struct LivenessRow: Equatable {
    public var pid: Int
    /// The registry's procStart: ps lstart text in UTC, e.g. "Thu Oct 22 02:08:34 2026".
    public var procStart: String?

    public init(pid: Int, procStart: String? = nil) {
        self.pid = pid
        self.procStart = procStart
    }
}

public enum Liveness {
    /// ps reports start times to the second.
    static let sameStartMs: Double = 1000

    /// True when the process exists. EPERM means it exists under another owner.
    public static func isAlive(pid: Int) -> Bool {
        if kill(pid_t(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    /// PIDs of the rows whose process is gone. `createdAt(pid)` returns the
    /// process start time in ms since 1970, or nil when it cannot tell; a nil
    /// never ends a session.
    public static func deadPids(_ rows: [LivenessRow],
                                alive: (Int) -> Bool,
                                createdAt: (Int) -> Double?) -> [Int] {
        var dead: [Int] = []
        for row in rows {
            if !alive(row.pid) {
                dead.append(row.pid)
            } else if let ps = row.procStart, !ps.isEmpty, !sameStart(ps, createdMs: createdAt(row.pid)) {
                dead.append(row.pid)
            }
        }
        return dead
    }

    /// ps lstart text (UTC) to ms since 1970, or nil when it does not parse.
    public static func parseLstart(_ s: String?) -> Double? {
        let collapsed = (s ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
        if collapsed.isEmpty { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f.date(from: collapsed).map { $0.timeIntervalSince1970 * 1000 }
    }

    /// True when the process that started at `createdMs` is the one the registry
    /// saw start. With nothing to compare, it is the same process.
    public static func sameStart(_ procStart: String?, createdMs: Double?) -> Bool {
        guard let ps = procStart, let created = createdMs else { return true }
        guard let want = parseLstart(ps) else { return true }
        return abs(want - created) <= sameStartMs
    }
}
