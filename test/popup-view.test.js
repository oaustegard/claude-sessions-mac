'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { popupModel, focusNotice, soundNotice } = require('../popup-view');
const { BUILT_IN } = require('../sounds');

const NOW = Date.UTC(2026, 9, 19, 14, 0, 0);
const row = (pid, st, extra = {}) => ({
  pid, state: st, since: NOW - 120000, lastActivity: NOW - pid, entrypoint: 'cli',
  sessionId: `s${pid}`, project: 'shop', cwd: 'C:\\work\\shop', ...extra,
});
const config = (extra = {}) => ({ showAll: false, dndUntil: 0, volume: 0.8, aliases: {}, projectSounds: {}, sessionSounds: {}, muted: {}, ...extra });
const bySessions = (...rows) => Object.fromEntries(rows.map((r) => [String(r.pid), r]));

test('rows are the live sessions, most urgent first; history comes from the given entries', () => {
  const sessions = bySessions(
    row(1, 'working', { tool: 'Edit' }),
    row(2, 'needs', { needsReason: 'Needs permission: Bash' }),
    row(3, 'ended', { endedAt: NOW - 60000, since: NOW - 60000 }),
    row(4, 'done', { project: 'site', branch: 'main' }),
    row(5, 'idle', { entrypoint: 'sdk-py' }),
  );
  const history = [{ id: '3:1', pid: 3, where: 'shop', name: 'fix login', endedAt: NOW - 60000, endReason: 'exit', entrypoint: 'cli', hidden: false }];
  const m = popupModel({ sessions, history, config: config(), now: NOW });
  assert.deepStrictEqual(m.rows.map((r) => [r.key, r.state, r.dimmed]), [
    ['2', 'needs', false], ['4', 'done', false], ['1', 'working', false],
  ]);
  assert.strictEqual(m.header.title, '3 sessions');
  assert.strictEqual(m.header.counts, '1 needs you, 1 done, 1 working');
  assert.strictEqual(m.header.top, 'needs');
  assert.strictEqual(m.rows[0].line, 'Needs permission: Bash · 2m');
  assert.strictEqual(m.rows[1].where, 'site · main');
  assert.strictEqual(m.rows[2].line, 'Working 2m · Edit');
  assert.deepStrictEqual(m.history, [{ key: '3:1', where: 'shop', name: 'fix login', when: '1m ago', reason: 'exited' }]);
  const all = popupModel({ sessions, history, config: config({ showAll: true }), now: NOW });
  assert.strictEqual(all.rows.length, 4);
  assert.strictEqual(all.showAll, true);
  assert.strictEqual(all.openAtLogin, false);
  assert.strictEqual(popupModel({ sessions, config: config(), now: NOW, openAtLogin: true }).openAtLogin, true);
});

test('a row carries its alias, sound, mute flag and resume command', () => {
  const sessions = bySessions(row(7, 'done', { firstPrompt: 'fix the tray hover' }), row(8, 'idle', { sessionId: undefined, project: undefined, cwd: 'C:\\tmp\\scratch' }));
  const cfg = config({ aliases: { s7: 'hover fix' }, projectSounds: { shop: 'synth:harp' }, sessionSounds: {}, muted: { s7: true } });
  const [a, b] = popupModel({ sessions, config: cfg, now: NOW }).rows;
  assert.strictEqual(a.where, 'shop · hover fix');
  assert.strictEqual(a.name, '');
  assert.strictEqual(a.alias, 'hover fix');
  assert.deepStrictEqual(a.sound, { id: 'synth:harp', label: 'Harp', from: 'project' });
  assert.strictEqual(a.muted, true);
  assert.strictEqual(a.resume, 'claude --resume s7');
  assert.strictEqual(a.project, 'shop');
  assert.strictEqual(b.where, 'scratch');
  assert.strictEqual(b.resume, '');
  assert.strictEqual(b.muted, false);
  assert.strictEqual(b.sound.from, 'default');
});

