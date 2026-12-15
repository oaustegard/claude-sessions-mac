# Claude Sessions for macOS

A menu bar app for people who run several Claude Code sessions at once. It
tells you when a session finishes or is waiting for you, and gives each
project its own sound so you know which one it was without looking.

This is a macOS port of [drknowhow/claude-sessions](https://github.com/drknowhow/claude-sessions),
a Windows tray app by Dr. Know How. The session tracking, the popup, the
sounds and the hooks are that project's code; the process, window, path and
packaging layers were rewritten for macOS.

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

Everything stays on your Mac. The hooks talk to the app over `127.0.0.1`
with a token, and nothing is sent anywhere else.

## Install

There is no prebuilt app. Each release is the tagged source, and you build
the app on your own Mac.

You need:

- macOS 11 or later, on Apple Silicon or Intel.
- [Claude Code](https://github.com/anthropics/claude-code), run in a terminal.
- [Node.js](https://nodejs.org/) 22 or later, with npm. The app installs
  hooks into Claude Code's settings that run a small Node script to report
  each session's events to it. The app looks
  for `node` in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`, then
  asks your login shell, which covers nvm and similar.

### Get the source

Download "Source code (zip)" from the
[latest release](https://github.com/oaustegard/claude-sessions-mac/releases/latest),
unpack it and `cd` into the folder. Or clone a release tag with git (on a
fresh Mac, `git` first offers to install the Command Line Tools):

```bash
git clone --branch v0.2.0 https://github.com/oaustegard/claude-sessions-mac.git
cd claude-sessions-mac
```

Cloning without `--branch` gets `main`, which may be ahead of the latest
release.

### Build and install

```bash
npm install        # downloads Electron and the build tools
npm test           # optional: runs the unit tests
npm run dist       # builds the app into dist/
```

`npm run dist` builds for both Apple Silicon and Intel in one run and
writes a DMG and a zip for each to `dist/`:
`Claude Sessions-<version>-arm64.dmg` for Apple Silicon and
`Claude Sessions-<version>.dmg` for Intel. Open the one for your Mac and
drag the app to Applications. To skip the DMG, copy the app from
`dist/mac-arm64/` (Apple Silicon) or `dist/mac/` (Intel) instead:

```bash
cp -R "dist/mac-arm64/Claude Sessions.app" /Applications/   # Intel: dist/mac/
open "/Applications/Claude Sessions.app"
```

The build signs the app ad hoc, not with a Developer ID. If macOS blocks
the first open, right-click the app, choose **Open**, then **Open** again,
or allow it under System Settings, Privacy & Security.

To try the app without packaging it, run `npm install` and then
`npm start` in the source folder. It runs until you quit it from the menu.

### First run

1. The menu bar icon starts as a gray square with `!`, which means the hooks
   are not installed yet. Right-click it and choose **Install hooks into
   Claude Code**. Sessions that are already running pick up the hooks
   without a restart. From a terminal, `node hooks-install.js install` in the
   source folder does the same.
2. Turn on **Start at login** in the same menu if you want the app to start
   when you log in. It is off until you turn it on.
3. The first time you click a session's row in the popup, for a session that runs in Terminal or iTerm2,
   macOS asks whether Claude Sessions may control that app. Allow it so the
   app can select the session's tab. If you decline, Terminal or iTerm2
   still comes forward; you can change the answer later in System Settings, Privacy &
   Security, Automation.

### Upgrade

Quit the running app from its menu. Get the new source: download the new
release's zip, or in your clone run `git fetch --tags` and
`git checkout <new tag>`. Build and copy the app as above, then open it. At
start it updates the hooks an older version installed, so you do not need
to reinstall them.

### Uninstall

Choose **Remove hooks from Claude Code** and turn off **Start at login** in
the menu (or run `node hooks-install.js uninstall` in the source folder),
quit, and delete the app. To remove its data too, delete
`~/Library/Application Support/ClaudeSessions`.

## The icon

- Gray ring: no sessions.
- Dot: no alerts. Blue while a session is working, gray when all are idle.
- Square with a number: the most urgent colour wins. Amber means a session
  needs you, red means a turn failed, green means a session finished and you
  have not seen it. The number counts those sessions.
- Gray square with `!`: the hooks are not installed.

Hovering over the icon opens the popup after 250 ms, and it closes 300 ms
after the pointer leaves. Clicking pins it open so you can rename a session
or pick a sound; click the icon again, press Esc or click elsewhere to close
it.

Right-click (or Control-click) opens the menu: one line per session, Do not
disturb, a toggle for SDK and background sessions (`claude -p`, Agent SDK
runs, Remote Control bridges), Start at login, install
or remove hooks, the data folder, and quit. Opening the menu marks finished
sessions as seen.

## The popup

The popup is 320 pt wide and follows the system light or dark appearance.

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

- Hooks in `~/.claude/settings.json` run `reporter/report.js` on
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

Install, remove or check the hooks from the menu, or from a terminal in a
source checkout with `node hooks-install.js install`, `uninstall`,
`status` or `upgrade`.

The installer copies the reporter to
`~/Library/Application Support/ClaudeSessions/reporter/` and runs it with an
absolute `node` path, backs up `settings.json` before each write, writes
nothing if the file does not parse or changes while it works, and touches
only hook entries whose path contains `claudesessions/reporter/report.js`.

At start the app runs `upgrade`: when its hooks were installed by an older
version of the app, it adds the missing events and refreshes the reporter
copy, backing up `settings.json` first. It never installs hooks you removed.

Claude Code can also raise its own notification (`preferredNotifChannel` in
its `/config`). If one event gives you two alerts, turn that one off.

## Files

`~/Library/Application Support/ClaudeSessions/` holds `server.json` (port
and token), `spool.jsonl`, `state.json`, `config.json`, `tray.log`, the
reporter copy and `sounds/`.

## Build from source

`npm start` runs the app from the checkout. `npm run dist` builds a DMG and
a zip for arm64 and x64 in `dist/`, signed ad hoc by
`scripts/adhoc-sign.js`. `npm run icon` draws `build/icon.png` from the
brand mark in `scripts/brand-mark.js`.

`npx electron scripts/render-popup.js [folder]` draws the popup with made-up
sessions, in light and dark, to PNG files.

## Tests

`npm test` runs the unit tests under plain Node; CI runs them on macOS for
every push and pull request.

## Known gaps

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

## License

MIT, as the original. See [LICENSE](LICENSE).

"Claude" and "Claude Code" are trademarks of Anthropic.
