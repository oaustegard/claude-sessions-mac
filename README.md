# Claude Sessions for macOS

A menu bar app for people who run several Claude Code sessions at once. It
tells you when a session finishes or is waiting for you, and gives each
project its own sound so you know which one it was without looking.

This is a macOS port of [drknowhow/claude-sessions](https://github.com/drknowhow/claude-sessions),
a Windows tray app by Dr. Know How. The session tracking, the popup, the
sounds and the hooks follow that project; version 1.0 is a native Swift
rewrite of the macOS port, which began as an Electron app.

Claude Sessions is an unofficial tool. It is not affiliated with or endorsed by Anthropic.

## What it does

- A notification and the session's sound when a session finishes a turn,
  when it is waiting for you (a permission prompt or a question), and when a
  turn fails.
- One menu bar icon whose colour is the most urgent session: amber needs
  you, red failed, green finished, blue working.
- A popup listing every Claude Code session, in a terminal or in Claude
  Desktop's Code tab, with its project, branch, first prompt and state.
- Clicking a session's row, its menu line or its notification brings it to
  the front. In Terminal and iTerm2 that selects the session's tab; in
  Claude Desktop it opens that session.
- A History list of ended sessions. Clicking one reopens it: in Claude
  Desktop for Desktop sessions, otherwise in a new Terminal window running
  `claude --resume`.
- Search, and a global shortcut and keyboard control for the popup.

Everything stays on your Mac. The hooks talk to the app over `127.0.0.1`
with a token, and nothing is sent anywhere else.

## Install

There is no prebuilt app. Each release is the tagged source, and you build
the app on your own Mac. Nothing else needs installing: no Node, no
Electron.

You need:

- macOS 13 or later, on Apple Silicon or Intel.
- The Xcode Command Line Tools (`xcode-select --install`), or Xcode, for the
  Swift 5.9+ toolchain.
- [Claude Code](https://github.com/anthropics/claude-code), run in a terminal
  or in Claude Desktop's Code tab.

### Build and install

```bash
git clone --branch v1.1.0 https://github.com/oaustegard/claude-sessions-mac.git
cd claude-sessions-mac/swift
./scripts/make-app.sh                 # builds dist/Claude Sessions.app
swift test                            # optional: runs the unit tests
cp -R "dist/Claude Sessions.app" /Applications/
open "/Applications/Claude Sessions.app"
```

The build signs the app ad hoc, not with a Developer ID. If macOS blocks
the first open, right-click the app, choose **Open**, then **Open** again,
or allow it under System Settings, Privacy & Security.

### First run

1. The popup says hooks are not installed. Click **Install**, or right-click
   the menu bar icon and choose **Install hooks into Claude Code**. Sessions
   that are already running pick up the hooks without a restart.
2. Turn on **Start at login** in the same menu if you want it. It is off
   until you turn it on.
3. The first time you open a Terminal or iTerm2 session from the popup, macOS
   asks whether Claude Sessions may control that app. Allow it so the app
   can select the session's tab. If you decline, the app still comes
   forward; you can change the answer later in System Settings, Privacy &
   Security, Automation.

### Upgrading from 0.x (Electron)

Version 1.0 replaces the Electron app. Quit and delete the old one, then
install this one. Its first start rewrites the old Node-based hook entries
in `~/.claude/settings.json` to run the bundled reporter, so Node is no
longer needed. Your sessions, sounds, aliases and history in
`~/Library/Application Support/ClaudeSessions` carry over.

### Uninstall

Choose **Remove hooks from Claude Code** and turn off **Start at login** in
the menu, quit, and delete the app. To remove its data too, delete
`~/Library/Application Support/ClaudeSessions`.

## Keyboard

- **Ctrl+Opt+S** opens and closes the popup from anywhere. To change it:
  `defaults write com.austegard.claude-sessions-mac.swift hotkey "cmd+shift+j"`
  (modifiers `ctrl`, `opt`, `cmd`, `shift`, then a letter, digit or `space`),
  or `off` to turn it off. Restart the app afterwards.
- In the popup: **Cmd+F** or **/** searches; **Up** and **Down** move between
  sessions, **Right** steps into a session's buttons and **Left** steps back;
  **Return** opens the selected session (or presses the selected button, or
  reopens a History entry); **Esc** closes search, then the popup.

## The icon

- Gray ring: no sessions.
- Dot: no alerts. Blue while a session is working, gray when all are idle.
- Square with a number: the most urgent colour wins. Amber means a session
  needs you, red means a turn failed, green means a session finished and you
  have not seen it. The number counts those sessions.
- Gray square with `!`: the hooks are not installed.

Click the icon to open the popup; click it again, press Esc or click
elsewhere to close it.

Right-click (or Control-click) opens the menu: one line per session, Do not
disturb, a toggle for SDK and background sessions (`claude -p`, Agent SDK
runs, Remote Control bridges), Start at login, install
or remove hooks, the data folder, and quit. Opening the menu marks finished
sessions as seen.

## The popup

The popup is 480 pt wide and follows the system light or dark appearance.
Drag its bottom-left corner to resize it (double-click the corner to reset);
the size is remembered.
The magnifier in the header searches the live sessions and History.

- The header has the session counts, a bell for Do not disturb (30 minutes,
  1 hour, until 08:00, off) and a gear for settings: volume, the SDK and
  background toggle, Start at login, and the data folder.
- Rows are sorted most urgent first: needs you, failed, finished, working,
  idle. A History panel below them lists the last 20 sessions that ended,
  newest first, with where each was and how it ended.
- Each row has a status dot, "project · branch" (or "project · alias" once
  you rename it), the session's name or first prompt, and a state line such
  as "Needs permission: Bash · 1m", "Done 2m ago" or "Working 6m · Edit".
- The sound chip shows the row's sound. The speaker mutes or unmutes the
  session, the name opens the sound picker, and ▶ plays the sound.
- The expand button brings the session's terminal forward, and ⋯ opens
  Rename… and Forget. Pointing at a row also shows buttons that copy its
  resume command (`claude --resume <id>`) and open its folder in Finder.
- A session that runs subagents gets a small branch button next to the
  expand button. It shows how many runs are still going, or how many there
  were once all have finished, and turns amber when one is waiting on a
  permission prompt. Clicking it lists the runs under the row: agent type,
  description, the tool a running agent is using, and the time, which reads
  as elapsed time while it runs and "2m ago", "stopped" or "failed" after.
  A run started by another run sits indented under it. The first five show;
  "+N more" lists the rest. Finished runs stay listed for 30 minutes.
  Subagents never play a sound or raise a toast of their own.

## Sounds

- Built-in: seven soft, low tones synthesized in the app (cloud, harp, hoot,
  cello, thrum, breeze, lullaby). None goes above about 400 Hz, and none has
  a beep, a bell or a click. They need no files.
- The macOS alert sounds in `/System/Library/Sounds` are not offered. A
  session still set to one of them plays the next built-in sound instead.
- Custom: "Add sound…" in the picker copies a `.wav`, `.mp3`, `.ogg`, `.m4a`
  or `.aiff` file into the data folder's `sounds` directory.

Each new project gets the next built-in sound no other project uses, and
keeps it. A finished turn plays the sound once; a session that needs you
plays it twice. Notifications are silent, so macOS adds no sound of its own.
Muting a session or turning on Do not disturb stops both its sound and its
notification; the icon and the popup still update.

Notifications appear only if macOS allows them for Claude Sessions (System
Settings, Notifications). A Focus mode can hide them too.

## How it works

- Hooks in `~/.claude/settings.json` run the bundled `cs-report` on
  SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Notification,
  Stop, StopFailure, SessionEnd, SubagentStart and SubagentStop. They are
  `async`, so a session never waits for them.
- Subagent runs come from SubagentStart and SubagentStop, from the tool
  hooks a subagent fires (they carry its `agent_id`), and from the parent's
  `Agent` tool call, which gives the description and whether it runs in the
  background. A few seconds after a run starts, Claude Code writes
  `<session>/subagents/agent-<id>.meta.json` next to the transcript; the
  app reads it to correct the description, type and nesting. A run with no
  description is not listed, which keeps out the agents Claude Code runs for
  its own features, such as prompt suggestions. Details are in
  `docs/spike-findings.md`.
- The reporter posts each event to the app on `127.0.0.1`, with the port and
  a per-run token from `server.json`. When the app is not running it appends
  the event to `spool.jsonl`, which the app reads at start and every 15
  seconds.
- The app also watches `~/.claude/sessions/<pid>.json`, the file Claude Code
  keeps for each running process, so sessions started before the hooks were
  installed still show up.
- Every 15 seconds the app checks that each session's process is alive. A
  live PID whose start time (`ps -o lstart`) differs from the `procStart`
  Claude Code recorded is a new program that reused the PID, so that session
  ends too.
- To bring a session forward, the app walks up from its `claude` process
  with `ps` to the first ancestor inside an `.app` bundle (Terminal, iTerm2,
  Ghostty, WezTerm, VS Code, Cursor, and so on). For Terminal and iTerm2 it
  runs a short AppleScript that finds the tab whose tty matches the
  session's and selects it. For any other app it runs `open -a`, which
  brings the app forward without picking a window.
- A Claude Desktop session is opened with
  `claude://code/continue?session=<id>`, the link Claude Desktop's own dock
  menu uses. The id is the `hostSessionId` Claude Desktop writes into the
  session's `~/.claude/sessions/<pid>.json`.

## Hooks

Install or remove the hooks from the popup banner or the menu.

The installer writes entries that run the `cs-report` binary inside the app
(`Contents/Resources/bin/cs-report`), backs up `settings.json` before each
write, writes nothing if the file does not parse or changes while it works,
and touches only hook entries that run `cs-report` or the old
`claudesessions/reporter/report.js`.

At start the app runs `upgrade`: when its hooks were installed by an older
version, it adds the missing events and points them at this app's reporter,
backing up `settings.json` first. It never installs hooks you removed.

Claude Code can also raise its own notification (`preferredNotifChannel` in
its `/config`). If one event gives you two alerts, turn that one off.

## Files

`~/Library/Application Support/ClaudeSessions/` holds `server.json` (port
and token), `spool.jsonl`, `state.json`, `config.json`, `tray.log` and
`sounds/`.

## Build from source

The Swift package is in `swift/`: `SessionsCore` (all the logic, with no UI),
`cs-report` (the hook reporter) and `ClaudeSessions` (the menu bar app).
`./scripts/make-app.sh` builds the signed app; `swift build` and
`swift test` work as usual. The app icon is `swift/Resources/icon.png`, drawn
from the brand mark in `docs/brand/mark.svg`.

`ClaudeSessions --render-popup out.png [--dark]` draws the popup with
made-up sessions to a PNG.

## Tests

`swift test` in `swift/`; CI runs it on macOS for every push and pull
request. `docs/spike-findings.md` records what Claude Code's hooks and
session files do, which the code relies on.

## Known gaps

- The popup does not open on hover, as the old Electron version did; click
  the icon or use the shortcut.
- Only Terminal and iTerm2 get their tab selected. Other terminals come
  forward as a whole app, showing whichever window was last in front.
- Sessions over ssh or in a container have no app on this Mac to bring
  forward; clicking one marks it seen.
- Opening a Claude Desktop session relies on an undocumented `claude://`
  link. If a Claude Desktop update changes it, clicking brings the app
  forward without switching sessions.
- An idle session's time counts from when the app first saw it, not from its
  last turn.
- `/clear` starts a new session id, so the session loses its alias, its own
  sound and its mute.
- A foreground subagent interrupted with Esc shows as stopped once Claude
  Code reports the session idle or you type the next prompt. A running
  subagent that sends no event for 30 minutes while its session is idle is
  taken as stopped.
- The app is not notarized.
- Reopening a History entry from a terminal always uses Terminal.app, whatever
  terminal the session first ran in.
- History keeps the last 20 ended sessions.

## License

MIT, as the original. See [LICENSE](LICENSE).

"Claude" and "Claude Code" are trademarks of Anthropic.
