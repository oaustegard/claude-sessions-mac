import SwiftUI
import Combine
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import SessionsCore

// The popup window, ported from renderer/popup.js, popup.html and popup.css.
// The app owns the window and the data: it sets `PopupStore.model`, implements
// `PopupActions`, and reports results back through the store's methods.

/// What the popup asks the app to do. One method per click.
protocol PopupActions: AnyObject {
    /// Brings the session's window forward. Report the result with `PopupStore.activated`.
    func activateRow(_ key: String)
    func mute(_ key: String)
    /// Copies the row's resume command.
    func copyResume(_ key: String)
    /// Reopen an ended session: Claude Desktop's own page for it, else its terminal resumed.
    func openHistory(_ key: String)
    func openFolder(_ key: String)
    func rowMenu(_ key: String)
    func dndMenu()
    func setAlias(_ key: String, _ text: String)
    /// `id` nil with scope "clear" removes the session's own sound. Scope is "session" or "project".
    func setSound(_ key: String, _ id: String?, _ scope: String)
    /// Plays a sound. Report the result with `PopupStore.previewResult`.
    func preview(_ id: String)
    func setVolume(_ pct: Int)
    func setShowAll(_ on: Bool)
    func setOpenAtLogin(_ on: Bool)
    /// Lets the user pick a sound file. The app adds it and then calls `setSound` for `key` and `scope`.
    func addSound(for key: String, scope: String)
    func installHooks()
    func openDataFolder()
    func close()
}

/// Holds what the popup draws. The app writes `model` and the results of actions.
final class PopupStore: ObservableObject {
    @Published var model: PopupModel
    weak var actions: PopupActions?

    /// Notices that replace a row's state line for a moment, by row key.
    @Published private(set) var rowNotices: [String: String] = [:]
    /// A notice above the sound list for a moment.
    @Published private(set) var pickerNotice: String?
    /// The row whose name is being edited (More > Rename). Set it from the app; the view clears it.
    @Published var renameKey: String?
    /// Goes up each time the popup is reset: the view returns to the list.
    @Published private(set) var resetCount = 0

    /// The search box and the keyboard selection live here so the key handler can see them.
    @Published var query = ""
    @Published var searching = false
    @Published var nav = NavState()
    @Published var screenIsList = true
    @Published private(set) var searchFocusCount = 0
    /// Enter on a selected option: the row with that key carries it out.
    let optionPerformed = PassthroughSubject<(String, NavOption), Never>()

    /// The size the user dragged the popup to; kept between launches. A nil height fits the content.
    @Published var cardWidth = CGFloat(UserDefaults.standard.object(forKey: "cardWidth") as? Double ?? Double(popupCardWidth))
    @Published var listHeight = (UserDefaults.standard.object(forKey: "listHeight") as? Double).map { CGFloat($0) }
    /// The list's height on screen, where a drag starts from.
    var shownListHeight: CGFloat = 0
    /// The window resizes itself to the content when this is called.
    var onResize: (() -> Void)?

    func resize(width: CGFloat, height: CGFloat?) {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        cardWidth = min(max(width, 320), screen.width - 2 * popupFramePadding - 16)
        listHeight = height.map { min(max($0, 240), screen.height - 2 * popupFramePadding - 16) }
        onResize?()
    }

    func saveSize() {
        UserDefaults.standard.set(Double(cardWidth), forKey: "cardWidth")
        if let listHeight { UserDefaults.standard.set(Double(listHeight), forKey: "listHeight") }
        else { UserDefaults.standard.removeObject(forKey: "listHeight") }
    }

    enum Key { case up, down, left, right, enter, find, slash }

    func focusSearch() {
        searching = true
        searchFocusCount += 1
    }

    func closeSearch() {
        searching = false
        query = ""
    }