test('a session override shows on the chip, and hidden rows stay out', () => {
  const catalog = [...BUILT_IN, { id: 'custom:ping.ogg', label: 'ping', group: 'Custom', file: 'x' }];
  const sessions = bySessions(row(1, 'idle'), row(2, 'working', { hidden: true }));
  const m = popupModel({ sessions, config: config({ sessionSounds: { s1: 'custom:ping.ogg' } }), catalog, now: NOW });
  assert.deepStrictEqual(m.rows.map((r) => r.key), ['1']);
  assert.deepStrictEqual(m.rows[0].sound, { id: 'custom:ping.ogg', label: 'ping', from: 'session' });
  assert.deepStrictEqual(m.groups.map((g) => g.name), ['Built-in', 'Custom']);
  assert.strictEqual(m.groups[1].sounds[0].file, undefined);
});

test('header shows do not disturb, volume as a percentage, and an empty state', () => {
  const until = NOW + 30 * 60000;
  const m = popupModel({ sessions: {}, config: config({ dndUntil: until, volume: 0.456 }), now: NOW, hooksInstalled: false });
  assert.strictEqual(m.header.title, 'No sessions');
  assert.strictEqual(m.header.counts, '');
  assert.strictEqual(m.header.dnd.on, true);
  assert.match(m.header.dnd.until, /^\d\d:\d\d$/);
  assert.strictEqual(m.volume, 46);
  assert.strictEqual(m.hooksInstalled, false);
  assert.deepStrictEqual(popupModel({ sessions: {}, config: config({ dndUntil: NOW - 1, volume: 7 }), now: NOW }).header.dnd, { on: false, until: '' });
  assert.strictEqual(popupModel({ sessions: {}, config: config({ volume: 7 }), now: NOW }).volume, 100);
});

test('each reason focus.js gives for a window that stayed put has a plain notice', () => {
  // The reasons as focus.js writes them.
  assert.strictEqual(focusNotice('no process'), 'Its process has ended');
  assert.strictEqual(focusNotice('process gone'), 'Its process has ended');
  assert.strictEqual(focusNotice('no window (claude < zsh)'), "Couldn't find its window");
  assert.strictEqual(focusNotice('no window (no chain)'), "Couldn't find its window");
  assert.strictEqual(focusNotice('open failed: no such app'), "Couldn't show its window");
  assert.strictEqual(focusNotice(undefined), "Couldn't show its window");
  // Remote Control bridges and SDK runs have no window at all.
  assert.strictEqual(focusNotice('no window (claude < node)', row(1, 'idle', { entrypoint: 'sdk-cli' })), 'It runs in the background, with no window');
  assert.strictEqual(focusNotice('no window (no chain)', row(1, 'idle', { entrypoint: 'sdk-py' })), 'It runs in the background, with no window');
  assert.strictEqual(focusNotice('no window (no chain)', row(1, 'idle')), "Couldn't find its window");
});

test('each result code player.js gives for a silent preview has a plain notice', () => {
  assert.strictEqual(soundNotice('output'), "No sound: the audio output didn't start");
  assert.strictEqual(soundNotice('no-answer'), "No sound: the sound player didn't answer");
  assert.strictEqual(soundNotice('file'), "Couldn't play that sound file");
  assert.strictEqual(soundNotice('volume'), 'Volume is at 0%');
  assert.strictEqual(soundNotice('missing'), "Couldn't play that sound");
  assert.strictEqual(soundNotice('other'), "Couldn't play that sound");
  assert.strictEqual(soundNotice(undefined), "Couldn't play that sound");
});

test('background rows are flagged so the popup hides their expand button', () => {
  const sessions = bySessions(row(1, 'idle'), row(2, 'idle', { entrypoint: 'sdk-cli' }), row(3, 'idle', { entrypoint: 'claude-desktop' }));
  const m = popupModel({ sessions, config: config({ showAll: true }), now: NOW });
  assert.deepStrictEqual(Object.fromEntries(m.rows.map((r) => [r.key, r.background])), { 1: false, 2: true, 3: false });
});

