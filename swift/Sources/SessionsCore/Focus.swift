import Foundation

/// Brings a session's terminal to the front and tells a live process from a
/// reused PID. Ported from focus.js. The pure parts (parsePs, ancestry,
/// appBundle, chooseApp, focusScript, sameStart, describeTab) take their input
/// as values. Process and AppleScript execution is injected through
/// `CommandRunner`, `ProcessSnapshot` and related closures, so tests never run
/// osascript. The `live*` helpers at the bottom use the real ps, open and osascript.
public enum Focus {
    /// Processes that host many unrelated programs. The walk up from claude stops before them.
    static let stopAt: Set<String> = ["launchd", "kernel_task"]
    static let maxDepth = 24
    /// ps reports start times to the second.
    public static let sameStartMs: Int64 = 1000
    public static let scriptTimeout: TimeInterval = 4

    /// A row of `ps -axo pid=,ppid=,comm=`.
    public struct Proc: Equatable {
        public let pid: Int
        public let ppid: Int
        public let name: String
        public let exe: String

        public init(pid: Int, ppid: Int, name: String, exe: String) {
            self.pid = pid
            self.ppid = ppid
            self.name = name
            self.exe = exe
        }
    }

    /// Terminals that can select the tab whose tty is the session's. Any other app is brought forward whole.
    public enum AppKind: String, Equatable {
        case terminal, iterm, app
    }

    /// The app to bring forward, as chooseApp returns it.
    public struct AppPick: Equatable {
        public let app: String
        public let kind: AppKind
        public let via: String
    }

    /// The session fields focus needs: its pid and the desktop-link fields.
    public struct Target: Equatable {
        public var pid: Int
        public var entrypoint: String?
        public var hostSessionId: String?

        public init(pid: Int, entrypoint: String? = nil, hostSessionId: String? = nil) {
            self.pid = pid
            self.entrypoint = entrypoint
            self.hostSessionId = hostSessionId
        }
    }

    /// Outcome of a tab switch, for the log.
    public struct TabResult: Equatable {
        public var ok: Bool
        public var reason: String?
        public var tty: String?
        public var link: String?

        public init(ok: Bool, reason: String? = nil, tty: String? = nil, link: String? = nil) {
            self.ok = ok
            self.reason = reason
            self.tty = tty
            self.link = link
        }
    }

    /// What focusSession did: `ok` is about the app. `tab` says why the tab was not switched, when it was not.
    public struct Result: Equatable {
        public var ok: Bool
        public var reason: String?
        public var via: String?
        public var title: String?
        public var tab: TabResult?
    }

    /// The outcome of running an external command.
    public struct CommandResult: Equatable {
        public var ok: Bool
        public var out: String
        public var err: String
    }

    public typealias CommandRunner = (_ file: String, _ args: [String]) -> CommandResult
    public typealias ProcessSnapshot = () -> [Int: Proc]
    /// Start time of a pid in ms since the epoch, or nil when unknown.
    public typealias CreatedAt = (_ pid: Int) -> Int64?
    /// The controlling tty of a pid (e.g. "ttys003"), or nil.
    public typealias TtyOf = (_ pid: Int) -> String?

    // MARK: - pure parts

    /// `ps -axo pid=,ppid=,comm=` output to a dictionary keyed by pid.
    public static func parsePs(_ text: String) -> [Int: Proc] {
        var procs: [Int: Proc] = [:]
        for raw in text.components(separatedBy: "\n") {
            let line = raw.drop(while: { $0.isWhitespace })
            let pidText = line.prefix(while: { $0.isASCII && $0.isNumber })
            guard !pidText.isEmpty else { continue }
            let afterPid = line.dropFirst(pidText.count)
            guard afterPid.first?.isWhitespace == true else { continue }
            let rest1 = afterPid.drop(while: { $0.isWhitespace })
            let ppidText = rest1.prefix(while: { $0.isASCII && $0.isNumber })
            guard !ppidText.isEmpty else { continue }
            let afterPpid = rest1.dropFirst(ppidText.count)
            guard afterPpid.first?.isWhitespace == true else { continue }
            let exe = String(afterPpid.drop(while: { $0.isWhitespace }).reversed().drop(while: { $0.isWhitespace }).reversed())
            guard !exe.isEmpty, let pid = Int(pidText), let ppid = Int(ppidText) else { continue }
            procs[pid] = Proc(pid: pid, ppid: ppid, name: (exe as NSString).lastPathComponent, exe: exe)
        }
        return procs
    }

