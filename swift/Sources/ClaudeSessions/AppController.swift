import AppKit
import Darwin
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications
import SessionsCore

// The tray app's controller, ported from main.js. It owns the sessions, the
// history, the config and the server; it feeds hook events and registry
// snapshots into the reducer, applies the reducer's effects, and keeps the
// status item and the popup in step with the state. Everything runs on the
// main thread except the work handed to background queues, which hops back.

private enum Timing {
    static let tickSeconds = 1.0
    static let slowSeconds = 15.0
    static let registryRescanSeconds = 5.0
    static let registryDebounceSeconds = 0.15
    static let replayAgeMs = 30_000.0      // spooled events older than this alert no one
    static let seenAfterMs = 500.0         // a popup open this long counts as having seen its done rows
}

private enum Limits {
    static let firstPort: UInt16 = 47860
    static let portTries = 10
    static let menuRows = 12
    static let aliasMax = 60
    static let logMax = 1024 * 1024
}

/// What the hooks report about themselves, as main.js's refreshHookState keeps it.
private struct HookState {
    var installed = false
    var partial = false
    var error: String?
}

/// Runs a closure from a menu item. The item keeps it alive as its represented object.
/// Carries the controller into the listener Task. Only the main queue touches it.
private struct MainQueueRef: @unchecked Sendable {
    weak var app: AppController?
}

private final class MenuAction: NSObject {
    private let run: () -> Void

    init(_ run: @escaping () -> Void) {
        self.run = run
    }

    @objc func fire() {
        run()
    }
}

private let logTimestamp: ISO8601DateFormatter = ISO8601DateFormatter()