test('history lists at most 20 past sessions, newest first, and hides hidden ones unless asked', () => {
  const history = Array.from({ length: 22 }, (_, i) => ({ id: `${i}:x`, pid: i, where: 'shop', name: '', endedAt: NOW - i * 60000, endReason: 'process gone', entrypoint: i === 5 ? 'sdk-cli' : 'cli', hidden: i === 3 }));
  const m = popupModel({ sessions: {}, history, config: config(), now: NOW });
  assert.strictEqual(m.history.length, 20);
  assert.strictEqual(m.history[0].key, '0:x');
  assert.strictEqual(m.history[0].when, 'just now');
  assert.strictEqual(m.history[0].reason, 'process ended');
  assert.ok(!m.history.some((h) => h.key === '3:x'), 'a forgotten session stays out');
  assert.ok(!m.history.some((h) => h.key === '5:x'), 'SDK runs stay out unless shown');
  assert.deepStrictEqual(Object.keys(m.history[1]).sort(), ['key', 'name', 'reason', 'when', 'where']);
  const all = popupModel({ sessions: {}, history, config: config({ showAll: true }), now: NOW });
  assert.ok(all.history.some((h) => h.key === '5:x'));
  assert.strictEqual(all.history.length, 20);
});

test('a Claude Desktop row says so, so its button can name the app', () => {
  const sessions = bySessions(row(1, 'idle', { entrypoint: 'claude-desktop' }), row(2, 'idle', { entrypoint: 'cli' }));
  const m = popupModel({ sessions, config: config(), now: NOW });
  assert.deepStrictEqual(m.rows.map((r) => [r.key, r.desktop]).sort(), [['1', true], ['2', false]]);
});

const run = (id, st, extra = {}) => ({ id, state: st, type: 'Explore', description: `Run ${id}`, startedAt: NOW - 300000, ...(st === 'running' || st === 'needs' ? {} : { endedAt: NOW - 60000 }), ...extra });
const withAgents = (...runs) => Object.fromEntries(runs.map((r) => [r.id, r]));

test('a row with no listable runs has no agents model', () => {
  const sessions = bySessions(row(1, 'working'), row(2, 'working', { agents: withAgents(run('x', 'running', { description: undefined })) }));
  const m = popupModel({ sessions, config: config(), now: NOW });
  assert.deepStrictEqual(m.rows.map((r) => r.agents), [null, null]);
});

test('the agents model counts open runs and lists them first, nested runs under their parent', () => {
  const sessions = bySessions(row(1, 'done', { agents: withAgents(
    run('old', 'done', { endedAt: NOW - 600000 }),
    run('new', 'stopped', { endedAt: NOW - 60000 }),
    run('bg', 'running', { type: 'general-purpose', background: true, tool: 'Agent', toolSummary: 'Inner' }),
    run('kid', 'needs', { parentAgentId: 'bg', startedAt: NOW - 30000 }),
  ) }));
  const a = popupModel({ sessions, config: config(), now: NOW }).rows[0].agents;
  assert.deepStrictEqual(a.items.map((i) => [i.id, i.depth, i.text, i.time]), [
    ['bg', 0, 'Run bg · Agent', '5m'],
    ['kid', 1, 'Run kid', 'needs you'],
    ['new', 0, 'Run new', 'stopped 1m ago'],
    ['old', 0, 'Run old', '10m ago'],
  ]);
  assert.strictEqual(a.running, 2);
  assert.strictEqual(a.total, 4);
  assert.strictEqual(a.needs, true);
  assert.strictEqual(a.title, 'Subagents: 2 running, 2 finished');
  assert.match(a.items[0].title, /Runs in the background/);
});

test('ended sessions leave the live rows, so they carry no agents pill', () => {
  const sessions = bySessions(row(1, 'ended', { endedAt: NOW - 1000, agents: withAgents(run('a', 'stopped')) }));
  const m = popupModel({ sessions, config: config(), now: NOW });
  assert.deepStrictEqual(m.rows, []);
  assert.deepStrictEqual(m.history, []);
});