    /// The process and its ancestors, nearest first. Stops at a host process,
    /// a missing parent, or a parent that started after its child (a reused PID).
    public static func ancestry(_ pid: Int, _ procs: [Int: Proc], createdOf: CreatedAt = { _ in nil }) -> [Proc] {
        var chain: [Proc] = []
        guard var cur = procs[pid] else { return chain }
        var curCreated = createdOf(cur.pid)
        while chain.count < maxDepth {
            if stopAt.contains(cur.name) { break }
            chain.append(cur)
            guard cur.ppid != 0, cur.ppid != cur.pid, let parent = procs[cur.ppid] else { break }
            if chain.contains(where: { $0.pid == parent.pid }) { break }
            let parentCreated = createdOf(parent.pid)
            if let p = parentCreated, let c = curCreated, p > c + sameStartMs { break }
            cur = parent
            curCreated = parentCreated
        }
        return chain
    }

    /// The outermost .app bundle an executable lives in, or nil.
    public static func appBundle(_ exe: String?) -> String? {
        guard let exe = exe, let r = exe.range(of: ".app/") else { return nil }
        return String(exe[exe.startIndex..<r.upperBound].dropLast())
    }

    /// The nearest ancestor that lives in an .app bundle. The claude process itself is skipped,
    /// since Claude Code's own binary may ship inside one.
    public static func chooseApp(_ chain: [Proc]) -> AppPick? {
        for proc in chain.dropFirst() {
            guard let app = appBundle(proc.exe) else { continue }
            let base = (app as NSString).lastPathComponent
            return AppPick(app: app, kind: scriptable(base) ?? .app, via: proc.name)
        }
        return nil
    }

    /// Scriptable terminals, keyed by the bundle's file name.
    static func scriptable(_ bundleName: String) -> AppKind? {
        switch bundleName {
        case "Terminal.app": return .terminal
        case "iTerm.app", "iTerm2.app": return .iterm
        default: return nil
        }
    }

