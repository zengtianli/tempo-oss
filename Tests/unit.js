// Rule and key-name checks for shared.js, run as a function body where `Tempo` is defined.
const T = globalThis.Tempo;
const results = [];
const check = (name, ok, detail) => results.push({ name, ok: !!ok, detail: detail === undefined ? '' : JSON.stringify(detail) });

const d = T.normalize({});
check('defaults', d.enabled && d.speed === 1 && d.step === 0.1 && d.keys.faster === 'KeyD', d);
check('speed is clamped', T.normalize({ speed: 99 }).speed === 16 && T.normalize({ speed: -3 }).speed === 0.1);
check('zero is below the minimum, not 1x; no value is 1x', T.clamp(0) === 0.1 && T.clamp(null) === 1 && T.clamp('') === 1 && T.clamp('x') === 1);
check('a removed key goes back to its default', T.normalize({ last: undefined, speed: undefined }).last === 1.5);
const partial = T.normalize({ keys: { slower: '' } });
check('a cleared key stays cleared, missing keys get defaults', partial.keys.slower === '' && partial.keys.faster === 'KeyD', partial.keys);
check('bad shapes fall back', T.normalize({ rules: [1], keys: 'x', step: 'abc' }).step === 0.1);

const rules = { 'bilibili.com': 2 };
check('rule matches the host', T.match(rules, 'bilibili.com')[1] === 2);
check('rule matches a subdomain', T.match(rules, 'live.bilibili.com')[0] === 'bilibili.com');
check('rule does not match a lookalike', T.match(rules, 'notbilibili.com') === null);
check('no host, no rule', T.match(rules, '') === null);
check('www is dropped', T.hostKey('WWW.YouTube.com') === 'youtube.com');

const imported = T.normalize({ rules: { 'www.youtube.com': 2, 'www.bilibili.com': 3, 'bilibili.com': 1.5 }, off: { 'WWW.Example.com': true } });
check('an imported www. entry is found; one already under the plain name wins', T.state(imported, T.hostKey('www.youtube.com')).speed === 2
  && imported.rules['bilibili.com'] === 1.5 && Object.keys(imported.rules).length === 2 && T.state(imported, 'example.com').siteOff, imported);
for (const order of [['b.example.com', 'example.com'], ['example.com', 'b.example.com']]) {
  const nested = Object.fromEntries(order.map((k) => [k, k.length]));
  check('the closest rule wins in any order: ' + order, T.match(nested, 'x.b.example.com')[0] === 'b.example.com' && T.match(nested, 'example.com')[0] === 'example.com');
}

const cfg = T.normalize({ speed: 1.5, rules, off: { 'example.com': true } });
check('site rule wins over global', T.state(cfg, 'bilibili.com').speed === 2 && T.state(cfg, 'other.com').speed === 1.5);
check('site off', T.state(cfg, 'a.example.com').off && T.state(cfg, 'a.example.com').siteOff && !T.state(cfg, 'other.com').off);
check('global off', T.state(T.normalize({ enabled: false }), 'other.com').off);

const sitePatch = T.speedPatch(cfg, 'live.bilibili.com', 3);
check('speed on a ruled site edits the rule', sitePatch.rules['bilibili.com'] === 3 && !('speed' in sitePatch) && sitePatch.last === 3, sitePatch);
const globalPatch = T.speedPatch(cfg, 'other.com', 1);
check('speed elsewhere edits the global value, 1x is not remembered as last', globalPatch.speed === 1 && !('last' in globalPatch), globalPatch);

check('target', T.target(cfg, 'other.com', 'faster') === 1.6 && T.target(cfg, 'bilibili.com', 'slower') === 1.9
  && T.target(cfg, 'other.com', 'reset') === 1 && T.target(T.normalize({ last: 2.5 }), '', 'reset') === 2.5);
check('slower stops at the minimum', T.target(T.normalize({ speed: 0.1 }), '', 'slower') === 0.1 && T.target(T.normalize({ speed: 0.25, step: 0.25 }), '', 'slower') === 0.1);
const ruled = T.rulePatch(cfg, 'other.com', true);
check('rule patch keeps the current speed, and removes the rule that covers a subdomain',
  ruled.rules['other.com'] === 1.5 && ruled.rules['bilibili.com'] === 2 && !('bilibili.com' in T.rulePatch(cfg, 'live.bilibili.com', false).rules), ruled);
