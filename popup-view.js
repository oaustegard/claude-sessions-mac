// The data the popup window draws, built from the sessions and the config.
// Pure, like view.js: main.js sends the result to the renderer as is.
'use strict';
const state = require('./state');
const view = require('./view');
const sounds = require('./sounds');

const AGENT_LINES = 5; // subagent lines shown before "+N earlier"

/** A session's subagent runs for its pill and its expanded list; null when there are none to show. */
function agentsModel(row, now) {
  const list = state.agentRuns(row);
  if (!list.length) return null;
  const open = list.filter(({ run }) => state.isAgentOpen(run));
  const items = list.map(({ run, depth }) => {
    const tip = [
      `${run.type || 'Agent'}: ${run.description}`,
      run.background ? 'Runs in the background' : '',
      run.state === 'running' && run.toolSummary ? `${run.tool}: ${run.toolSummary}` : '',
      run.lastMessage ? `Last reply: ${run.lastMessage}` : '',
    ].filter(Boolean).join('\n');
    return {
      id: run.id,
      state: run.state,
      type: run.type || 'Agent',
      text: state.agentText(run),
      time: state.agentTime(run, now),
      depth: Math.min(depth, 2),
      title: tip,
    };
  });
  const finished = list.length - open.length;
  return {
    total: list.length,
    running: open.length,
    needs: open.some(({ run }) => run.state === 'needs'),
    items,
    shown: AGENT_LINES,
    title: `Subagents: ${[open.length ? `${open.length} running` : '', finished ? `${finished} finished` : ''].filter(Boolean).join(', ')}`,
  };
}

function rowModel(row, config, catalog, now, dimmed) {
  const alias = (row.sessionId && config.aliases && config.aliases[row.sessionId]) || '';
  const { where, name } = state.rowLabel(row, alias);
  const sound = sounds.resolveSound(config, row, catalog);
  return {
    key: String(row.pid),
    state: row.state,
    where,
    name,
    alias,
    line: state.stateLine(row, now),
    project: row.project || '',
    sound: { id: sound.id, label: sounds.soundLabel(catalog, sound.id), from: sound.from },
    muted: !!(row.sessionId && config.muted && config.muted[row.sessionId]),
    hasSession: !!row.sessionId,
    resume: row.sessionId ? `claude --resume ${row.sessionId}` : '',
    cwd: row.cwd || '',
    dimmed,
    background: state.isBackground(row),
    desktop: row.entrypoint === 'claude-desktop',
    agents: dimmed ? null : agentsModel(row, now),
  };
}

const END_REASON = {
  'process gone': 'process ended',
  registry: 'closed',
  exit: 'exited',
  prompt_input_exit: 'exited',
  logout: 'logged out',
  clear: 'cleared',
};

/** One line of the history panel: where the session was, and when and how it ended. */
function historyModel(entry, now) {
  const ago = state.ago(now - entry.endedAt);
  return {
    key: entry.id,
    where: entry.where,
    name: entry.name || '',
    when: ago === 'now' ? 'just now' : `${ago} ago`,
    reason: END_REASON[entry.endReason] || 'ended',
  };
}

/**
 * Everything the popup shows: the header, live rows (most urgent first),
 * the history of past sessions (newest first, up to state.HISTORY_MAX), the
 * sound picker's groups and the volume.
 */
function popupModel({ sessions, history = [], config, catalog = sounds.BUILT_IN, now = Date.now(), hooksInstalled = true, openAtLogin = false }) {
  const summary = state.summarize(sessions, config.showAll);
  const past = history
    .filter((e) => state.isVisible(e, config.showAll))
    .slice(0, state.HISTORY_MAX)
    .map((e) => historyModel(e, now));
  const dndOn = config.dndUntil > now;
  const volume = Number.isFinite(config.volume) ? Math.min(1, Math.max(0, config.volume)) : 0.8;
  return {
    header: {
      title: summary.total ? `${summary.total} session${summary.total === 1 ? '' : 's'}` : 'No sessions',
      counts: view.countsText(summary),
      top: summary.top,
      dnd: { on: dndOn, until: dndOn ? view.hhmm(config.dndUntil) : '' },
    },
    hooksInstalled,
    showAll: !!config.showAll,
    openAtLogin: !!openAtLogin,
    rows: summary.rows.map((r) => rowModel(r, config, catalog, now, false)),
    history: past,
    groups: sounds.pickerGroups(catalog),
    volume: Math.round(volume * 100),
  };
}

/** What a row's state line says for a moment when its window did not come forward. */
function focusNotice(reason, row) {
  const r = String(reason || '');
  if (r === 'no process' || r === 'process gone') return 'Its process has ended';
  if (r.startsWith('no window')) return row && state.isBackground(row) ? 'It runs in the background, with no window' : "Couldn't find its window";
  return "Couldn't show its window";
}

/** What the popup says for a moment after a preview, from player.js's result code. */
function soundNotice(code) {
  if (code === 'output') return "No sound: the audio output didn't start";
  if (code === 'no-answer') return "No sound: the sound player didn't answer";
  if (code === 'file') return "Couldn't play that sound file";
  if (code === 'volume') return 'Volume is at 0%';
  return "Couldn't play that sound";
}

module.exports = { AGENT_LINES, popupModel, focusNotice, soundNotice };