/// The app controller. Everything here runs on the main thread.
final class AppController: NSObject, PopupActions, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    // MARK: - State

    private(set) var sessions: Sessions = [:]
    private var history: [HistoryEntry] = []
    private var config = StoreConfig.defaults
    private var hookState = HookState()
    private var catalog = Sounds.builtIn
    private var token = ""
    private var server: LoopbackEventServer?
    private var player: SoundPlayer?
    private var status: StatusController?
    private var timers: [Timer] = []
    private var pushQueued = false
    private var popupShownAt: Date?
    private let store: PopupStore
    private let saver = StateSaver<Row>(file: Paths.stateFile())
    private let metaLookup = AgentMetaLookup()
    private var registrySource: DispatchSourceFileSystemObject?
    private var registryDebounce: DispatchWorkItem?

    override init() {
        // The store needs a model before the sessions are loaded; the real one follows in start().
        store = PopupStore(model: PopupModel.build(sessions: [:], config: StoreConfig.defaults, now: 0))
        super.init()
        store.actions = self
    }

    // MARK: - Logging and small helpers

    private var logFile: URL { Paths.dataDir().appendingPathComponent("tray.log") }

    private func logLine(_ parts: Any...) {
        let text = parts.map { String(describing: $0) }.joined(separator: " ")
        let line = "\(logTimestamp.string(from: Date())) \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logFile) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logFile)
        }
    }

    private func trimLog() {
        let size = (try? FileManager.default.attributesOfItem(atPath: logFile.path)[.size] as? Int) ?? 0
        if size > Limits.logMax { try? Data().write(to: logFile) }
    }

    private func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    // MARK: - Global shortcut

    private var hotKey: GlobalHotKey?

    /// Ctrl+Opt+S opens and closes the popup from anywhere. Change it with
    /// `defaults write com.austegard.claude-sessions-mac.swift hotkey "cmd+shift+j"`, or "off" for none.
    private func registerHotKey() {
        let text = UserDefaults.standard.string(forKey: "hotkey") ?? "ctrl+opt+s"
        if text.lowercased() == "off" { return }
        guard let spec = HotKeySpec.parse(text) else {
            logLine("hotkey not understood", text)
            return
        }
        hotKey = GlobalHotKey(spec) { [weak self] in
            guard let status = self?.status else { return }
            if status.isPopupShown { status.dismissPopup() } else { status.showPopup() }
        }
        logLine("hotkey", hotKey == nil ? "unavailable: \(text)" : text)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private func rowFor(_ key: String) -> Row? { sessions[key] }

    /// The row's alias, or nil when it has none (an empty alias counts as none).
    private func aliasFor(_ row: Row) -> String? {
        guard let sid = row.sessionId, let alias = config.aliases[sid], !alias.isEmpty else { return nil }
        return alias
    }

    private var soundConfig: SoundConfig {
        SoundConfig(projectSounds: config.projectSounds, sessionSounds: config.sessionSounds)
    }

    /// Sets or removes one key of a per-session map. Loaded maps are unordered, so past
    /// `Sounds.mapMax` the extra keys go without the oldest-first rule of Sounds.setCapped.
    private func setKey<V>(_ map: inout [String: V], _ key: String, _ value: V?) {
        map[key] = value
        let over = map.count - Sounds.mapMax
        if over > 0 {
            for k in Array(map.keys.filter { $0 != key }.prefix(over)) { map[k] = nil }
        }
    }

    private func quoteForShell(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Claude Sessions"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    /// Pops a menu at the pointer. The call returns when the menu closes.
    private func popUp(_ menu: NSMenu) {
        _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func menuItem(_ title: String, enabled: Bool = true, state: NSControl.StateValue = .off,
                          _ run: (() -> Void)? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let run {
            let action = MenuAction(run)
            item.action = #selector(MenuAction.fire)
            item.target = action
            item.representedObject = action
        }
        item.isEnabled = enabled
        item.state = state
        return item
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        menuItem(title, enabled: false)
    }

    // MARK: - Dispatch and effects

    /// Runs one input through the reducer, saves what changed and applies the effects.
    private func dispatch(_ input: Input) {
        let now = nowMs()
        let next = reduce(sessions, input, now: now)
        let nextHistory = recordEnded(history, sessions, next.sessions, aliasOf: { [unowned self] id in
            id.flatMap { self.config.aliases[$0] } ?? ""
        })
        let changed = next.sessions != sessions
        let historyChanged = nextHistory != history
        sessions = next.sessions
        history = nextHistory
        if changed || historyChanged { save() }
        for effect in next.effects { runEffect(effect) }
        if changed || historyChanged { refresh() }
    }

    private func save() {
        saver.save(sessions, history: storedHistory(history))
    }

    private func runEffect(_ effect: Effect) {
        switch effect {
        case .alert(let kind, let pid):
            alert(kind, pid: pid)
        case .needLabels(let pid, let cwd):
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let label = Labels.labelsFor(cwd: cwd)
                DispatchQueue.main.async {
                    self?.dispatch(.labels(pid: pid, cwd: cwd, project: label.project, branch: label.branch))
                }
            }
        case .needAgentMeta(let pid, let agentId, let path):
            metaLookup.lookup(key: "\(pid):\(agentId)", file: path) { [weak self] meta in
                DispatchQueue.main.async { self?.dispatch(.agentMeta(pid: pid, agentId: agentId, meta: meta)) }
            }
        case .new:
            break
        }
    }

    private func seen(_ pid: Int) {
        dispatch(.seen(pid: pid))
    }

    // MARK: - Alerts

    /// The session's sound, then a notification. Mute and do-not-disturb stop both.
    /// An error has no sound of its own yet: it plays like done.
    private func alert(_ kind: AlertKind, pid: Int) {
        guard let row = sessions[String(pid)], isVisible(row, showAll: config.showAll) else { return }
        if config.dndUntil > nowMs() { return logLine("alert held by do not disturb", kind.rawValue, pid) }
        if let sid = row.sessionId, config.muted[sid] == true { return logLine("alert held by mute", kind.rawValue, pid) }
        let choice = Sounds.resolveSound(soundConfig, row: SoundRowInfo(sessionId: row.sessionId, project: row.project),
                                         catalog: catalog)
        if let player, let code = player.play(soundId: choice.id, volume: config.volume, kind: kind.rawValue).code {
            logLine("sound failed", kind.rawValue, code)
        }
        notify(kind, pid: pid, row: row)
    }

    /// A silent notification: the sound above is the alert's only sound. Clicking it activates the session.
    private func notify(_ kind: AlertKind, pid: Int, row: Row) {
        // UNUserNotificationCenter needs an app bundle; a bare dev executable has none.
        guard Bundle.main.bundleIdentifier != nil else { return logLine("toast dropped: no app bundle", kind.rawValue, pid) }
        let toast = TrayText.toastFor(kind, row: row, alias: aliasFor(row))
        let content = UNMutableNotificationContent()
        content.title = toast.title
        content.body = toast.body
        content.userInfo = ["pid": pid]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            if let error { DispatchQueue.main.async { self?.logLine("toast failed", error) } }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let pid = response.notification.request.content.userInfo["pid"] as? Int
        DispatchQueue.main.async { [weak self] in
            if let pid { self?.activateRow(String(pid)) }
        }
        completionHandler()
    }

    // MARK: - Focus

    /// Marks the row seen, brings its window and tab forward, then calls done on the main thread.
    private func focus(_ row: Row, source: String, done: ((Focus.Result) -> Void)? = nil) {
        seen(row.pid)
        let target = Focus.Target(pid: row.pid, entrypoint: row.entrypoint, hostSessionId: row.hostSessionId)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Focus.focusSession(
                target,
                snapshot: { Focus.liveSnapshot() },
                createdAt: { Focus.liveCreatedAt($0) },
                ttyOf: { Focus.liveTtyOf($0) },
                run: { Focus.liveRun($0, $1) }
            )
            DispatchQueue.main.async {
                let tab = Focus.describeTab(result.tab)
                let detail = result.ok ? "via \(result.via ?? "") \(result.title ?? "")" : "failed: \(result.reason ?? "")"
                self.logLine("focus", source, row.pid, detail, tab.isEmpty ? "" : "(\(tab))")
                done?(result)
            }
        }
    }

    // MARK: - Tray, popup and right-click menu

    private func refresh() {
        let now = nowMs()
        let summary = summarize(sessions, showAll: config.showAll)
        let assigned = Sounds.assignProjects(
            soundConfig,
            rows: summary.rows.map { SoundRowInfo(sessionId: $0.sessionId, project: $0.project) },
            catalog: catalog
        )
        if let assigned {
            config.projectSounds = assigned
            persistConfig()
        }
        let icon = TrayIcon(state: summary.top, badge: summary.badge, dnd: config.dndUntil > now)
        let tooltip = TrayText.tooltip(summary, hooksInstalled: hookState.installed, dndUntil: config.dndUntil, now: now)
        status?.update(icon: icon, tooltip: tooltip)
        pushModel()
    }

    /// Builds the popup's model once per turn of the event loop, and only while the popup shows.
    private func pushModel() {
        guard !pushQueued, status?.isPopupShown == true else { return }
        pushQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pushQueued = false
            self.publishModel()
        }
    }

    private func publishModel() {
        store.model = PopupModel.build(
            sessions: sessions,
            history: history,
            config: config,
            catalog: catalog,
            now: nowMs(),
            hooksInstalled: hookState.installed,
            openAtLogin: openAtLogin()
        )
        status?.resizePopup(toFit: true)
    }

    private func popupVisibilityChanged(_ shown: Bool) {
        if shown {
            popupShownAt = Date()
            store.reset()
            publishModel()
            return
        }
        // A popup that stayed open long enough showed its finished sessions.
        let shownMs = popupShownAt.map { Date().timeIntervalSince($0) * 1000 } ?? 0
        popupShownAt = nil
        guard shownMs >= Timing.seenAfterMs else { return }
        for row in summarize(sessions, showAll: config.showAll).rows where row.state == .done {
            seen(row.pid)
        }
    }

    /// Opens the right-click menu. Finished sessions it lists count as seen once it closes.
    private func openMenu() {
        let now = nowMs()
        let summary = summarize(sessions, showAll: config.showAll)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(disabledItem(TrayText.menuText(TrayText.headerText(summary))))
        if let error = hookState.error {
            menu.addItem(disabledItem(TrayText.menuText(TrayText.clip("settings.json: \(error)", 90))))
        } else if !hookState.installed {
            menu.addItem(disabledItem("Hooks not installed: no needs-you or done alerts"))
        }
        let shown = Array(summary.rows.prefix(Limits.menuRows))
        for row in shown {
            let label = TrayText.menuLabel(row, alias: aliasFor(row), now: now)
            menu.addItem(menuItem(label) { [weak self] in self?.focus(row, source: "menu") })
        }
        if summary.rows.count > Limits.menuRows {
            menu.addItem(disabledItem("and \(summary.rows.count - Limits.menuRows) more"))
        }
        menu.addItem(.separator())

        let dndOn = config.dndUntil > now
        let dnd = menuItem(dndOn ? "Do not disturb (until \(TrayText.hhmm(config.dndUntil)))" : "Do not disturb")
        dnd.submenu = dndNSMenu(now: now)
        menu.addItem(dnd)

        let showAll = config.showAll
        menu.addItem(menuItem("Show SDK and background sessions", state: showAll ? .on : .off) { [weak self] in
            self?.setShowAll(!showAll)
        })
        let login = openAtLogin()
        menu.addItem(menuItem("Start at login", state: login ? .on : .off) { [weak self] in
            self?.setOpenAtLogin(!login)
        })
        menu.addItem(.separator())
        if hookState.installed {
            menu.addItem(menuItem("Remove hooks from Claude Code") { [weak self] in self?.removeHooks() })
        } else {
            let title = hookState.partial ? "Repair hooks in Claude Code" : "Install hooks into Claude Code"
            menu.addItem(menuItem(title) { [weak self] in self?.installHooks() })
        }
        menu.addItem(menuItem("Open data folder") { [weak self] in self?.openDataFolder() })
        menu.addItem(.separator())
        menu.addItem(disabledItem("Claude Sessions \(appVersion)"))
        menu.addItem(menuItem("Quit Claude Sessions") { NSApp.terminate(nil) })

        popUp(menu)
        for row in shown where row.state == .done { seen(row.pid) }
    }

    private func dndNSMenu(now: Double) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(menuItem("30 minutes") { [weak self] in self?.setDnd("30m") })
        menu.addItem(menuItem("1 hour") { [weak self] in self?.setDnd("1h") })
        menu.addItem(menuItem(TrayText.morningLabel(now)) { [weak self] in self?.setDnd("morning") })
        menu.addItem(.separator())
        menu.addItem(menuItem("Off", enabled: config.dndUntil > now) { [weak self] in self?.setDnd("off") })
        return menu
    }

    private func rowNSMenu(key: String, row: Row) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hasSession = !(row.sessionId ?? "").isEmpty
        menu.addItem(menuItem("Rename…", enabled: hasSession) { [weak self] in self?.store.renameKey = key })
        menu.addItem(.separator())
        menu.addItem(menuItem("Forget") { [weak self] in self?.dispatch(.forget(pid: row.pid)) })
        return menu
    }

    // MARK: - Config

    private func persistConfig() {
        do {
            try SessionsCore.saveConfig(Paths.configFile(), config)
        } catch {
            logLine("config save failed", error)
        }
    }

    private func configChanged() {
        persistConfig()
        refresh()
    }

    private func setDnd(_ choice: String) {
        config.dndUntil = TrayText.dndUntil(choice, now: nowMs())
        configChanged()
    }

    private func toggleMute(_ sid: String) {
        let value: Bool? = config.muted[sid] == true ? nil : true
        setKey(&config.muted, sid, value)
        configChanged()
    }

    func setShowAll(_ on: Bool) {
        config.showAll = on
        configChanged()
    }

    // MARK: - Sounds

    private func rebuildCatalog() {
        catalog = Sounds.buildCatalog(customDir: Paths.soundsDir())
    }

    private func applySound(_ key: String, _ id: String?, _ scope: String) {
        guard let row = rowFor(key), ["session", "project", "clear"].contains(scope) else { return }
        let sid = row.sessionId.flatMap { $0.isEmpty ? nil : $0 }
        if scope == "clear" {
            guard let sid else { return }
            setKey(&config.sessionSounds, sid, nil)
        } else {
            guard let id, Sounds.findSound(catalog, id: id) != nil else {
                return logLine("sound not in the catalog", id ?? "")
            }
            if scope == "project" {
                let project = Sounds.projectKey(SoundRowInfo(sessionId: sid, project: row.project))
                guard !project.isEmpty else { return }
                config.projectSounds[project] = id
                // The project's sound is what the user just picked for this session too.
                if let sid, config.sessionSounds[sid] != nil { setKey(&config.sessionSounds, sid, nil) }
            } else {
                guard let sid else { return }
                setKey(&config.sessionSounds, sid, id)
            }
        }
        configChanged()
    }

    // MARK: - Login item and hooks

    private func openAtLogin() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            logLine("start at login", on)
        } catch {
            logLine("start at login failed", error)
        }
        refresh()
    }

    private func refreshHookState() {
        do {
            let s = try HooksInstallFiles.status(settingsFile: Paths.settingsFile())
            hookState = HookState(installed: s.installed, partial: s.partial, error: nil)
        } catch {
            hookState = HookState(installed: false, partial: false, error: "\(error)")
        }
    }

    /// The cs-report binary the hooks run: inside the app bundle, or next to the executable in a dev build.
    private var reporterCommand: String {
        let inBundle = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin/\(HooksInstall.binaryName)")
        if FileManager.default.isExecutableFile(atPath: inBundle.path) { return inBundle.path }
        let beside = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(HooksInstall.binaryName)
        return beside?.path ?? HooksInstall.binaryName
    }

    private func changeHooks(_ verb: String, _ work: () throws -> String) {
        do {
            logLine("hooks \(verb)", try work())
        } catch {
            logLine("hooks \(verb) failed", error)
            showError("Could not \(verb) the hooks:\n\(error)")
        }
        refreshHookState()
        refresh()
    }

    private func removeHooks() {
        changeHooks("remove") {
            let r = try HooksInstallFiles.uninstall(settingsFile: Paths.settingsFile(), stashFile: Paths.stashFile())
            return "removed \(r.removed), restored \(r.restored)"
        }
    }

    // MARK: - History

    /// Saved history entries as the store keeps them: plain JSON objects.
    private func storedHistory(_ entries: [HistoryEntry]) -> StoredHistory {
        entries.compactMap { entry in
            guard let data = try? JSONEncoder().encode(entry) else { return nil }
            return try? JSONDecoder().decode([String: JSONValue].self, from: data)
        }
    }

    private func decodeHistory(_ stored: StoredHistory) -> [HistoryEntry] {
        stored.compactMap { object in
            guard let data = try? JSONEncoder().encode(object) else { return nil }
            return try? JSONDecoder().decode(HistoryEntry.self, from: data)
        }
    }

    private func historyEntry(_ key: String) -> HistoryEntry? {
        history.first { $0.id == key }
    }

    // MARK: - Hook events and the registry

    /// A reporter event from the server, decoded as the reducer takes it.
    private func event(from ev: ServerEvent) -> Event? {
        guard let data = try? JSONSerialization.data(withJSONObject: ev.fields) else { return nil }
        return try? JSONDecoder().decode(Event.self, from: data)
    }

    /// Feeds spooled events to the reducer. Events older than the replay age alert no one.
    private func drain() {
        let now = nowMs()
        for ev in drainSpool(Paths.spoolFile(), as: Event.self, nowMs: now) {
            dispatch(.hook(ev, replay: now - ev.ts > Timing.replayAgeMs))
        }
    }

    private func startServer() {
        token = EventServer.newToken()
        let server = LoopbackEventServer(token: token) { [weak self] ev in
            guard let event = self?.event(from: ev) else { return }
            DispatchQueue.main.async { self?.dispatch(.hook(event, replay: false)) }
        }
        self.server = server
        let currentToken = token
        let ref = MainQueueRef(app: self)
        Task {
            do {
                let port = try await server.listen(firstPort: Limits.firstPort, tries: Limits.portTries)
                try ServerFile.write(dataDir: Paths.dataDir(), port: port, token: currentToken, pid: getpid())
                DispatchQueue.main.async { ref.app?.logLine("listening on", port) }
            } catch {
                // The reporter spools while no server answers, and the slow tick drains it.
                DispatchQueue.main.async {
                    ref.app?.logLine("server failed; running on the spool alone", error)
                    ref.app?.server = nil
                }
            }
            DispatchQueue.main.async { ref.app?.drain() } // anything spooled before server.json was written
        }
    }

    private func scanRegistry() {
        registryDebounce?.cancel()
        registryDebounce = nil
        dispatch(.registry(readRegistrySnapshot(Paths.sessionsDir())))
    }

    private func registryChanged() {
        registryDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanRegistry() }
        registryDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.registryDebounceSeconds, execute: work)
    }

    /// Watches the sessions folder; the periodic rescan also retries a folder that was missing.
    private func attachRegistryWatch() {
        guard registrySource == nil else { return }
        let fd = open(Paths.sessionsDir().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend], queue: .main)
        source.setEventHandler { [weak self] in self?.registryChanged() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        registrySource = source
    }

    private func rescanRegistry() {
        attachRegistryWatch()
        scanRegistry()
    }

    // MARK: - Timers

    private func tick() {
        dispatch(.tick)
        pushModel() // the state lines count minutes
    }

    private func slowTick() {
        let live = sessions.values.filter { $0.state != .ended }
        let dead = Liveness.deadPids(
            live.map { LivenessRow(pid: $0.pid, procStart: $0.procStart) },
            alive: { Liveness.isAlive(pid: $0) },
            createdAt: { Focus.liveCreatedAt($0).map { Double($0) } }
        )
        if !dead.isEmpty { dispatch(.dead(pids: dead)) }
        drain()
        refreshHookState()
        refresh() // the icon and the popup notice hooks removed by hand
    }

    private func startTimers() {
        timers.append(Timer.scheduledTimer(withTimeInterval: Timing.tickSeconds, repeats: true) { [weak self] _ in
            self?.tick()
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: Timing.slowSeconds, repeats: true) { [weak self] _ in
            self?.slowTick()
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: Timing.registryRescanSeconds, repeats: true) { [weak self] _ in
            self?.rescanRegistry()
        })
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy of the app quits; the first one keeps running.
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stop()
    }

    private func start() {
        try? FileManager.default.createDirectory(at: Paths.dataDir(), withIntermediateDirectories: true)
        trimLog()
        logLine("start", appVersion)

        let now = nowMs()
        sessions = pruneLoaded(loadState(Paths.stateFile(), as: Row.self), now: now)
        history = decodeHistory(loadHistory(Paths.stateFile()))
        config = loadConfig(Paths.configFile())

        do {
            if try HooksInstallFiles.upgrade(settingsFile: Paths.settingsFile(), command: reporterCommand).upgraded {
                logLine("hooks upgraded")
            }
        } catch {
            logLine("hooks upgrade failed", error)
        }
        refreshHookState()
        rebuildCatalog()
        player = SoundPlayer(fileFor: { [unowned self] id in Sounds.findSound(self.catalog, id: id)?.file })

        let controller = StatusController(store: store)
        controller.onPopupVisibilityChanged = { [weak self] shown in self?.popupVisibilityChanged(shown) }
        controller.onRightClick = { [weak self] in
            self?.status?.dismissPopup()
            self?.openMenu()
        }
        status = controller
        registerHotKey()
        UNUserNotificationCenter.current().delegate = self
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { [weak self] granted, _ in
                DispatchQueue.main.async { self?.logLine("notifications", granted ? "allowed" : "not allowed") }
            }
        }
        refresh()

        drain()
        startServer()
        attachRegistryWatch()
        scanRegistry()
        startTimers()
    }

    private func stop() {
        for timer in timers { timer.invalidate() }
        timers.removeAll()
        registryDebounce?.cancel()
        registrySource?.cancel()
        registrySource = nil
        player?.stop()
        saver.save(sessions, history: storedHistory(history))
        saver.flush()
        if server != nil { ServerFile.remove(dataDir: Paths.dataDir(), token: token) }
        server?.close()
        logLine("stop")
    }

    // MARK: - PopupActions

    func activateRow(_ key: String) {
        guard let row = rowFor(key) else {
            store.activated(key, notice: PopupModel.focusNotice("no process", row: nil))
            return
        }
        focus(row, source: "popup") { [weak self] result in
            // The popup would cover the window it just brought forward.
            if result.ok { self?.status?.dismissPopup() }
            self?.store.activated(key, notice: result.ok ? nil : PopupModel.focusNotice(result.reason, row: row))
        }
    }

    func mute(_ key: String) {
        guard let sid = rowFor(key)?.sessionId, !sid.isEmpty else { return }
        toggleMute(sid)
    }

    func copyResume(_ key: String) {
        guard let sid = rowFor(key)?.sessionId, !sid.isEmpty else { return }
        copyToClipboard("claude --resume \(sid)")
    }

    /// History entries outlive their process, so there is no window to bring forward. A Claude Desktop
    /// session opens on its own page in the app; any other is resumed in a new Terminal window.
    func openHistory(_ key: String) {
        guard let entry = historyEntry(key), !entry.sessionId.isEmpty else { return }
        status?.dismissPopup()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Entries saved before the Desktop id was recorded find it in Desktop's own session files.
            var hostId = entry.hostSessionId
            if entry.entrypoint == "claude-desktop", hostId.isEmpty {
                hostId = DesktopSessions.hostSessionId(forCliSession: entry.sessionId) ?? ""
            }
            let target = Focus.Target(pid: entry.pid, entrypoint: entry.entrypoint, hostSessionId: hostId)
            if let link = Focus.desktopLink(target) {
                let r = Focus.liveRun("/usr/bin/open", [link])
                if r.ok { return }
            }
            let cd = entry.cwd.isEmpty ? "" : "cd \(self?.quoteForShell(entry.cwd) ?? "") && "
            let command = "\(cd)claude --resume \(entry.sessionId)"
            let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
            let r = Focus.liveRun("/usr/bin/osascript", ["-e", script])
            if !r.ok { self?.logLine("reopen history failed", entry.id) }
        }
    }

    func openFolder(_ key: String) {
        guard let cwd = rowFor(key)?.cwd, !cwd.isEmpty else { return }
        if !NSWorkspace.shared.open(URL(fileURLWithPath: cwd)) {
            logLine("open folder failed", cwd)
        }
    }

    func rowMenu(_ key: String) {
        guard let row = rowFor(key) else { return }
        popUp(rowNSMenu(key: key, row: row))
    }

    func dndMenu() {
        popUp(dndNSMenu(now: nowMs()))
    }

    func setAlias(_ key: String, _ text: String) {
        guard let sid = rowFor(key)?.sessionId, !sid.isEmpty else { return }
        let alias = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Limits.aliasMax))
        setKey(&config.aliases, sid, alias.isEmpty ? nil : alias)
        configChanged()
    }

    func setSound(_ key: String, _ id: String?, _ scope: String) {
        applySound(key, id, scope)
    }

    /// Plays the sound; the result goes back to the row or picker that asked.
    func preview(_ id: String) {
        guard let player, Sounds.findSound(catalog, id: id) != nil else {
            store.previewResult(PopupModel.soundNotice("missing"))
            return
        }
        let result = player.preview(soundId: id, volume: config.volume)
        if let code = result.code {
            store.previewResult(PopupModel.soundNotice(code))
        } else {
            store.previewResult(config.volume > 0 ? nil : PopupModel.soundNotice("volume"))
        }
    }

    func setVolume(_ pct: Int) {
        config.volume = min(1, max(0, Double(pct) / 100))
        configChanged()
    }

    /// Lets the user pick a sound file, copies it into the custom sounds folder and assigns it to the row.
    func addSound(for key: String, scope: String) {
        let panel = NSOpenPanel()
        panel.title = "Add a sound"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["wav", "mp3", "ogg"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let src = panel.url else { return }
        do {
            let id = try Sounds.addCustomSound(src: src, customDir: Paths.soundsDir())
            rebuildCatalog()
            logLine("sound added", id)
            applySound(key, id, scope)
            pushModel()
        } catch {
            logLine("add sound failed", error)
            showError("Could not add the sound:\n\(error)")
        }
    }

    func installHooks() {
        changeHooks("install") {
            let changed = try HooksInstallFiles.install(settingsFile: Paths.settingsFile(), command: reporterCommand)
            return "changed: \(changed)"
        }
    }

    func openDataFolder() {
        NSWorkspace.shared.open(Paths.dataDir())
    }

    func close() {
        status?.dismissPopup()
    }
}
