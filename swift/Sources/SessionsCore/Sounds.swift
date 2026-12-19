import Foundation

/// Sound catalog and per-session assignment, ported from sounds.js.
/// Everything here is pure except `buildCatalog`, `addCustomSound` and the
/// AIFF conversion, which read and copy files. Audio synthesis is not here.
///
/// A sound id names its source: `synth:<name>` (made in the player window) and
/// `custom:<file>` (sounds added from the popup, kept in the data folder).

public struct SoundEntry: Equatable {
    public let id: String
    public let label: String
    public let group: String
    /// Set for custom sounds only; built-ins are synthesized.
    public let file: URL?

    public init(id: String, label: String, group: String, file: URL? = nil) {
        self.id = id
        self.label = label
        self.group = group
        self.file = file
    }
}

public struct SoundPickerSound: Equatable {
    public let id: String
    public let label: String
}

public struct SoundPickerGroup: Equatable {
    public let name: String
    public let sounds: [SoundPickerSound]
}

/// Where a resolved sound came from.
public enum SoundSource: String, Equatable {
    case session, project, `default`
}

/// The project-to-sound assignment a resolve asks the caller to save.
public struct SoundAssignment: Equatable {
    public let project: String
    public let id: String
}

public struct SoundChoice: Equatable {
    public let id: String
    public let from: SoundSource
    public let assign: SoundAssignment?

    public init(id: String, from: SoundSource, assign: SoundAssignment? = nil) {
        self.id = id
        self.from = from
        self.assign = assign
    }
}

/// The per-session and per-project maps from config.json.
public struct SoundConfig: Equatable {
    public var projectSounds: [String: String]
    public var sessionSounds: [String: String]

    public init(projectSounds: [String: String] = [:], sessionSounds: [String: String] = [:]) {
        self.projectSounds = projectSounds
        self.sessionSounds = sessionSounds
    }
}

/// The only fields of a session row that sound choice reads.
public struct SoundRowInfo: Equatable {
    public let sessionId: String?
    public let project: String?

    public init(sessionId: String?, project: String?) {
        self.sessionId = sessionId
        self.project = project
    }
}

public struct PlayPattern: Equatable {
    public let repeats: Int
    public let gap: Double
}

public enum SoundsError: Error, Equatable, CustomStringConvertible {
    /// The file is not one of the accepted extensions.
    case unsupportedType(String)
    /// afconvert failed on an AIFF file.
    case conversionFailed(String)

    public var description: String {
        switch self {
        case .unsupportedType(let name):
            return "Not a .wav, .mp3, .ogg, .m4a or .aiff file: \(name)"
        case .conversionFailed(let name):
            return "Could not convert \(name) to WAV"
        }
    }
}

public enum Sounds {
    public static let builtIn: [SoundEntry] = [
        ("synth:cloud", "Cloud"),
        ("synth:harp", "Harp"),
        ("synth:hoot", "Hoot"),
        ("synth:cello", "Cello"),
        ("synth:thrum", "Thrum"),
        ("synth:breeze", "Breeze"),
        ("synth:lullaby", "Lullaby"),
    ].map { SoundEntry(id: $0.0, label: $0.1, group: "Built-in") }

    /// New projects take their sound from here, in this order.
    public static let pool: [String] = builtIn.map { $0.id }
    public static let groups = ["Built-in", "Custom"]
    public static let customExtensions: Set<String> = [".wav", ".mp3", ".ogg", ".m4a", ".aiff", ".aif"]
    /// Per-session maps keep the newest entries.
    public static let mapMax = 300

    /// Converts an AIFF file to 16-bit WAV with afconvert, which ships with macOS.
    public static func toWav(src: URL, dest: URL) throws {
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = ["-f", "WAVE", "-d", "LEI16", src.path, dest.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw SoundsError.conversionFailed(src.lastPathComponent)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SoundsError.conversionFailed(src.lastPathComponent) }
    }

    /// Every built-in and custom sound, grouped as `groups` lists them.
    public static func buildCatalog(customDir: URL? = nil) -> [SoundEntry] {
        var out = builtIn
        if let dir = customDir {
            for name in listDir(dir, keep: { customExtensions.contains(extensionOf($0)) }) {
                out.append(SoundEntry(id: "custom:\(name)", label: stem(name), group: "Custom",
                                      file: dir.appendingPathComponent(name)))
            }
        }
        return out
    }

    public static func findSound(_ catalog: [SoundEntry], id: String?) -> SoundEntry? {
        guard let id = id, !id.isEmpty else { return nil }
        return catalog.first { $0.id == id }
    }

    public static func soundLabel(_ catalog: [SoundEntry], id: String?) -> String {
        findSound(catalog, id: id)?.label ?? "No sound"
    }

    /// Sounds by group, without file paths, for the popup's picker.
    public static func pickerGroups(_ catalog: [SoundEntry]) -> [SoundPickerGroup] {
        groups.map { name in
            SoundPickerGroup(name: name, sounds: catalog.filter { $0.group == name }
                .map { SoundPickerSound(id: $0.id, label: $0.label) })
        }
        .filter { !$0.sounds.isEmpty }
    }

    /// Sounds stick to the project, so every session of one repo sounds alike.
    public static func projectKey(_ row: SoundRowInfo) -> String {
        (row.project ?? "").lowercased()
    }

