'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const s = require('../sounds');

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'cs-sounds-'));
const touch = (dir, ...names) => { fs.mkdirSync(dir, { recursive: true }); for (const n of names) fs.writeFileSync(path.join(dir, n), 'x'); };
const row = (project, sessionId = 's1') => ({ pid: 1, sessionId, project });

test('a project keeps its sound, and the next project gets the next unused one', () => {
  const config = { projectSounds: {}, sessionSounds: {} };
  const first = s.resolveSound(config, row('Shop'));
  assert.deepStrictEqual(first, { id: 'synth:cloud', from: 'project', assign: { project: 'shop', id: 'synth:cloud' } });
  config.projectSounds.shop = first.id;
  assert.deepStrictEqual(s.resolveSound(config, row('shop', 's2')), { id: 'synth:cloud', from: 'project' });
  assert.strictEqual(s.resolveSound(config, row('site')).id, 'synth:harp');
});

test('a session override wins, and a row with no project yet borrows without keeping', () => {
  const config = { projectSounds: { shop: 'synth:harp' }, sessionSounds: { s1: 'mac:Glass.aiff' } };
  const catalog = [...s.BUILT_IN, { id: 'mac:Glass.aiff', label: 'Glass', group: 'macOS' }];
  assert.deepStrictEqual(s.resolveSound(config, row('shop'), catalog), { id: 'mac:Glass.aiff', from: 'session' });
  assert.deepStrictEqual(s.resolveSound(config, row('shop', 's9'), catalog), { id: 'synth:harp', from: 'project' });
  assert.deepStrictEqual(s.resolveSound({}, { pid: 2 }), { id: 'synth:cloud', from: 'default' });
});

test('a sound whose file is gone falls back: a session to its project, a project to a new pick', () => {
  const config = { projectSounds: { shop: 'custom:gone.wav', site: 'synth:cloud' }, sessionSounds: { s1: 'custom:gone.wav' } };
  assert.deepStrictEqual(s.resolveSound(config, row('shop')), { id: 'synth:harp', from: 'project', assign: { project: 'shop', id: 'synth:harp' } });
});

test('nextUnused takes the least-used pool sound, earliest on a tie', () => {
  assert.strictEqual(s.nextUnused({}), 'synth:cloud');
  assert.strictEqual(s.nextUnused({ a: 'synth:cloud', b: 'synth:hoot' }), 'synth:harp');
  const all = Object.fromEntries(s.POOL.map((id, i) => [`p${i}`, id]));
  assert.strictEqual(s.nextUnused(all), 'synth:cloud');
  assert.strictEqual(s.nextUnused({ ...all, x: 'synth:cloud', y: 'synth:harp' }), 'synth:hoot');
  assert.strictEqual(s.nextUnused({ a: 'mac:Glass.aiff' }), 'synth:cloud');
});

test('assignProjects gives each new project one sound, even under a session override', () => {
  const rows = [row('shop', 'a'), row('SHOP', 'b'), row('site', 'c'), { pid: 4, sessionId: 'd' }];
  const out = s.assignProjects({ projectSounds: { old: 'synth:cloud' }, sessionSounds: { a: 'synth:lullaby' } }, rows);
  assert.deepStrictEqual(out, { old: 'synth:cloud', shop: 'synth:harp', site: 'synth:hoot' });
  assert.strictEqual(s.assignProjects({ projectSounds: out }, rows), null);
});

test('the catalog lists the built-ins, then custom sounds; macOS alert sounds are left out', () => {
  const dir = tmp();
  touch(path.join(dir, 'custom'), 'ping.ogg', 'Song.MP3', 'notes.txt');
  const cat = s.buildCatalog({ customDir: path.join(dir, 'custom') });
  assert.deepStrictEqual(cat.slice(s.BUILT_IN.length).map((x) => [x.id, x.label, x.group]), [
    ['custom:ping.ogg', 'ping', 'Custom'],
    ['custom:Song.MP3', 'Song', 'Custom'],
  ]);
  assert.strictEqual(cat.length, 9);
  assert.ok(!cat.some((x) => x.id.startsWith('mac:')));
  assert.strictEqual(s.soundLabel(cat, 'synth:lullaby'), 'Lullaby');
  assert.strictEqual(s.soundLabel(cat, 'mac:Glass.aiff'), 'No sound');
  assert.strictEqual(s.soundLabel(cat, 'synth:pebble'), 'No sound');
  const groups = s.pickerGroups(cat);
  assert.deepStrictEqual(groups.map((g) => [g.name, g.sounds.length]), [['Built-in', 7], ['Custom', 2]]);
  assert.strictEqual(s.buildCatalog().length, 7);
  fs.rmSync(dir, { recursive: true, force: true });
});

test('addCustomSound copies the file, renames on a clash and refuses other types', () => {
  const dir = tmp();
  touch(dir, 'beep.wav', 'doc.txt');
  const custom = path.join(dir, 'custom');
  assert.strictEqual(s.addCustomSound(path.join(dir, 'beep.wav'), custom), 'custom:beep.wav');
  assert.strictEqual(s.addCustomSound(path.join(dir, 'beep.wav'), custom), 'custom:beep (2).wav');
  assert.deepStrictEqual(fs.readdirSync(custom).sort(), ['beep (2).wav', 'beep.wav']);
  assert.throws(() => s.addCustomSound(path.join(dir, 'doc.txt'), custom), /Not a \.wav/);
  touch(dir, 'Ding.aiff');
  const convert = (src, dest) => fs.writeFileSync(dest, 'wav');
  assert.strictEqual(s.addCustomSound(path.join(dir, 'Ding.aiff'), custom, { convert }), 'custom:Ding.wav');
  fs.rmSync(dir, { recursive: true, force: true });
});

test('setCapped moves a key to the end, deletes on empty, and keeps the newest', () => {
  let m = s.setCapped({}, 'a', 1, 3);
  m = s.setCapped(m, 'b', 2, 3);
  m = s.setCapped(m, 'a', 3, 3);
  assert.deepStrictEqual(Object.keys(m), ['b', 'a']);
  m = s.setCapped(m, 'c', 4, 3);
  m = s.setCapped(m, 'd', 5, 3);
  assert.deepStrictEqual(m, { a: 3, c: 4, d: 5 });
  assert.deepStrictEqual(s.setCapped(m, 'c', undefined, 3), { a: 3, d: 5 });
  assert.deepStrictEqual(s.setCapped(undefined, 'x', true), { x: true });
});

test('needs plays twice, done and error once', () => {
  assert.strictEqual(s.playPattern('needs').repeats, 2);
  assert.strictEqual(s.playPattern('done').repeats, 1);
  assert.strictEqual(s.playPattern('error').repeats, 1);
});
