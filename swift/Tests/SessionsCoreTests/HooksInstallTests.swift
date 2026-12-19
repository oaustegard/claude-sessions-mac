import XCTest
@testable import SessionsCore

final class HooksInstallTests: XCTestCase {
    typealias HI = HooksInstall

    /// The app's new command (quoted, as a path with spaces needs).
    let command = "\"/Users/me/Library/Application Support/ClaudeSessions/cs-report\""
    /// The old Node entry the 0.1.0 tray wrote.
    let nodeCommand = "/opt/homebrew/bin/node"
    let nodeScript = "/Users/me/Library/Application Support/ClaudeSessions/reporter/report.js"

    func chime(_ arg: String) -> SettingsJSON {
        .obj(["type": .string("command"),
              "command": .string("powershell -NoProfile -File \"C:\\\\Users\\\\me\\\\.claude\\\\chime.ps1\" \(arg)")])
    }

    var lockHook: SettingsJSON {
        .obj(["type": .string("command"), "command": .string("\"C:\\\\tools\\\\lock\\\\python.exe\" -m filelock hook"),
              "timeout": .number(30)])
    }

    /// A settings.json with the kinds of hooks people keep: sound scripts, loggers,
    /// lock and guard hooks, with and without matchers, command-only and with args.
    func realShape() -> SettingsJSON {
        .obj([
            "env": .obj(["SOME_FLAG": .string("1")]),
            "model": .string("opus"),
            "hooks": .obj([
                "SessionStart": .array([.obj(["matcher": .string("startup"), "hooks": .array([chime("start")])])]),
                "PostToolUse": .array([.obj([
                    "matcher": .string("Read|Bash|PowerShell|Grep|Glob|mcp__.*"),
                    "hooks": .array([.obj([
                        "type": .string("command"), "command": .string("python"),
                        "args": .array([.string("C:\\\\tools\\\\log\\\\hook_posttool.py")]),
                        "timeout": .number(15), "statusMessage": .string("tool log"), "async": .bool(true),
                    ])]),
                ])]),
                "PreCompact": .array([.obj([
                    "matcher": .string(""),
                    "hooks": .array([.obj([
                        "type": .string("command"), "command": .string("python"),
                        "args": .array([.string("C:\\\\tools\\\\log\\\\hook_posttool.py"), .string("--precompact")]),
                        "timeout": .number(15),
                    ])]),
                ])]),
                "SessionEnd": .array([
                    .obj(["hooks": .array([chime("end")])]),
                    .obj(["hooks": .array([.obj([
                        "type": .string("command"), "command": .string("python"),
                        "args": .array([.string("C:\\\\tools\\\\log\\\\receipt.py"), .string("--from-hook")]),
                        "timeout": .number(120), "async": .bool(true),
                    ])])]),
                ]),
                "Stop": .array([
                    .obj(["hooks": .array([chime("turn")])]),
                    .obj(["hooks": .array([lockHook])]),
                ]),
                "PreToolUse": .array([
                    .obj(["matcher": .string("Edit|Write|MultiEdit|NotebookEdit"), "hooks": .array([lockHook])]),
                    .obj(["matcher": .string("Skill|Agent|Task|Bash"), "hooks": .array([.obj([
                        "type": .string("command"), "command": .string("py -3 \"C:/tools/guards/route_check.py\""),
                        "timeout": .number(10),
                    ])])]),
                    .obj(["matcher": .string("Read"), "hooks": .array([.obj([
                        "type": .string("command"), "command": .string("python"),
                        "args": .array([.string("C:\\\\tools\\\\log\\\\hook_pretool.py")]), "timeout": .number(10),
                    ])])]),
                ]),
                "UserPromptSubmit": .array([.obj(["hooks": .array([.obj([
                    "type": .string("command"),
                    "command": .string("\"C:/Python314/python.exe\" \"C:/tools/guards/prompt_check.py\""),
                    "timeout": .number(10),
                ])])])]),
            ]),
        ])
    }

