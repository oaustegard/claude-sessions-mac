import XCTest
@testable import SessionsCore

final class SoundsTests: XCTestCase {
    private func tmpDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-sounds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func touch(_ dir: URL, _ names: String...) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in names {
            try "x".write(to: dir.appendingPathComponent(n), atomically: true, encoding: .utf8)
        }
    }

    private func row(_ project: String?, _ sessionId: String? = "s1") -> SoundRowInfo {
        SoundRowInfo(sessionId: sessionId, project: project)
    }

    func testProjectKeepsItsSoundAndNextProjectGetsNextUnused() {
        var config = SoundConfig()
        let first = Sounds.resolveSound(config, row: row("Shop"))
        XCTAssertEqual(first, SoundChoice(id: "synth:cloud", from: .project,
                                          assign: SoundAssignment(project: "shop", id: "synth:cloud")))
        config.projectSounds["shop"] = first.id
        XCTAssertEqual(Sounds.resolveSound(config, row: row("shop", "s2")),
                       SoundChoice(id: "synth:cloud", from: .project))
        XCTAssertEqual(Sounds.resolveSound(config, row: row("site")).id, "synth:harp")
    }

    func testSessionOverrideWinsAndRowWithNoProjectBorrowsWithoutKeeping() {
        let config = SoundConfig(projectSounds: ["shop": "synth:harp"], sessionSounds: ["s1": "mac:Glass.aiff"])
        let catalog = Sounds.builtIn + [SoundEntry(id: "mac:Glass.aiff", label: "Glass", group: "macOS")]
        XCTAssertEqual(Sounds.resolveSound(config, row: row("shop"), catalog: catalog),
                       SoundChoice(id: "mac:Glass.aiff", from: .session))
        XCTAssertEqual(Sounds.resolveSound(config, row: row("shop", "s9"), catalog: catalog),
                       SoundChoice(id: "synth:harp", from: .project))
        XCTAssertEqual(Sounds.resolveSound(SoundConfig(), row: SoundRowInfo(sessionId: nil, project: nil)),
                       SoundChoice(id: "synth:cloud", from: .default))
    }

    func testSoundWhoseFileIsGoneFallsBack() {
        let config = SoundConfig(projectSounds: ["shop": "custom:gone.wav", "site": "synth:cloud"],
                                 sessionSounds: ["s1": "custom:gone.wav"])
        XCTAssertEqual(Sounds.resolveSound(config, row: row("shop")),
                       SoundChoice(id: "synth:harp", from: .project,
                                   assign: SoundAssignment(project: "shop", id: "synth:harp")))
    }

    func testNextUnusedTakesLeastUsedPoolSoundEarliestOnTie() {
        XCTAssertEqual(Sounds.nextUnused([:]), "synth:cloud")
        XCTAssertEqual(Sounds.nextUnused(["a": "synth:cloud", "b": "synth:hoot"]), "synth:harp")
        var all: [String: String] = [:]
        for (i, id) in Sounds.pool.enumerated() { all["p\(i)"] = id }
        XCTAssertEqual(Sounds.nextUnused(all), "synth:cloud")
        var more = all
        more["x"] = "synth:cloud"
        more["y"] = "synth:harp"
        XCTAssertEqual(Sounds.nextUnused(more), "synth:hoot")
        XCTAssertEqual(Sounds.nextUnused(["a": "mac:Glass.aiff"]), "synth:cloud")
    }

    func testAssignProjectsGivesEachNewProjectOneSoundEvenUnderSessionOverride() {
        let rows = [row("shop", "a"), row("SHOP", "b"), row("site", "c"), row(nil, "d")]
        let config = SoundConfig(projectSounds: ["old": "synth:cloud"], sessionSounds: ["a": "synth:lullaby"])
        let out = Sounds.assignProjects(config, rows: rows)
        XCTAssertEqual(out, ["old": "synth:cloud", "shop": "synth:harp", "site": "synth:hoot"])
        XCTAssertNil(Sounds.assignProjects(SoundConfig(projectSounds: out ?? [:]), rows: rows))
    }

    func testCatalogListsBuiltInsThenCustomAndLeavesMacOSAlertsOut() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir.appendingPathComponent("custom"), "ping.ogg", "Song.MP3", "notes.txt")
        let cat = Sounds.buildCatalog(customDir: dir.appendingPathComponent("custom"))
        let custom = cat.dropFirst(Sounds.builtIn.count).map { [$0.id, $0.label, $0.group] }
        XCTAssertEqual(custom, [["custom:ping.ogg", "ping", "Custom"], ["custom:Song.MP3", "Song", "Custom"]])
        XCTAssertEqual(cat.count, 9)
        XCTAssertFalse(cat.contains { $0.id.hasPrefix("mac:") })
        XCTAssertEqual(Sounds.soundLabel(cat, id: "synth:lullaby"), "Lullaby")
        XCTAssertEqual(Sounds.soundLabel(cat, id: "mac:Glass.aiff"), "No sound")
        XCTAssertEqual(Sounds.soundLabel(cat, id: "synth:pebble"), "No sound")
        let groups = Sounds.pickerGroups(cat)
        XCTAssertEqual(groups.map { [$0.name, String($0.sounds.count)] }, [["Built-in", "7"], ["Custom", "2"]])
        XCTAssertEqual(Sounds.buildCatalog().count, 7)
    }

    func testAddCustomSoundCopiesRenamesOnClashAndRefusesOtherTypes() throws {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir, "beep.wav", "doc.txt")
        let custom = dir.appendingPathComponent("custom")
        let beep = dir.appendingPathComponent("beep.wav")
        XCTAssertEqual(try Sounds.addCustomSound(src: beep, customDir: custom), "custom:beep.wav")
        XCTAssertEqual(try Sounds.addCustomSound(src: beep, customDir: custom), "custom:beep (2).wav")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: custom.path).sorted(),
                       ["beep (2).wav", "beep.wav"])
        XCTAssertThrowsError(try Sounds.addCustomSound(src: dir.appendingPathComponent("doc.txt"), customDir: custom)) {
            XCTAssertTrue(String(describing: $0).hasPrefix("Not a .wav"))
        }
        try touch(dir, "Ding.aiff")
        let convert: (URL, URL) throws -> Void = { _, dest in try "wav".write(to: dest, atomically: true, encoding: .utf8) }
        XCTAssertEqual(try Sounds.addCustomSound(src: dir.appendingPathComponent("Ding.aiff"), customDir: custom,
                                                 convert: convert), "custom:Ding.wav")
    }

    func testSetCappedMovesKeyToEndDeletesOnNilAndKeepsNewest() {
        var m = Sounds.setCapped(OrderedStringMap(), key: "a", value: "1", max: 3)
        m = Sounds.setCapped(m, key: "b", value: "2", max: 3)
        m = Sounds.setCapped(m, key: "a", value: "3", max: 3)
        XCTAssertEqual(m.entries.map { $0.key }, ["b", "a"])
        m = Sounds.setCapped(m, key: "c", value: "4", max: 3)
        m = Sounds.setCapped(m, key: "d", value: "5", max: 3)
        XCTAssertEqual(m, OrderedStringMap([("a", "3"), ("c", "4"), ("d", "5")]))
        XCTAssertEqual(Sounds.setCapped(m, key: "c", value: nil, max: 3), OrderedStringMap([("a", "3"), ("d", "5")]))
        XCTAssertEqual(Sounds.setCapped(OrderedStringMap(), key: "x", value: "yes"), OrderedStringMap([("x", "yes")]))
    }

    func testNeedsPlaysTwiceDoneAndErrorOnce() {
        XCTAssertEqual(Sounds.playPattern(kind: "needs").repeats, 2)
        XCTAssertEqual(Sounds.playPattern(kind: "done").repeats, 1)
        XCTAssertEqual(Sounds.playPattern(kind: "error").repeats, 1)
    }
}