    /// Returns true when the key was used. `typing` is true while a text field has the keyboard,
    /// when left and right belong to the cursor and "/" is an ordinary character.
    func handleKey(_ key: Key, typing: Bool) -> Bool {
        guard screenIsList, renameKey == nil else { return false }
        let items = PopupNav.items(model.filtered(by: query))
        switch key {
        case .find:
            focusSearch()
            return true
        case .slash:
            if typing { return false }
            focusSearch()
            return true
        case .up, .down:
            nav = PopupNav.move(nav, key == .up ? .up : .down, in: items)
            return true
        case .left, .right:
            if typing { return false }
            nav = PopupNav.move(nav, key == .left ? .left : .right, in: items)
            return true
        case .enter:
            if nav.key == nil || !items.contains(where: { $0.key == nav.key }) {
                // Typed a search and pressed Enter: go to the first match.
                guard !PopupSearch.terms(query).isEmpty, let first = items.first else { return false }
                nav = NavState(key: first.key)
            }
            guard let item = items.first(where: { $0.key == nav.key }) else { return false }
            if let option = nav.option {
                optionPerformed.send((item.key, option))
            } else if item.isHistory {
                actions?.openHistory(item.key)
            } else if let row = model.rows.first(where: { $0.key == item.key }), !row.dimmed {
                actions?.activateRow(item.key)
            }
            return true
        }
    }

    /// Set just before a preview: the row key when the row's play button plays, nil for the picker.
    private(set) var previewRowKey: String?
    private var tokens: [String: Int] = [:]
    private var tokenSeq = 0

    private static let noticeSeconds = 2.6

    init(model: PopupModel) {
        self.model = model
    }

    /// Plays a sound through the app. `rowKey` nil means the picker shows the result.
    func play(_ id: String, forRow rowKey: String?) {
        previewRowKey = rowKey
        actions?.preview(id)
    }

    /// Shows the notice of a `PopupActions.activateRow` that did not bring its window forward.
    func activated(_ key: String, notice: String?) {
        guard let notice else { return }
        flashRow(key, notice)
    }

    /// Shows the notice of the last `PopupActions.preview`, on the row or the picker it came from.
    func previewResult(_ notice: String?) {
        guard let notice else { return }
        if let key = previewRowKey { flashRow(key, notice) } else { flashPicker(notice) }
    }

    func flashRow(_ key: String, _ text: String) {
        rowNotices[key] = text
        let token = nextToken(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.noticeSeconds) { [weak self] in
            guard let self, self.tokens[key] == token else { return }
            self.rowNotices[key] = nil
        }
    }

    func flashPicker(_ text: String) {
        pickerNotice = text
        let token = nextToken("")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.noticeSeconds) { [weak self] in
            guard let self, self.tokens[""] == token else { return }
            self.pickerNotice = nil
        }
    }

    /// Clears notices and rename, and returns the popup to its list, as the renderer's onReset does.
    func reset() {
        rowNotices = [:]
        pickerNotice = nil
        renameKey = nil
        tokens = [:]
        resetCount += 1
    }

    private func nextToken(_ key: String) -> Int {
        tokenSeq += 1
        tokens[key] = tokenSeq
        return tokenSeq
    }
}

/// The three screens of the popup.
enum PopupScreen: Equatable {
    case list
    case picker(String)
    case settings
}

/// The width of the card, as popup.js's WIDTH. The window adds `framePadding` around it.
let popupCardWidth: CGFloat = 480
let popupFramePadding: CGFloat = 14
private let rowsMaxHeight: CGFloat = 412
private let historyMaxHeight: CGFloat = 260
private let soundsMaxHeight: CGFloat = 360
private let copiedSeconds = 1.2

/// "where · name", as the popup's title and tooltips show it.
func popupFullName(_ place: String, _ name: String) -> String {
    name.isEmpty ? place : "\(place) · \(name)"
}

struct PopupView: View {
    @ObservedObject var store: PopupStore
    @State private var screen: PopupScreen = .list
    @State private var pickerScope = "session"
    @State private var chosenSound: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var searching: Bool { store.searching }
    private var query: String { store.query }