    /// `^ttys?\d+$`
    static func isTtyName(_ s: String) -> Bool {
        var rest = Substring(s)
        guard rest.hasPrefix("tty") else { return false }
        rest = rest.dropFirst(3)
        if rest.hasPrefix("s") { rest = rest.dropFirst() }
        return !rest.isEmpty && rest.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The AppleScript string literal for `s`: backslashes and double quotes escaped.
    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// AppleScript that selects the tab whose tty is `tty` and raises its window.
    /// It returns "ok" when found and "none" when not. Nil for apps with no such script or a bad tty.
    public static func focusScript(_ kind: AppKind, tty: String?) -> String? {
        guard let tty = tty, isTtyName(tty) else { return nil }
        let dev = quote("/dev/\(tty)")
        switch kind {
        case .terminal:
            return [
                "tell application id \"com.apple.Terminal\"",
                "  repeat with w in windows",
                "    repeat with t in tabs of w",
                "      if tty of t is \(dev) then",
                "        set selected of t to true",
                "        set index of w to 1",
                "        activate",
                "        return \"ok\"",
                "      end if",
                "    end repeat",
                "  end repeat",
                "end tell",
                "return \"none\"",
            ].joined(separator: "\n")
        case .iterm:
            return [
                "tell application id \"com.googlecode.iterm2\"",
                "  repeat with w in windows",
                "    repeat with t in tabs of w",
                "      repeat with s in sessions of t",
                "        if tty of s is \(dev) then",
                "          select w",
                "          select t",
                "          select s",
                "          activate",
                "          return \"ok\"",
                "        end if",
                "      end repeat",
                "    end repeat",
                "  end repeat",
                "end tell",
                "return \"none\"",
            ].joined(separator: "\n")
        case .app:
            return nil
        }
    }

    /// The claude:// link that opens a Claude Desktop Code session, or nil for any other session.
    public static func desktopLink(_ row: Target?) -> String? {
        guard let row = row, row.entrypoint == "claude-desktop", let id = row.hostSessionId else { return nil }
        // ^local_[A-Za-z0-9-]{1,100}$
        guard id.hasPrefix("local_") else { return nil }
        let rest = id.dropFirst(6)
        guard (1...100).contains(rest.count), rest.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }) else {
            return nil
        }
        return "claude://code/continue?session=\(id)"
    }

    /// ps's lstart text read in UTC ("Thu Oct 22 02:08:34 2026") to ms since the epoch, or nil.
    public static func parseLstart(_ s: String?) -> Int64? {
        let t = (s ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !t.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        guard let date = formatter.date(from: t) else { return nil }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// True when the process that started at `createdMs` is the one the registry saw start.
    /// `procStart` is ps's lstart text in UTC.
    public static func sameStart(_ procStart: String?, _ createdMs: Int64?) -> Bool {
        guard let procStart = procStart, let createdMs = createdMs else { return true }
        guard let want = parseLstart(procStart) else { return true }
        return abs(want - createdMs) <= sameStartMs
    }

    /// The answer for the log, in words.
    public static func describeTab(_ tab: TabResult?) -> String {
        guard let tab = tab else { return "" }
        if !tab.ok { return "tab not switched: \(tab.reason ?? "no reason given")" }
        if let link = tab.link { return "opened \(link)" }
        return "tab on \(tab.tty ?? "")"
    }

    // MARK: - shell (injected)

    /// Brings the row's terminal to the front and, in Terminal and iTerm2, selects its tab.
    /// Every process fact and every command goes through the injected closures.
    public static func focusSession(
        _ row: Target?,
        snapshot: ProcessSnapshot,
        createdAt: CreatedAt,
        ttyOf: TtyOf,
        run: CommandRunner
    ) -> Result {
        guard let row = row, row.pid != 0 else { return Result(ok: false, reason: "no process") }
        let procs = snapshot()
        if procs[row.pid] == nil { return Result(ok: false, reason: "process gone") }
        let chain = ancestry(row.pid, procs, createdOf: createdAt)
        guard let pick = chooseApp(chain) else {
            let names = chain.map { $0.name }.joined(separator: " < ")
            return Result(ok: false, reason: "no window (\(names.isEmpty ? "no chain" : names))")
        }
        let title = ((pick.app as NSString).lastPathComponent as NSString).deletingPathExtension
        if let link = desktopLink(row) {
            // Opens the app on that session; open -a below would show whichever was last.
            let r = run("/usr/bin/open", [link])
            if r.ok { return Result(ok: true, via: pick.via, title: title, tab: TabResult(ok: true, link: link)) }
        }
        var tab: TabResult?
        if let tty = ttyOf(row.pid), let script = focusScript(pick.kind, tty: tty) {
            let r = run("/usr/bin/osascript", ["-e", script])
            if r.ok && r.out == "ok" {
                return Result(ok: true, via: pick.via, title: title, tab: TabResult(ok: true, tty: tty))
            }
            tab = TabResult(ok: false, reason: r.ok ? "no tab on \(tty)" : r.err)
        }
        // open -a needs no Automation permission and works for every app.
        let r = run("/usr/bin/open", ["-a", pick.app])
        return Result(ok: r.ok, reason: r.ok ? nil : "open failed: \(r.err)", via: pick.via, title: title, tab: tab)
    }

    // MARK: - live helpers (real ps, open and osascript)

    /// Runs a command with a timeout and returns its trimmed stdout and stderr.
    public static func liveRun(_ file: String, _ args: [String], timeout: TimeInterval = scriptTimeout) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: file)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return CommandResult(ok: false, out: "", err: error.localizedDescription)
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return CommandResult(ok: false, out: "", err: "timed out")
        }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let ok = process.terminationStatus == 0
        return CommandResult(ok: ok, out: out.trimmingCharacters(in: .whitespacesAndNewlines),
                             err: ok ? "" : err.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// ps with UTC and C locale, as focus.js does. Returns stdout even when ps exits 1 (a pid is gone).
    public static func livePs(_ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["TZ"] = "UTC"
        env["LC_ALL"] = "C"
        process.environment = env
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Every process, keyed by pid.
    public static func liveSnapshot() -> [Int: Proc] {
        parsePs(livePs(["-axo", "pid=,ppid=,comm="]))
    }

    /// The process's start time in ms, or nil when it is gone.
    public static func liveCreatedAt(_ pid: Int) -> Int64? {
        parseLstart(livePs(["-o", "lstart=", "-p", String(pid)]))
    }

    /// The process's controlling terminal, e.g. "ttys003", or nil.
    public static func liveTtyOf(_ pid: Int) -> String? {
        let t = livePs(["-o", "tty=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t == "??") ? nil : t
    }
}