    /// Every hook in settings that is not the tray's, as "event|matcher|command args", sorted.
    func foreign(_ settings: SettingsJSON) -> [String] {
        var out: [String] = []
        for ev in settings.get("hooks")?.members ?? [] {
            for g in ev.value.items ?? [] {
                for h in g.get("hooks")?.items ?? [] where !HI.isOurs(h) {
                    let matcher = g.get("matcher")?.stringValue ?? "undefined"
                    out.append("\(ev.key)|\(matcher)|\(HI.hookText(h))")
                }
            }
        }
        return out.sorted()
    }

    /// The tray's own hooks under one event, as the hook objects.
    func ours(_ settings: SettingsJSON, _ event: String) -> [SettingsJSON] {
        (settings.get("hooks")?.members?.first { $0.key == event }?.value.items ?? [])
            .flatMap { $0.get("hooks")?.items ?? [] }
            .filter { HI.isOurs($0) }
    }

    func installedHook(_ cmd: String) -> SettingsJSON {
        .obj(["type": .string("command"), "command": .string(cmd), "async": .bool(true), "timeout": .number(10)])
    }

    // MARK: - pure

    func testIsOursMatchesOldAndNewEntriesAndNothingElse() {
        XCTAssertTrue(HI.isOurs(.obj(["command": .string(nodeCommand), "args": .array([.string(nodeScript)])])))
        XCTAssertTrue(HI.isOurs(.obj(["command": .string("\"\(nodeCommand)\" \"C:/x/ClaudeSessions/Reporter/report.js\"")])))
        XCTAssertTrue(HI.isOurs(.obj(["command": .string(command)])))
        XCTAssertTrue(HI.isOurs(.obj(["command": .string("/Applications/ClaudeSessions.app/Contents/MacOS/cs-report.exe")])))
        XCTAssertFalse(HI.isOurs(lockHook))
        XCTAssertFalse(HI.isOurs(chime("turn")))
        XCTAssertFalse(HI.isOurs(.obj(["command": .string("node"), "args": .array([.string("C:\\\\other\\\\reporter\\\\report.js")])])))
        XCTAssertFalse(HI.isOurs(.obj(["command": .string("/usr/bin/cs-reporter")])))
    }

    func testInstallAddsOneAsyncHookPerEventAndLeavesEveryOtherHookAlone() {
        let before = realShape()
        let settings = HI.applyInstall(before, command: command)
        for ev in HI.events {
            XCTAssertEqual(ours(settings, ev), [installedHook(command)], ev)
            let group = settings.get("hooks")?.members?.first { $0.key == ev }?.value.items?
                .first { ($0.get("hooks")?.items ?? []).contains(where: HI.isOurs) }
            XCTAssertNil(group?.get("matcher"), "\(ev) group has no matcher")
        }
        XCTAssertEqual(foreign(settings), foreign(before), "the Stop chime and every other hook stay")
        XCTAssertEqual(settings.get("env"), before.get("env"))
        XCTAssertEqual(settings.get("model"), .string("opus"))
        XCTAssertEqual(HI.hookStatus(settings), HI.Status(installed: true, partial: false, events: HI.events))
    }

    func testInstallIsIdempotentAndReplacesAnOlderCopyInsteadOfAddingASecond() {
        let once = HI.applyInstall(realShape(), command: command)
        XCTAssertEqual(HI.applyInstall(once, command: command), once)
        let moved = HI.applyInstall(once, command: "\"D:\\\\Data\\\\ClaudeSessions\\\\cs-report.exe\"")
        for ev in HI.events {
            let hooks = ours(moved, ev)
            XCTAssertEqual(hooks.count, 1, ev)
            XCTAssertEqual(hooks.first?.get("command")?.stringValue, "\"D:\\\\Data\\\\ClaudeSessions\\\\cs-report.exe\"")
        }
    }