    /// The pool sound fewest projects use, earliest in the pool on a tie.
    public static func nextUnused(_ projectSounds: [String: String], pool: [String] = Sounds.pool) -> String {
        var uses: [String: Int] = [:]
        for id in pool { uses[id] = 0 }
        for id in projectSounds.values where uses[id] != nil { uses[id, default: 0] += 1 }
        var best = pool[0]
        for id in pool where uses[id, default: 0] < uses[best, default: 0] { best = id }
        return best
    }

    /// The sound a row plays. A per-session choice wins, then the project's. A
    /// project with no sound, or one whose file is gone, gets the next unused
    /// one; `assign` tells the caller to save it. A row whose project is not
    /// known yet borrows that sound without keeping it.
    public static func resolveSound(_ config: SoundConfig, row: SoundRowInfo,
                                    catalog: [SoundEntry] = builtIn) -> SoundChoice {
        func has(_ id: String?) -> Bool { findSound(catalog, id: id) != nil }

        if let sid = row.sessionId, let own = config.sessionSounds[sid], has(own) {
            return SoundChoice(id: own, from: .session)
        }
        let key = projectKey(row)
        if !key.isEmpty, let kept = config.projectSounds[key], has(kept) {
            return SoundChoice(id: kept, from: .project)
        }
        var others = config.projectSounds
        others[key] = nil
        let id = nextUnused(others)
        if key.isEmpty { return SoundChoice(id: id, from: .default) }
        return SoundChoice(id: id, from: .project, assign: SoundAssignment(project: key, id: id))
    }

    /// projectSounds with a sound for every row's project, or nil when nothing
    /// changed. A session's own choice does not stop its project getting one.
    public static func assignProjects(_ config: SoundConfig, rows: [SoundRowInfo],
                                      catalog: [SoundEntry] = builtIn) -> [String: String]? {
        var projectSounds: [String: String]? = nil
        for row in rows {
            // Session overrides are left out on purpose: the project still gets its sound.
            let current = SoundConfig(projectSounds: projectSounds ?? config.projectSounds)
            let r = resolveSound(current, row: row, catalog: catalog)
            guard let assign = r.assign else { continue }
            var next = projectSounds ?? config.projectSounds
            next[assign.project] = assign.id
            projectSounds = next
        }
        return projectSounds
    }

    /// How an alert plays: done once, needs you twice so you can tell them apart.
    public static func playPattern(kind: String) -> PlayPattern {
        PlayPattern(repeats: kind == "needs" ? 2 : 1, gap: 0.18)
    }

    /// Sets (or with nil, deletes) one key and moves it to the end, keeping the
    /// newest `max` keys. An empty value counts as nil.
    public static func setCapped(_ map: OrderedStringMap<String>, key: String, value: String?,
                                 max: Int = mapMax) -> OrderedStringMap<String> {
        var out = map
        out.remove(key)
        if let v = value, !v.isEmpty { out.set(key, v) }
        out.keepNewest(max)
        return out
    }

    /// Copies a sound file into customDir and returns its id; a clash gets " (2)".
    /// An AIFF file is stored as WAV.
    public static func addCustomSound(src: URL, customDir: URL,
                                      convert: (URL, URL) throws -> Void = toWav) throws -> String {
        var ext = extensionOf(src.lastPathComponent)
        guard customExtensions.contains(ext) else {
            throw SoundsError.unsupportedType(src.lastPathComponent)
        }
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let aiff = ext == ".aiff" || ext == ".aif"
        if aiff { ext = ".wav" }
        let base = stem(src.lastPathComponent)
        let fm = FileManager.default
        var name = "\(base)\(ext)"
        var i = 2
        while fm.fileExists(atPath: customDir.appendingPathComponent(name).path) {
            name = "\(base) (\(i))\(ext)"
            i += 1
        }
        let dest = customDir.appendingPathComponent(name)
        if aiff {
            try convert(src, dest)
        } else {
            try fm.copyItem(at: src, to: dest)
        }
        return "custom:\(name)"
    }

    // MARK: helpers

    /// Lower-cased extension with its dot, or "" when there is none.
    static func extensionOf(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "" : "." + ext.lowercased()
    }

    static func stem(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    static func listDir(_ dir: URL, keep: (String) -> Bool) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter(keep).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
}

/// A string-keyed map that remembers insertion order, like a JS object.
public struct OrderedStringMap<Value: Equatable>: Equatable {
    public struct Entry: Equatable {
        public let key: String
        public let value: Value
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public init(_ pairs: [(String, Value)]) {
        for (k, v) in pairs { set(k, v) }
    }

    public subscript(key: String) -> Value? {
        entries.first { $0.key == key }?.value
    }

    /// Replaces the value in place, or appends a new key at the end.
    public mutating func set(_ key: String, _ value: Value) {
        if let i = entries.firstIndex(where: { $0.key == key }) {
            entries[i] = Entry(key: key, value: value)
        } else {
            entries.append(Entry(key: key, value: value))
        }
    }

    public mutating func remove(_ key: String) {
        entries.removeAll { $0.key == key }
    }

    /// Drops the oldest entries until at most `max` remain.
    public mutating func keepNewest(_ max: Int) {
        let extra = entries.count - max
        if extra > 0 { entries.removeFirst(extra) }
    }
}
