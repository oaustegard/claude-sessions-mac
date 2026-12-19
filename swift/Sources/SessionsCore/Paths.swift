import Foundation

/// File locations for the app's data, ported from paths.js.
/// Every function takes an optional home-like base so tests can use a temp dir.
public enum Paths {
    /// Default base: the user's home folder.
    static func home(_ base: URL?) -> URL {
        base ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// ~/Library/Application Support/ClaudeSessions, or $CLAUDE_SESSIONS_DIR when it is set (as in reporter/report.js).
    public static func dataDir(_ base: URL? = nil) -> URL {
        if base == nil, let dir = ProcessInfo.processInfo.environment["CLAUDE_SESSIONS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return home(base)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("ClaudeSessions", isDirectory: true)
    }

    public static func serverFile(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("server.json") }
    public static func spoolFile(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("spool.jsonl") }
    public static func stateFile(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("state.json") }
    public static func reporterDir(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("reporter", isDirectory: true) }
    public static func configDir(_ base: URL? = nil) -> URL { dataDir(base) }
    public static func configFile(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("config.json") }
    public static func soundsDir(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("sounds", isDirectory: true) }
    public static func stashFile(_ base: URL? = nil) -> URL { dataDir(base).appendingPathComponent("stashed-hooks.json") }

    /// ~/.claude
    public static func claudeDir(_ base: URL? = nil) -> URL {
        home(base).appendingPathComponent(".claude", isDirectory: true)
    }

    public static func settingsFile(_ base: URL? = nil) -> URL { claudeDir(base).appendingPathComponent("settings.json") }
    public static func sessionsDir(_ base: URL? = nil) -> URL { claudeDir(base).appendingPathComponent("sessions", isDirectory: true) }
}
