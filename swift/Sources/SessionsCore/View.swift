import Foundation

// Words the tray shows: the tooltip, the menu's lines and the toasts.
// Ported from view.js. Pure: `now` is always an argument, and times are epoch
// milliseconds, as in state.js.
//
// Named TrayText rather than View, so a file that imports both SwiftUI and
// SessionsCore does not see two types called View.

public enum TrayText {
    public static let tooltipMax = 127 // a tooltip longer than this is clipped (UTF-16 units)
    public static let menuMax = 90
    static let morningHour = 8

    static let verbs: [AlertKind: String] = [.needs: "needs you", .done: "finished", .error: "failed"]

    private static let headRegex = try! NSRegularExpression(pattern: "^\\s*(#+|[-*>]|\\d+\\.)\\s+")
    private static let markRegex = try! NSRegularExpression(pattern: "\\*\\*|__|`")

    /// A toast's title and body.
    public struct Toast: Equatable {
        public let title: String
        public let body: String

        public init(title: String, body: String) {
            self.title = title
            self.body = body
        }
    }

    /// Cuts to `n` UTF-16 units, the last one an ellipsis (JS string length).
    public static func clip(_ s: String?, _ n: Int) -> String {
        guard let s, !s.isEmpty else { return "" }
        if s.utf16.count <= n { return s }
        return String(decoding: Array(s.utf16.prefix(n - 1)), as: UTF16.self) + "…"
    }

    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

    static func millis(_ d: Date) -> Double { (d.timeIntervalSince1970 * 1000).rounded() }

    /// Local "HH:mm".
    public static func hhmm(_ t: Double) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date(t))
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// "1 needs you, 2 done, 1 working" for the live sessions in a summary.
    public static func countsText(_ c: Counts) -> String {
        var parts: [String] = []
        if c.needs > 0 { parts.append("\(c.needs) \(c.needs == 1 ? "needs" : "need") you") }
        if c.error > 0 { parts.append("\(c.error) failed") }
        if c.done > 0 { parts.append("\(c.done) done") }
        if c.working > 0 { parts.append("\(c.working) working") }
        if c.idle > 0 { parts.append("\(c.idle) idle") }
        return parts.joined(separator: ", ")
    }

    public static func headerText(_ summary: Summary) -> String {
        if summary.total == 0 { return "No Claude Code sessions" }
        return "\(summary.total) session\(summary.total == 1 ? "" : "s"): \(countsText(summary.counts))"
    }

    public static func tooltip(_ summary: Summary, hooksInstalled: Bool = true, dndUntil: Double = 0, now: Double) -> String {
        var text: String
        if !hooksInstalled { text = "hooks not installed" }
        else if summary.total == 0 { text = "no sessions" }
        else { text = countsText(summary.counts) }
        if dndUntil > now { text += " (quiet until \(hhmm(dndUntil)))" }
        return clip("Claude Sessions: \(text)", tooltipMax)
    }

    /// Menu text as shown. macOS menus have no "&" shortcut marker to escape.
    public static func menuText(_ s: String) -> String { s }

    public static func menuLabel(_ row: Row, alias: String? = nil, now: Double) -> String {
        let label = rowLabel(row, alias: alias)
        let head = label.name.isEmpty ? label.where : "\(label.where): \(clip(label.name, 32))"
        return menuText(clip("\(head)  ·  \(stateLine(row, now: now))", menuMax))
    }

    /// The first line of a Markdown reply with its markup taken off.
    public static func plainLine(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for raw in lines {
            var line = strip(headRegex, raw)
            line = strip(markRegex, line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return line }
        }
        return ""
    }

    private static func strip(_ re: NSRegularExpression, _ s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }

    private static func or(_ s: String?, _ fallback: String) -> String {
        guard let s, !s.isEmpty else { return fallback }
        return s
    }

    public static func toastFor(_ kind: AlertKind, row: Row, alias: String? = nil) -> Toast {
        let label = rowLabel(row, alias: alias)
        let detail: String
        switch kind {
        case .needs: detail = or(row.needsReason, "Claude needs you")
        case .error: detail = or(row.error, "The turn ended with an error")
        case .done: detail = or(plainLine(row.lastMessage), "Turn finished")
        }
        return Toast(
            title: clip("\(label.where) \(verbs[kind] ?? kind.rawValue)", 64),
            body: label.name.isEmpty ? clip(detail, 200) : "\(clip(label.name, 60))\n\(clip(detail, 160))"
        )
    }

    /// The next 8:00 after `now`, local time.
    public static func nextMorning(_ now: Double) -> Double {
        let cal = Calendar.current
        let d = date(now)
        var t = cal.date(bySettingHour: morningHour, minute: 0, second: 0, of: d) ?? d
        if millis(t) <= now { t = cal.date(byAdding: .day, value: 1, to: t) ?? t }
        return millis(t)
    }

    public static func morningLabel(_ now: Double) -> String {
        let t = nextMorning(now)
        let sameDay = Calendar.current.isDate(date(t), inSameDayAs: date(now))
        return "Until \(sameDay ? "" : "tomorrow ")\(hhmm(t))"
    }

    /// The end of a do-not-disturb choice: "30m", "1h" or "morning"; 0 for anything else.
    public static func dndUntil(_ choice: String, now: Double) -> Double {
        switch choice {
        case "30m": return now + 30 * 60 * 1000
        case "1h": return now + 60 * 60 * 1000
        case "morning": return nextMorning(now)
        default: return 0
        }
    }
}
