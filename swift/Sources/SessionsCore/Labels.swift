import Foundation

// Project and branch for a session's working folder, read straight from the
// .git files so no git process is spawned. A linked worktree reports the name
// of its main repository, so `shop` sessions in different worktrees all read
// as "shop · <branch>". Ported from labels.js.

public struct SessionLabel: Equatable {
    public var project: String
    public var branch: String?

    public init(project: String, branch: String? = nil) {
        self.project = project
        self.branch = branch
    }
}

public enum Labels {
    static let maxDepth = 40

    /// Resolves project and branch for cwd; project falls back to the folder name.
    public static func labelsFor(cwd: String) -> SessionLabel {
        let start = URL(fileURLWithPath: cwd).standardized
        let fallbackName = start.lastPathComponent.isEmpty ? cwd : start.lastPathComponent
        let fallback = SessionLabel(project: fallbackName, branch: nil)
        var dir = start
        for _ in 0..<maxDepth {
            let dotGit = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    return SessionLabel(project: dir.lastPathComponent, branch: branchOf(gitDir: dotGit))
                }
                guard let gitdirLine = readText(dotGit)?.split(separator: "\n", omittingEmptySubsequences: false)
                        .map({ String($0) })
                        .first(where: { $0.hasPrefix("gitdir:") }) else { return fallback }
                let target = gitdirLine.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                let gitDir = URL(fileURLWithPath: target, relativeTo: dir).standardized
                // A worktree's commondir points at the main .git folder; a submodule has none.
                if let common = readText(gitDir.appendingPathComponent("commondir")) {
                    let mainGit = URL(fileURLWithPath: common, relativeTo: gitDir).standardized
                    let project = mainGit.deletingLastPathComponent().lastPathComponent
                    return SessionLabel(project: project, branch: branchOf(gitDir: gitDir))
                }
                return SessionLabel(project: dir.lastPathComponent, branch: branchOf(gitDir: gitDir))
            }
            let parent = dir.deletingLastPathComponent().standardized
            if parent.path == dir.path { break }
            dir = parent
        }
        return fallback
    }

    /// The file's text, trimmed, or nil when it cannot be read.
    static func readText(_ file: URL) -> String? {
        guard let s = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The branch name, or a short sha when HEAD is detached.
    static func branchOf(gitDir: URL) -> String? {
        guard let head = readText(gitDir.appendingPathComponent("HEAD")), !head.isEmpty else { return nil }
        let refPrefix = "ref:"
        if head.hasPrefix(refPrefix) {
            let ref = head.dropFirst(refPrefix.count).drop(while: { $0 == " " || $0 == "\t" })
            let headsPrefix = "refs/heads/"
            if ref.hasPrefix(headsPrefix), ref.count > headsPrefix.count {
                return String(ref.dropFirst(headsPrefix.count))
            }
            return nil
        }
        let isSha = head.count >= 7 && head.allSatisfy { $0.isASCII && $0.isHexDigit }
        return isSha ? String(head.prefix(7)) : nil
    }
}
