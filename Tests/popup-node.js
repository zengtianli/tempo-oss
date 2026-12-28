// The panel's own script (popup.js with shared.js and shim.js) on the few DOM calls it makes, for what a
// layout-free check can tell: node Tests/popup-node.js. Prints each check; exits 1 when one fails.
const fs = require('fs');
const path = require('path');
const root = path.join(__dirname, '..');
const elements = {};
const $ = (id) => (elements[id] = elements[id] || new Element());
class Element {
  constructor() { this.children = []; this.dataset = {}; this.handlers = {}; this.value = ''; this.hidden = false; this.classList = { toggle() {} }; }
  addEventListener(type, f) { (this.handlers[type] = this.handlers[type] || []).push(f); }
  async fire(type) { for (const f of this.handlers[type] || []) await f({ target: this }); }
  append(...items) { this.children.push(...items); }
  appendChild(item) { this.children.push(item); }
  setAttribute() {}
  querySelectorAll() { return this.children.filter((c) => c.dataset.action); }
  select() {}
  focus() { document.activeElement = this; }
}
const document = new Element();
Object.assign(document, { documentElement: {}, body: new Element(), activeElement: null, createElement: () => new Element(),
  getElementById: $, querySelectorAll: () => [] });
Object.defineProperty(globalThis, 'document', { value: document });
Object.defineProperty(globalThis, 'navigator', { value: {}, configurable: true });
globalThis.CustomEvent = class {};
globalThis.__tempoMessages = JSON.parse(fs.readFileSync(path.join(root, 'Extension/Resources/_locales/en/messages.json'), 'utf8'));
document.dispatchEvent = () => {};
for (const f of ['Tests/shim.js', 'Extension/Resources/shared.js', 'Extension/Resources/popup.js']) (0, eval)(fs.readFileSync(path.join(root, f), 'utf8'));

let failed = 0;
const check = (name, ok, detail) => { if (!ok) failed++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : ' ' + JSON.stringify(detail)}`); };
const stored = () => browser.storage.local.get(null);
const type = async (id, value) => { $(id).focus(); $(id).value = value; await $(id).fire('change'); };
const paste = async (value) => { $('io').hidden = false; $('io').value = JSON.stringify(value); await $('import').fire('click'); return $('note').textContent; };

(async () => {
  await new Promise((r) => setTimeout(r, 20));
  for (const [id, typed, effective] of [['step', '5', 1], ['seek', '1000', 600], ['step', '', 0.1], ['seek', '', 10]]) {
    await type(id, typed);
    check(`${id} "${typed}" and Return: the field and the store show ${effective}`, Number($(id).value) === effective && (await stored())[id] === effective, [$(id).value, await stored()]);
  }
  await browser.storage.local.set({ speed: 2, remote: true, rules: { 'a.com': 3 } });
  const before = JSON.stringify(await stored());
  const refused = await paste({ hello: 1 });
  check('an object without a Tempo setting is refused and changes nothing', /not valid/.test(refused) && JSON.stringify(await stored()) === before, [refused, await stored()]);
  const taken = await paste({ version: 1, product: 'cyou.tianli.tempo', values: { 'file.0.speed': 2.5, 'file.0.rules': { 'b.com': 3 } } });
  const now = await stored();
  check('a full backup is restored', /imported/.test(taken) && now.speed === 2.5 && now.rules['b.com'] === 3 && now.remote === true, [taken, now]);
  let cleared = 0;
  browser.storage.local.clear = async () => { cleared++; };
  await $('defaults').fire('click');
  check('one click on restore defaults only asks', (await stored()).speed === 2.5, await stored());
  await $('defaults').fire('click');
  const reset = await stored();
  check('the second click writes every default into the same store', cleared === 0 && JSON.stringify(Tempo.normalize({})) === JSON.stringify(Tempo.normalize(reset))
    && Object.keys(Tempo.normalize({})).every((k) => k in reset), [cleared, reset]);
  process.exit(failed ? 1 : 0);
})();