check('off patch', T.offPatch(cfg, 'other.com', true).off['other.com'] === true && !('example.com' in T.offPatch(cfg, 'a.example.com', false).off));
const both = T.normalize({ rules: { 'a.example.com': 2, 'example.com': 3, 'other.com': 4 }, off: { 'a.example.com': true, 'example.com': true, 'other.com': true } });
check('taking a site off a list removes every entry that covers it', JSON.stringify(T.offPatch(both, 'a.example.com', false).off) === '{"other.com":true}'
  && JSON.stringify(T.rulePatch(both, 'a.example.com', false).rules) === '{"other.com":4}');
check('changing a rule leaves the parent domain alone', T.rulePatch(both, 'a.example.com', true, 1.5).rules['example.com'] === 3 && T.offPatch(both, 'a.example.com', true).off['example.com'] === true);

const kept = { speed: 2, rules: { 'a.com': 3 } };
const envelope = { version: 1, product: 'cyou.tianli.tempo', values: { 'file.0.speed': 2, 'file.0.rules': { 'a.com': 3 }, 'default.x': 1 } };
const fromBackup = T.importPatch(envelope);
check('import takes a settings object and the --json form of an export', T.importPatch(kept).speed === 2 && T.importPatch({ ok: true, config: kept }).rules['a.com'] === 3);
check('import takes a full backup and leaves the command channel as it is', fromBackup.speed === 2 && fromBackup.rules['a.com'] === 3 && !('remote' in fromBackup) && !('default.x' in fromBackup), fromBackup);
check('import refuses what holds no Tempo setting', [null, 3, [1], {}, { a: 1 }, { ok: true, config: {} }, { product: 'cyou.tianli.tempo', values: {} },
  Object.assign({}, envelope, { product: 'other' })].every((x) => T.importPatch(x) === null));
const bound = T.bindPatch(d, 'pause', 'KeyS');
check('binding a taken combination frees it', bound.patch.keys.pause === 'KeyS' && bound.patch.keys.reset === '' && bound.freed === 'reset'
  && T.bindPatch(d, 'pause', '').freed === '' && d.keys.reset === 'KeyS', bound);

check('the command channel is off unless it is switched on', d.remote === false && T.normalize({ remote: true }).remote === true && T.normalize({ remote: 'yes' }).remote === false);
check('blocked: the one rule for a key press and the command', T.blocked(cfg, 'other.com', 'forward', false) === 'no_media'
  && T.blocked(cfg, 'a.example.com', 'toggle', true) === 'site_off' && T.blocked(T.normalize({ enabled: false }), 'other.com', 'forward', true) === 'tempo_off'
  && T.blocked(T.normalize({ enabled: false }), 'other.com', 'toggle', true) === '' && T.blocked(cfg, 'other.com', 'forward', true) === '');
const seen = T.pageView(cfg, 'live.bilibili.com', true);
check('page view', seen.host === 'live.bilibili.com' && seen.speed === 2 && seen.rule.host === 'bilibili.com' && !seen.off && seen.has_media === true
  && T.pageView(cfg, 'a.example.com', false).site_off === true, seen);
const playing = { kind: 'video', paused: false, pip: false };
const stopped = { kind: 'video', paused: true, pip: false };
check('outcome: what the player did decides, not what was asked', T.outcome('pause', stopped, { paused: false }, playing) === ''
  && T.outcome('pause', stopped, { paused: false }, stopped) === 'not_allowed'
  && T.outcome('pip', playing, { pip: true }, playing) === 'not_allowed' && T.outcome('pip', playing, { pip: true }, { kind: 'video', pip: true }) === ''
  && T.outcome('pip', { kind: 'audio' }, null, { kind: 'audio' }) === 'not_video' && T.outcome('pip', playing, null, playing) === 'unsupported'
  && T.outcome('jump', playing, { time: null }, playing) === 'no_mark' && T.outcome('forward', null, null, null) === 'no_media'
  && T.outcome('forward', playing, { time: 15 }, playing) === '' && T.outcome('faster', null, undefined, null) === '');

check('combo', T.combo({ code: 'KeyZ', shiftKey: true }) === 'Shift+KeyZ' && T.combo({ code: 'ShiftLeft', shiftKey: true }) === '');
check('label', T.label('Shift+KeyZ') === '⇧Z' && T.label('') === '—' && T.label('Meta+ArrowLeft') === '⌘←');
check('fmt', T.fmt(1.5) === '1.5×' && T.fmt(2) === '2×' && T.fmt(1.2500001) === '1.25×');

return JSON.stringify(results);