    func testMigrationReplacesOldNodeEntryWithNewCommandAndKeepsTheUsersOwnHook() {
        // Old 0.1.0 Node entries plus the user's own chime and lock hooks.
        let oldNode = SettingsJSON.obj(["type": .string("command"), "command": .string(nodeCommand),
                                     "args": .array([.string(nodeScript)]), "async": .bool(true),
                                     "timeout": .number(10)])
        var hooks = realShape().get("hooks")?.members ?? []
        for ev in HI.events {
            var groups = hooks.first { $0.key == ev }?.value.items ?? []
            groups.append(.obj(["hooks": .array([oldNode])]))
            hooks.setValue(ev, .array(groups))
        }
        // Rebuild settings with the old entries in place of the new ones.
        var root = realShape().members ?? []
        root.removeAll { $0.key == "hooks" }
        root.append(SettingsJSONMember(key: "hooks", value: .object(hooks)))
        let settings = SettingsJSON.object(root)
        XCTAssertEqual(ours(settings, "Stop").count, 1, "old entries are present before migration")

        let migrated = HI.applyInstall(settings, command: command)
        for ev in HI.events {
            XCTAssertEqual(ours(migrated, ev), [installedHook(command)], "\(ev) migrated, not duplicated")
        }
        XCTAssertEqual(foreign(migrated), foreign(realShape()), "the user's own hooks are kept")
    }

    func testUninstallGivesBackTheOriginalSettingsInTheSameOrder() {
        let back = HI.applyUninstall(HI.applyInstall(realShape(), command: command))
        XCTAssertEqual(back.settings, realShape())
        XCTAssertEqual(back.removed, HI.events.count)
        XCTAssertEqual(back.restored, 0)
        XCTAssertEqual(HI.hookStatus(back.settings), HI.Status(installed: false, partial: false, events: []))
    }

    func testUninstallPutsBackAStashedHookOnceWithItsMatcher() {
        var installed = HI.applyInstall(realShape(), command: command)
        // Remove the Stop chime, as 0.1.0 did while the tray was in.
        var root = installed.members ?? []
        var hooks = root.first { $0.key == "hooks" }?.value.members ?? []
        let stopGroups = (hooks.first { $0.key == "Stop" }?.value.items ?? []).filter {
            !($0.get("hooks")?.items ?? []).contains { $0.get("command") == chime("turn").get("command") }
        }
        hooks.setValue("Stop", .array(stopGroups))
        root.setValue("hooks", .object(hooks))
        installed = .object(root)

        let back = HI.applyUninstall(installed, stashed: [HI.Stashed(event: "Stop", matcher: nil, hook: chime("turn"))])
        XCTAssertEqual(back.restored, 1)
        XCTAssertEqual(back.settings, realShape(), "chime back in its old place")

        let present = HI.applyUninstall(HI.applyInstall(realShape(), command: command),
                                        stashed: [HI.Stashed(event: "Stop", matcher: nil, hook: chime("turn"))])
        XCTAssertEqual(present.restored, 0, "not added twice when it is already there")
        XCTAssertEqual(present.settings, realShape())

        let m = HI.applyUninstall(.obj([:]), stashed: [HI.Stashed(event: "Stop", matcher: .string("x"), hook: chime("turn"))])
        XCTAssertEqual(m.settings.get("hooks")?.get("Stop"), .array([.obj(["matcher": .string("x"),
                                                                           "hooks": .array([chime("turn")])])]))
    }

    func testInstallWorksOnSettingsWithNoHooksAndUninstallLeavesAnEmptyHooksObject() {
        let settings = HI.applyInstall(.obj(["theme": .string("dark")]), command: command)
        XCTAssertEqual(settings.get("hooks")?.members?.map { $0.key }, HI.events)
        XCTAssertEqual(HI.applyUninstall(settings).settings, .obj(["theme": .string("dark"), "hooks": .object([])]))
    }

