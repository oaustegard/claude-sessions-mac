import Foundation

/// The things on a live row the keyboard can reach, in the order they sit on the row:
/// the tool buttons on the title line, then the sound chip on the state line.
public enum NavOption: String, CaseIterable, Equatable {
    case copy, folder, agents, expand, more, mute, sound, play
}

public struct NavItem: Equatable {
    public var key: String
    public var isHistory: Bool
    public var options: [NavOption]
}

/// What is selected: nothing, a whole row (Enter goes to that session), or one option on a live row.
public struct NavState: Equatable {
    public var key: String?
    public var option: NavOption?
    public init(key: String? = nil, option: NavOption? = nil) {
        self.key = key
        self.option = option
    }
}

public enum NavDirection { case up, down, left, right }

public enum PopupNav {
    /// Live rows first, then history, as the popup lists them. History entries have no options.
    public static func items(_ m: PopupModel) -> [NavItem] {
        let live = m.rows.map { r -> NavItem in
            var o: [NavOption] = []
            if !r.resume.isEmpty { o.append(.copy) }
            if !r.cwd.isEmpty { o.append(.folder) }
            if r.agents != nil { o.append(.agents) }
            if !r.dimmed && !r.background { o.append(.expand) }
            o.append(.more)
            if !r.dimmed {
                if r.hasSession { o.append(.mute) }
                o.append(.sound)
                o.append(.play)
            }
            return NavItem(key: r.key, isHistory: false, options: o)
        }
        let past = m.history.map { NavItem(key: $0.key, isHistory: true, options: []) }
        return live + past
    }

    /// Up and down move between rows (landing on the row itself); right steps into the row's
    /// options and left steps back out. A selection no longer in `items` counts as none.
    public static func move(_ s: NavState, _ d: NavDirection, in items: [NavItem]) -> NavState {
        guard !items.isEmpty else { return NavState() }
        let at = s.key.flatMap { k in items.firstIndex { $0.key == k } }
        switch d {
        case .down:
            guard let i = at else { return NavState(key: items[0].key) }
            return NavState(key: items[min(i + 1, items.count - 1)].key)
        case .up:
            guard let i = at else { return NavState(key: items[items.count - 1].key) }
            return NavState(key: items[max(i - 1, 0)].key)
        case .right:
            guard let i = at else { return NavState(key: items[0].key) }
            let opts = items[i].options
            guard !opts.isEmpty else { return s }
            guard let cur = s.option, let j = opts.firstIndex(of: cur) else { return NavState(key: s.key, option: opts[0]) }
            return NavState(key: s.key, option: opts[min(j + 1, opts.count - 1)])
        case .left:
            guard let i = at else { return NavState() }
            let opts = items[i].options
            guard let cur = s.option, let j = opts.firstIndex(of: cur) else { return NavState(key: s.key) }
            return j == 0 ? NavState(key: s.key) : NavState(key: s.key, option: opts[j - 1])
        }
    }
}

/// A global shortcut written as `ctrl+opt+s`: modifiers joined by `+`, then one letter, digit or `space`.
public struct HotKeySpec: Equatable {
    public var keyCode: UInt32
    public var control = false, option = false, command = false, shift = false

    // ANSI virtual key codes (Carbon's kVK_ANSI_*).
    private static let codes: [Character: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
        "n": 45, "m": 46,
    ]
    public static let space: UInt32 = 49

    public static func parse(_ text: String) -> HotKeySpec? {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let last = parts.last else { return nil }
        var spec = HotKeySpec(keyCode: 0)
        for m in parts.dropLast() {
            switch m {
            case "ctrl", "control": spec.control = true
            case "opt", "option", "alt": spec.option = true
            case "cmd", "command": spec.command = true
            case "shift": spec.shift = true
            default: return nil
            }
        }
        if last == "space" { spec.keyCode = space }
        else if last.count == 1, let c = last.first, let code = codes[c] { spec.keyCode = code }
        else { return nil }
        // A bare shift, or no modifier at all, would swallow ordinary typing system-wide.
        guard spec.control || spec.option || spec.command else { return nil }
        return spec
    }

    /// Carbon modifier bits (cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000).
    public var carbonModifiers: UInt32 {
        (command ? 0x100 : 0) | (shift ? 0x200 : 0) | (option ? 0x800 : 0) | (control ? 0x1000 : 0)
    }
}