    var body: some View {
        let p = Palette(scheme)
        Group {
            switch screen {
            case .list: listView
            case .picker(let key): pickerScreen(key)
            case .settings: settingsView
            }
        }
        .frame(width: store.cardWidth)
        .background(p.bg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.line, lineWidth: 1))
        .padding(popupFramePadding)
        .foregroundStyle(p.fg)
        .font(.system(size: 12))
        .onReceive(store.$resetCount) { _ in screen = .list; closeSearch(); store.nav = NavState() }
        .onChange(of: screen) { store.screenIsList = ($0 == .list) }
        .onChange(of: store.query) { _ in store.nav = NavState() }
        .onChange(of: store.searchFocusCount) { _ in searchFocused = true }
        .onExitCommand {
            if screen != .list { screen = .list } else if searching { closeSearch() } else { store.actions?.close() }
        }
    }

    // MARK: - List

    private var listView: some View {
        let m = store.model.filtered(by: query)
        let anyRows = !store.model.rows.isEmpty
        return VStack(spacing: 0) {
            header
            if searching { searchBar }
            if !m.hooksInstalled { hooksBanner }
            if !anyRows {
                emptyState
            } else if m.rows.isEmpty {
                noMatches("No sessions match")
            } else {
                CappedScroll(maxHeight: rowsMaxHeight, fills: store.listHeight != nil, scrollTo: store.nav.key) {
                    VStack(spacing: 0) {
                        ForEach(m.rows, id: \.key) { row in
                            RowView(row: row, store: store) { openPicker($0) }
                        }
                    }
                    .padding(4)
                }
            }
            historySection(m.history)
        }
        .frame(height: store.listHeight, alignment: .top)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { store.shownListHeight = g.size.height }
                .onChange(of: g.size.height) { store.shownListHeight = $0 }
        })
        .overlay(alignment: .bottomLeading) { ResizeGrip(store: store) }
    }

    private var header: some View {
        let p = Palette(scheme)
        let m = store.model
        let h = m.header
        let anyLive = m.rows.contains { !$0.dimmed }
        let counts = h.counts.isEmpty ? (m.rows.isEmpty ? "" : "Nothing waiting on you") : h.counts
        return HStack(spacing: 8) {
            StateDot(state: anyLive ? (h.top ?? .idle) : .ended)
            VStack(alignment: .leading, spacing: 0) {
                Text(h.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(counts)
                    .foregroundStyle(p.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Button {
                    store.actions?.dndMenu()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: h.dnd.on ? "bell.slash.fill" : "bell")
                            .font(.system(size: 13))
                        if h.dnd.on {
                            Text("until \(h.dnd.until)").font(.system(size: 11))
                        }
                    }
                    .foregroundStyle(h.dnd.on ? p.needsText : p.muted)
                    .padding(.horizontal, 5)
                    .frame(height: 26)
                }
                .buttonStyle(.plain)
                .help(h.dnd.on ? "Do not disturb until \(h.dnd.until)" : "Do not disturb")
                HoverIconButton(symbol: "magnifyingglass", help: "Search sessions", size: 26, emphasized: searching) {
                    if searching { closeSearch() } else { store.focusSearch() }
                }
                HoverIconButton(symbol: "gearshape", help: "Settings", size: 26, emphasized: true) {
                    screen = .settings
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private var searchBar: some View {
        let p = Palette(scheme)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
            TextField("Search sessions and history", text: $store.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(p.muted) }
                    .buttonStyle(.plain)
                    .help("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
        .onAppear { searchFocused = true }
    }

    private func noMatches(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Palette(scheme).muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
    }

    private func closeSearch() {
        store.closeSearch()
        searchFocused = false
    }

    private var hooksBanner: some View {
        let p = Palette(scheme)
        return HStack(spacing: 8) {
            Text("Hooks are not installed, so there are no needs-you or done alerts.")
                .frame(maxWidth: .infinity, alignment: .leading)
            TextLink(title: "Install") { store.actions?.installHooks() }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(p.banner)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private var emptyState: some View {
        VStack(spacing: 3) {
            Text("No Claude Code sessions")
                .font(.system(size: 12, weight: .semibold))
            Text("Start `claude` in a terminal, or a session in Claude Desktop's Code tab, and it shows up here.")
                .foregroundStyle(Palette(scheme).muted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
    }

    private func historySection(_ list: [HistoryModel]) -> some View {
        let p = Palette(scheme)
        return VStack(alignment: .leading, spacing: 0) {
            Text("HISTORY")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.44)
                .foregroundStyle(p.faint)
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            if list.isEmpty {
                Text(searching && !query.isEmpty ? "No history matches" : "Sessions that end show up here, newest first.")
                    .font(.system(size: 12))
                    .foregroundStyle(p.faint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            } else {
                CappedScroll(maxHeight: historyMaxHeight, fills: store.listHeight != nil, scrollTo: store.nav.key) {
                    VStack(spacing: 0) {
                        ForEach(list, id: \.key) { item in
                            HistoryItemView(item: item, store: store)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .padding(.horizontal, 4)
        .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1).padding(.horizontal, 4) }
    }

    // MARK: - Sound picker

    /// Opens the picker for a row, with the scope popup.js's openPicker picks.
    private func openPicker(_ row: RowModel) {
        if row.sound.from == .session || row.project.isEmpty {
            pickerScope = row.hasSession ? "session" : "project"
        } else {
            pickerScope = "project"
        }
        chosenSound = nil
        screen = .picker(row.key)
    }

    private func pickerScreen(_ key: String) -> some View {
        Group {
            if let row = store.model.rows.first(where: { $0.key == key }) {
                pickerContent(row)
            } else {
                Color.clear.frame(height: 1).onAppear { screen = .list }
            }
        }
    }

    /// The scope the picker uses: the chosen one, unless this row cannot take it.
    private func effectiveScope(_ row: RowModel) -> String {
        if pickerScope == "session" && !row.hasSession { return "project" }
        if pickerScope == "project" && row.project.isEmpty { return "session" }
        return pickerScope
    }

    private func pickerContent(_ row: RowModel) -> some View {
        let p = Palette(scheme)
        let scope = effectiveScope(row)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HoverIconButton(symbol: "chevron.left", help: "Back", size: 26, emphasized: true) { screen = .list }
                VStack(alignment: .leading, spacing: 0) {
                    Text("Sound").font(.system(size: 13, weight: .semibold))
                    Text(popupFullName(row.where, row.name))
                        .foregroundStyle(p.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                TextLink(title: "Add sound…") { store.actions?.addSound(for: row.key, scope: scope) }
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 9)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

            HStack(spacing: 2) {
                scopeButton("This session", "session", scope: scope, enabled: row.hasSession)
                scopeButton(row.project.isEmpty ? "Project" : "All \(row.project) sessions",
                            "project", scope: scope, enabled: !row.project.isEmpty)
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(p.chip))
            .padding(.horizontal, 10)
            .padding(.top, 8)

            if row.sound.from == .session && !row.project.isEmpty {
                HStack(spacing: 2) {
                    Text("This session has its own sound.")
                    TextLink(title: "Use project sound") { store.actions?.setSound(row.key, nil, "clear") }
                }
                .font(.system(size: 11))
                .foregroundStyle(p.muted)
                .padding(.horizontal, 14)
                .padding(.top, 6)
            }
            if let notice = store.pickerNotice {
                Text(notice)
                    .font(.system(size: 11))
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
            }

            CappedScroll(maxHeight: soundsMaxHeight) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(store.model.groups.enumerated()), id: \.offset) { _, group in
                        Text(group.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(p.faint)
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                            .padding(.bottom, 3)
                        ForEach(group.sounds, id: \.id) { sound in
                            SoundRowView(
                                sound: sound,
                                current: (chosenSound ?? row.sound.id) == sound.id,
                                scopeIsProject: scope == "project",
                                project: row.project
                            ) {
                                // Picking also plays the sound, so you can click down the list and listen.
                                store.actions?.setSound(row.key, sound.id, scope)
                                chosenSound = sound.id
                                store.play(sound.id, forRow: nil)
                            } onPlay: {
                                store.play(sound.id, forRow: nil)
                            }
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }
        }
    }

    private func scopeButton(_ title: String, _ value: String, scope: String, enabled: Bool) -> some View {
        let p = Palette(scheme)
        let selected = scope == value
        return Button {
            pickerScope = value
        } label: {
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .foregroundStyle(selected ? p.fg : p.muted)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(selected ? p.bg : .clear)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? p.line : .clear))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    // MARK: - Settings

    private var settingsView: some View {
        SettingsView(store: store) { screen = .list }
    }
}

/// Set by the preview helper: ImageRenderer draws no ScrollView content, so the preview clips instead.
private struct StaticPopupLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var staticPopupLayout: Bool {
        get { self[StaticPopupLayoutKey.self] }
        set { self[StaticPopupLayoutKey.self] = newValue }
    }
}

/// A scroll view as tall as its content, up to `maxHeight`, after which it scrolls.
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    /// The popup has a set height: take what is left of it instead of stopping at `maxHeight`.
    var fills = false
    var scrollTo: String? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.staticPopupLayout) private var isStatic
    @State private var contentHeight: CGFloat = 0

    private var fitted: CGFloat { contentHeight > 0 ? min(contentHeight, maxHeight) : maxHeight }

    var body: some View {
        if isStatic {
            content().frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(maxHeight: maxHeight, alignment: .top).clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    content()
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ContentHeightKey.self, value: g.size.height)
                        })
                }
                .onChange(of: scrollTo) { key in
                    if let key { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(key) } }
                }
            }
            .frame(minHeight: fills ? 0 : fitted, maxHeight: fills ? contentHeight : fitted)
            .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The corner that drags the popup larger or smaller. Double-click goes back to the default size.
/// It reads the pointer's screen position, because the window moves under the gesture.
private struct ResizeGrip: View {
    let store: PopupStore
    @State private var start: (mouse: NSPoint, width: CGFloat, height: CGFloat)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(systemName: "arrow.up.right.and.arrow.down.left")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Palette(scheme).faint)
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
            .help("Drag to resize, double-click to reset")
            .onTapGesture(count: 2) {
                store.resize(width: popupCardWidth, height: nil)
                store.saveSize()
            }
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    guard let s = start else {
                        start = (mouse, store.cardWidth, store.shownListHeight)
                        return
                    }
                    store.resize(width: s.width + s.mouse.x - mouse.x, height: s.height + s.mouse.y - mouse.y)
                }
                .onEnded { _ in
                    start = nil
                    store.saveSize()
                })
    }
}

// MARK: - Row

/// One live session: the dot, the title with its tools, the state line with the sound chip,
/// and the subagent list when it is open.
struct RowView: View {
    let row: RowModel
    @ObservedObject var store: PopupStore
    let openPicker: (RowModel) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var copied = false
    @State private var copyToken = 0
    @State private var agentsOpen = false
    @State private var allAgents = false
    @State private var renameText = ""

    private var selected: Bool { store.nav.key == row.key }
    private func on(_ o: NavOption) -> Bool { selected && store.nav.option == o }

    var body: some View {
        let p = Palette(scheme)
        HStack(alignment: .top, spacing: 9) {
            StateDot(state: row.state)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                titleLine
                lineRow(p)
                if let a = row.agents, agentsOpen { agentList(a, p) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering || selected ? p.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(p.accent, lineWidth: 1.5).opacity(selected && store.nav.option == nil ? 1 : 0))
        .opacity(row.dimmed ? 0.55 : 1)
        .onHover { hovering = $0 }
        .onReceive(store.optionPerformed) { key, option in
            if key == row.key { perform(option) }
        }
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            if store.renameKey == row.key {
                renameField
            } else {
                HStack(spacing: 0) {
                    Text(row.where)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !row.name.isEmpty {
                        Text(" · \(row.name)")
                            .foregroundStyle(Palette(scheme).muted)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { activate() }
                .help(row.cwd.isEmpty ? popupFullName(row.where, row.name)
                      : "\(popupFullName(row.where, row.name))\n\(row.cwd)")
            }
            Spacer(minLength: 0)
            tools
        }
    }

    private var renameField: some View {
        TextField(row.where, text: $renameText)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, weight: .semibold))
            .onAppear {
                renameText = row.alias.isEmpty ? row.name : row.alias
            }
            .onSubmit { endRename(commit: true) }
            .onExitCommand { endRename(commit: false) }
    }

    private func endRename(commit: Bool) {
        let before = row.alias.isEmpty ? row.name : row.alias
        let text = String(renameText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        store.renameKey = nil
        if commit && text != before { store.actions?.setAlias(row.key, text) }
    }

    private var tools: some View {
        HStack(spacing: 1) {
            if !row.resume.isEmpty {
                HoverIconButton(symbol: copied ? "checkmark" : "doc.on.doc",
                                help: copied ? "Copied" : "Copy \(row.resume)",
                                weight: .medium,
                                color: copied ? Palette(scheme).doneText : nil,
                                reveal: true, revealed: copied || hovering || selected, ring: on(.copy)) {
                    copyResume()
                }
            }
            if !row.cwd.isEmpty {
                HoverIconButton(symbol: "folder", help: "Open its folder", ring: on(.folder)) {
                    store.actions?.openFolder(row.key)
                }
            }
            if let a = row.agents {
                agentsPill(a)
            }
            if !row.dimmed && !row.background {
                HoverIconButton(symbol: "arrow.up.left.and.arrow.down.right",
                                help: row.desktop ? "Open it in Claude" : "Show its terminal window",
                                emphasized: true, ring: on(.expand)) {
                    activate()
                }
            }
            HoverIconButton(symbol: "ellipsis", help: "More", weight: .bold, ring: on(.more)) {
                store.actions?.rowMenu(row.key)
            }
        }
    }

    private func agentsPill(_ a: AgentsModel) -> some View {
        let p = Palette(scheme)
        let tint: Color = a.needs ? p.needsText : (a.running > 0 ? p.working : p.faint)
        return Button {
            agentsOpen.toggle()
            if !agentsOpen { allAgents = false }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "list.bullet.indent").font(.system(size: 11))
                Text("\(a.running > 0 ? a.running : a.total)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(agentsOpen ? 90 : 0))
            }
            .foregroundStyle(tint)
            .padding(.leading, 4)
            .padding(.trailing, 3)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(agentsOpen ? p.chip : .clear))
        }
        .buttonStyle(.plain)
        .navRing(on(.agents))
        .help("\(a.title). Click to \(agentsOpen ? "hide" : "show") them")
    }

    /// The state line, or the notice that replaces it, with the sound chip beside it.
    private func lineRow(_ p: Palette) -> some View {
        let notice = store.rowNotices[row.key]
        let tip = [popupFullName(row.where, row.name), row.cwd].filter { !$0.isEmpty }.joined(separator: "\n")
        return HStack(spacing: 6) {
            Text(notice ?? row.line)
                .font(.system(size: 11.5))
                .foregroundStyle(lineColor(p, notice: notice != nil))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { activate() }
                .help(tip)
            if !row.dimmed {
                chip(p)
            }
        }
    }

    private func lineColor(_ p: Palette, notice: Bool) -> Color {
        if notice { return p.fg }
        switch row.state {
        case .needs: return p.needsText
        case .error: return p.errorText
        case .done: return p.doneText
        default: return p.muted
        }
    }

    private func chip(_ p: Palette) -> some View {
        HStack(spacing: 0) {
            if row.hasSession {
                Button {
                    store.actions?.mute(row.key)
                } label: {
                    Image(systemName: row.muted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 10))
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .navRing(on(.mute), radius: 10)
                .help(row.muted ? "Muted. Click to hear this session again" : "Mute this session")
            }
            Button {
                openPicker(row)
            } label: {
                Text(row.sound.label)
                    .strikethrough(row.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, row.hasSession ? 1 : 9)
                    .padding(.trailing, 4)
            }
            .buttonStyle(.plain)
            .navRing(on(.sound), radius: 10)
            .help("\(row.sound.label)\(row.muted ? ", muted" : ""). Click to change the sound")
            Button {
                store.play(row.sound.id, forRow: row.key)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 7))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.plain)
            .navRing(on(.play), radius: 10)
            .help("Play \(row.sound.label)")
        }
        .foregroundStyle(p.muted)
        .frame(height: 20)
        .background(Capsule().fill(p.chip))
        .frame(maxWidth: 128)
    }

    private func agentList(_ a: AgentsModel, _ p: Palette) -> some View {
        let items = allAgents ? a.items : Array(a.items.prefix(a.shown))
        let hidden = a.items.count - items.count
        let showToggle = hidden > 0 || (allAgents && a.items.count > a.shown)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(items, id: \.id) { item in
                AgentLineView(item: item)
            }
            if showToggle {
                Button(allAgents ? "Show fewer" : "+\(hidden) more") {
                    allAgents.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(p.accent)
                .padding(.horizontal, 4)
                .frame(height: 18)
            }
        }
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().fill(p.line).frame(width: 1) }
        .padding(.top, 5)
        .padding(.bottom, 1)
    }

    /// Enter on the selected option: what a click on it does.
    private func perform(_ option: NavOption) {
        switch option {
        case .copy: copyResume()
        case .folder: store.actions?.openFolder(row.key)
        case .agents:
            if row.agents != nil {
                agentsOpen.toggle()
                if !agentsOpen { allAgents = false }
            }
        case .expand: activate()
        case .more: store.actions?.rowMenu(row.key)
        case .mute: store.actions?.mute(row.key)
        case .sound: openPicker(row)
        case .play: store.play(row.sound.id, forRow: row.key)
        }
    }

    private func activate() {
        if row.dimmed { return }
        store.actions?.activateRow(row.key)
    }

    private func copyResume() {
        store.actions?.copyResume(row.key)
        copied = true
        copyToken += 1
        let token = copyToken
        DispatchQueue.main.asyncAfter(deadline: .now() + copiedSeconds) {
            if token == copyToken { copied = false }
        }
    }
}