    func testCommandThatIsNotOursIsRefused() {
        let sb = Sandbox(text: "{}")
        defer { sb.done() }
        XCTAssertThrowsError(try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: "/usr/bin/true")) {
            XCTAssertEqual($0 as? HooksInstallError, .notOurs("/usr/bin/true"))
        }
        XCTAssertEqual(try String(contentsOf: sb.settingsFile, encoding: .utf8), "{}")
    }

    // MARK: - disk

    private struct Sandbox {
        let dir: URL
        let settingsFile: URL
        let stashFile: URL

        init(text: String?) {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-hooks-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            settingsFile = dir.appendingPathComponent("settings.json")
            stashFile = dir.appendingPathComponent("app").appendingPathComponent("stashed-hooks.json")
            if let text = text {
                try? text.write(to: settingsFile, atomically: true, encoding: .utf8)
            }
        }

        func backups() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasPrefix("settings.json.bak-claudesessions-") }
        }

        func text() throws -> String { try String(contentsOf: settingsFile, encoding: .utf8) }

        func done() { try? FileManager.default.removeItem(at: dir) }
    }

    private func prettyText(_ v: SettingsJSON) -> String { SettingsJSONCodec.pretty(v) + "\n" }

    func testInstallAndUninstallOnDiskBackUpAndComeBackByteForByte() throws {
        let original = prettyText(realShape())
        let sb = Sandbox(text: original)
        defer { sb.done() }
        XCTAssertTrue(try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command))
        XCTAssertEqual(sb.backups().count, 1)
        XCTAssertEqual(try String(contentsOf: sb.dir.appendingPathComponent(sb.backups()[0]), encoding: .utf8), original)
        let written = try sb.text()
        XCTAssertTrue(written.hasSuffix("}\n") && written.contains("\n  \"hooks\": {\n"), "2-space indent, trailing newline")
        XCTAssertEqual(try HooksInstallFiles.status(settingsFile: sb.settingsFile),
                       HI.Status(installed: true, partial: false, events: HI.events))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sb.stashFile.path), "nothing moved aside")

        XCTAssertFalse(try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command))
        XCTAssertEqual(sb.backups().count, 1, "no backup when nothing changes")

        let result = try HooksInstallFiles.uninstall(settingsFile: sb.settingsFile, stashFile: sb.stashFile)
        XCTAssertEqual(result.removed, HI.events.count)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(try sb.text(), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sb.dir.path).filter { $0.hasSuffix(".tmp") }, [])
    }

    func testStashLeftBy010SurvivesReinstallAndIsPutBackAndDeletedOnUninstall() throws {
        var without = realShape().members ?? []
        var hooks = without.first { $0.key == "hooks" }?.value.members ?? []
        hooks.setValue("Stop", .array(Array((hooks.first { $0.key == "Stop" }?.value.items ?? []).dropFirst())))
        without.setValue("hooks", .object(hooks))
        let original = prettyText(realShape())
        let sb = Sandbox(text: prettyText(.object(without)))
        defer { sb.done() }
        try FileManager.default.createDirectory(at: sb.stashFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stash = SettingsJSONCodec.pretty(.obj(["v": .number(1), "hooks": .array([.obj(["event": .string("Stop"), "hook": chime("turn")])])]))
        try stash.write(to: sb.stashFile, atomically: true, encoding: .utf8)

        try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command)
        XCTAssertEqual(try String(contentsOf: sb.stashFile, encoding: .utf8), stash, "install leaves the stash alone")

        let result = try HooksInstallFiles.uninstall(settingsFile: sb.settingsFile, stashFile: sb.stashFile)
        XCTAssertEqual(result.removed, HI.events.count)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(try sb.text(), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sb.stashFile.path))
    }

    func testUpgradeBringsAnOlderInstallUpToDateAndNeverAddsRemovedHooks() throws {
        let sb = Sandbox(text: prettyText(realShape()))
        defer { sb.done() }
        try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command)
        // Simulate an older install that lacked the two subagent events.
        var root = try SettingsJSONCodec.parse(sb.text()).members ?? []
        var hooks = root.first { $0.key == "hooks" }?.value.members ?? []
        hooks.removeValue("SubagentStart")
        hooks.removeValue("SubagentStop")
        root.setValue("hooks", .object(hooks))
        try prettyText(.object(root)).write(to: sb.settingsFile, atomically: true, encoding: .utf8)
        XCTAssertTrue(try HooksInstallFiles.status(settingsFile: sb.settingsFile).partial)

        let up = try HooksInstallFiles.upgrade(settingsFile: sb.settingsFile, command: command)
        XCTAssertEqual(up.upgraded, true)
        XCTAssertEqual(up.reason, "events")
        XCTAssertEqual(up.settingsChanged, true)
        XCTAssertEqual(try HooksInstallFiles.status(settingsFile: sb.settingsFile),
                       HI.Status(installed: true, partial: false, events: HI.events))
        let again = try HooksInstallFiles.upgrade(settingsFile: sb.settingsFile, command: command)
        XCTAssertEqual(again.upgraded, false)
        XCTAssertEqual(again.reason, "current")

        let sb2 = Sandbox(text: prettyText(realShape()))
        defer { sb2.done() }
        let none = try HooksInstallFiles.upgrade(settingsFile: sb2.settingsFile, command: command)
        XCTAssertEqual(none.upgraded, false)
        XCTAssertEqual(none.reason, "not installed")
        XCTAssertEqual(try sb2.text(), prettyText(realShape()))
        XCTAssertEqual(sb2.backups().count, 0)
    }

    func testSettingsThatDoNotParseAreNeverWritten() throws {
        let sb = Sandbox(text: "{ \"hooks\": { broken")
        defer { sb.done() }
        XCTAssertThrowsError(try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command)) {
            XCTAssertTrue(String(describing: $0).contains("does not parse"))
        }
        XCTAssertThrowsError(try HooksInstallFiles.uninstall(settingsFile: sb.settingsFile, stashFile: sb.stashFile)) {
            XCTAssertTrue(String(describing: $0).contains("does not parse"))
        }
        XCTAssertEqual(try sb.text(), "{ \"hooks\": { broken")
        XCTAssertEqual(sb.backups(), [])

        let arr = Sandbox(text: "[]")
        defer { arr.done() }
        XCTAssertThrowsError(try HooksInstallFiles.install(settingsFile: arr.settingsFile, command: command)) {
            XCTAssertTrue(String(describing: $0).contains("not a JSON object"))
        }
    }

    func testCRLFFilesKeepCRLFAndAMissingSettingsFileIsCreated() throws {
        let crlf = prettyText(.obj(["hooks": .object([])])).replacingOccurrences(of: "\n", with: "\r\n")
        let sb = Sandbox(text: crlf)
        defer { sb.done() }
        try HooksInstallFiles.install(settingsFile: sb.settingsFile, command: command)
        let text = try sb.text()
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "every newline is CRLF")

        let none = Sandbox(text: nil)
        defer { none.done() }
        XCTAssertTrue(try HooksInstallFiles.install(settingsFile: none.settingsFile, command: command))
        XCTAssertEqual(try HooksInstallFiles.status(settingsFile: none.settingsFile).installed, true)
        XCTAssertEqual(none.backups(), [])
    }

    func testSettingsJSONCodecKeepsKeyOrderAndRoundTrips() throws {
        let text = "{\"b\":1,\"a\":[true,null,\"x\\n\\\"y\\\"\"],\"c\":{}}"
        let v = try SettingsJSONCodec.parse(text)
        XCTAssertEqual(v.members?.map { $0.key }, ["b", "a", "c"])
        XCTAssertEqual(SettingsJSONCodec.pretty(v), "{\n  \"b\": 1,\n  \"a\": [\n    true,\n    null,\n    \"x\\n\\\"y\\\"\"\n  ],\n  \"c\": {}\n}")
        XCTAssertThrowsError(try SettingsJSONCodec.parse("{} trailing"))
    }
}
