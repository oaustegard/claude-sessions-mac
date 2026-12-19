import Foundation

/// Claude Desktop keeps one `local_<id>.json` per Code session under
/// `~/Library/Application Support/Claude/claude-code-sessions/<account>/<workspace>/`, naming the CLI
/// session it runs in `cliSessionId`. History entries saved before the app recorded Desktop's own id
/// are found again through that file, so they still open in Desktop.
public enum DesktopSessions {
    public static func defaultRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    /// The `local_…` id of the Desktop session that ran CLI session `cliSessionId`, or nil.
    /// Only the file names and two fields are read; a file that will not parse is skipped.
    public static func hostSessionId(forCliSession cliSessionId: String, root: URL = defaultRoot()) -> String? {
        guard !cliSessionId.isEmpty,
              let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in walker {
            let name = url.lastPathComponent
            guard name.hasPrefix("local_"), url.pathExtension == "json" else { continue }
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let ids = [obj["cliSessionId"], obj["lastAssistantCliSessionId"]].compactMap { $0 as? String }
            if ids.contains(cliSessionId) { return String(name.dropLast(".json".count)) }
        }
        return nil
    }
}