/// One subagent run under a row.
struct AgentLineView: View {
    let item: AgentItem
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        let finished = ["done", "stopped", "failed"].contains(item.state)
        let timeColor: Color = item.state == "needs" ? p.needsText
            : (item.state == "failed" ? p.errorText : p.faint)
        HStack(spacing: 6) {
            StateDot(state: agentDotState(item.state), size: 7)
            Text(item.type)
                .font(.system(size: 11, weight: finished ? .medium : .semibold))
                .foregroundStyle(finished ? p.muted : p.fg)
                .lineLimit(1)
                .frame(maxWidth: 96, alignment: .leading)
            Text(item.text)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.time)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(timeColor)
                .padding(.trailing, 3)
        }
        .foregroundStyle(p.muted)
        .frame(height: 20)
        .padding(.leading, CGFloat(item.depth) * 12)
        .help(item.title)
    }
}

// MARK: - History

/// One past session. A resumable one copies its resume command when clicked.
struct HistoryItemView: View {
    let item: HistoryModel
    @ObservedObject var store: PopupStore
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    private var selected: Bool { store.nav.key == item.key }

    var body: some View {
        let p = Palette(scheme)
        let content = VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 0) {
                Text(item.where)
                    .font(.system(size: 12, weight: .semibold))
                    .underline(item.resumable && hovering)
                    .foregroundStyle(p.fg)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !item.name.isEmpty {
                    Text(" · \(item.name)")
                        .font(.system(size: 12))
                        .lineLimit(1)
                }
            }
            Text("\(item.when) · \(item.reason)")
                .font(.system(size: 11))
                .foregroundStyle(p.muted)
                .lineLimit(1)
        }
        .foregroundStyle(p.muted)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering || selected ? p.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(p.accent, lineWidth: 1.5).opacity(selected ? 1 : 0))
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if item.resumable {
                if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            }
        }
        .help(item.resumable ? "\(tooltip)\nClick to reopen this session" : tooltip)

        if item.resumable {
            Button(action: open) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }

    private var tooltip: String {
        popupFullName(item.where, item.name)
    }

    private func open() {
        store.actions?.openHistory(item.key)
    }
}

// MARK: - Sound row

/// One sound in the picker: play it, or pick it (which also plays it).
struct SoundRowView: View {
    let sound: PickerSound
    let current: Bool
    let scopeIsProject: Bool
    let project: String
    let onPick: () -> Void
    let onPlay: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let p = Palette(scheme)
        HStack(spacing: 6) {
            Button(action: onPlay) {
                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(p.muted)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(hovering ? p.press : .clear))
            }
            .buttonStyle(.plain)
            .help("Play \(sound.label)")

            Button(action: onPick) {
                Text(sound.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(scopeIsProject ? "Use \(sound.label) for all \(project) sessions"
                  : "Use \(sound.label) for this session")

            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(p.accent)
                .opacity(current ? 1 : 0)
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(current ? p.chip : (hovering ? p.hover : .clear)))
        .onHover { hovering = $0 }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var store: PopupStore
    let back: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var volume: Double = 80
    @State private var editingVolume = false

    var body: some View {
        let p = Palette(scheme)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HoverIconButton(symbol: "chevron.left", help: "Back", size: 26, emphasized: true, action: back)
                Text("Settings").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 9)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text("Volume")
                        .frame(width: 52, alignment: .leading)
                    Slider(value: $volume, in: 0...100, step: 5) { editing in
                        editingVolume = editing
                        if !editing { store.actions?.setVolume(Int(volume)) }
                    }
                    Text("\(Int(volume))%")
                        .foregroundStyle(p.muted)
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
                .frame(minHeight: 32)

                Toggle("Show SDK and background sessions", isOn: Binding(
                    get: { store.model.showAll },
                    set: { store.actions?.setShowAll($0) }))
                    .toggleStyle(.checkbox)
                    .frame(minHeight: 32)

                Toggle("Start at login", isOn: Binding(
                    get: { store.model.openAtLogin },
                    set: { store.actions?.setOpenAtLogin($0) }))
                    .toggleStyle(.checkbox)
                    .frame(minHeight: 32)

                TextLink(title: "Open data folder") { store.actions?.openDataFolder() }
                    .padding(.top, 2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { volume = Double(store.model.volume) }
        .onReceive(store.$model) { m in
            if !editingVolume { volume = Double(m.volume) }
        }
    }
}

// MARK: - Preview

/// Draws the popup for `model` in `colorScheme` and writes it to `url` as a PNG.
@MainActor
func renderPreviewPNG(model: PopupModel, colorScheme: ColorScheme, to url: URL) -> Bool {
    let view = PopupView(store: PopupStore(model: model))
        .environment(\.colorScheme, colorScheme)
        .environment(\.staticPopupLayout, true)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

/// The hidden `--render-popup <out.png>` flag: renders a fixture popup and returns true when it handled the flag.
/// Call it first thing in main, on the main thread: ImageRenderer needs the main actor.
func runPopupPreviewIfRequested() -> Bool {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--render-popup"), i + 1 < args.count else { return false }
    let out = URL(fileURLWithPath: args[i + 1])
    let scheme: ColorScheme = args.contains("--dark") ? .dark : .light
    let ok = MainActor.assumeIsolated {
        renderPreviewPNG(model: popupPreviewFixture(), colorScheme: scheme, to: out)
    }
    FileHandle.standardError.write(Data((ok ? "wrote \(out.path)\n" : "render failed\n").utf8))
    return true
}

/// Five sessions in five states and six history entries, two of them resumable, as PopupModelTests builds them.
func popupPreviewFixture() -> PopupModel {
    let now: Double = 1_800_000_000_000
    func row(_ pid: Int, _ state: String, _ extra: [String: Any]) throws -> Row {
        var dict: [String: Any] = [
            "pid": pid, "state": state, "since": now - 120_000, "lastActivity": now - Double(pid) * 1000,
            "entrypoint": "cli", "project": "shop", "cwd": "/work/shop",
        ]
        dict.merge(extra) { _, new in new }
        return try JSONDecoder().decode(Row.self, from: JSONSerialization.data(withJSONObject: dict))
    }
    let rows: [Row]
    let history: [HistoryEntry]
    do {
        rows = [
            try row(101, "needs", ["sessionId": "s101", "project": "shop", "where": "shop", "name": "checkout"]),
            try row(102, "error", ["sessionId": "s102", "project": "api"]),
            try row(103, "working", ["sessionId": "s103", "project": "web"]),
            try row(104, "done", ["sessionId": "s104", "project": "docs"]),
            try row(105, "idle", ["project": "scratch", "entrypoint": "claude-desktop"]),
        ]
        let entries: [[String: Any]] = [
            ["id": "h1", "pid": 201, "sessionId": "h1s", "cwd": "/work/shop", "where": "shop", "name": "checkout",
             "endedAt": now - 300_000, "endReason": "exit", "entrypoint": "cli", "hidden": false],
            ["id": "h2", "pid": 202, "sessionId": "h2s", "cwd": "/work/api", "where": "api",
             "endedAt": now - 3_600_000, "endReason": "logout", "entrypoint": "cli", "hidden": false],
            ["id": "h3", "pid": 203, "sessionId": "", "cwd": "", "where": "scratch",
             "endedAt": now - 7_200_000, "endReason": "clear", "entrypoint": "cli", "hidden": false],
            ["id": "h4", "pid": 204, "sessionId": "", "cwd": "", "where": "web", "name": "login fix",
             "endedAt": now - 86_400_000, "endReason": "registry", "entrypoint": "cli", "hidden": false],
            ["id": "h5", "pid": 205, "sessionId": "", "cwd": "", "where": "docs",
             "endedAt": now - 172_800_000, "endReason": "process gone", "entrypoint": "cli", "hidden": false],
            ["id": "h6", "pid": 206, "sessionId": "", "cwd": "", "where": "sdk job",
             "endedAt": now - 200_000_000, "endReason": "exit", "entrypoint": "sdk-cli", "hidden": false],
        ]
        let filled = entries.map { entry -> [String: Any] in
            var e = entry
            if e["name"] == nil { e["name"] = "" }
            return e
        }
        history = try JSONDecoder().decode([HistoryEntry].self, from: JSONSerialization.data(withJSONObject: filled))
    } catch {
        fatalError("popup fixture does not decode: \(error)")
    }
    let sessions = Dictionary(uniqueKeysWithValues: rows.map { (String($0.pid), $0) })
    let config = StoreConfig(volume: 0.8, aliases: ["s101": "Checkout"], sessionSounds: [:])
    return PopupModel.build(sessions: sessions, history: history, config: config, now: now,
                            hooksInstalled: true, openAtLogin: true)
}
