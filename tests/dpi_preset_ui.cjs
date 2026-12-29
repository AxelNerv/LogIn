const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../luci-app-loghorizon/htdocs/luci-static/resources/view/loghorizon/section.js'), 'utf8');
const helper = source.slice(source.indexOf('function setDpiStrategyValue('), source.indexOf('\nfunction rejectStrategyValidation('));
const catalog = JSON.parse(fs.readFileSync(path.join(__dirname, '../loghorizon/files/usr/lib/dpi-presets.json'), 'utf8'));
const nodes = new Map();
const context = { Event, document: { getElementById: id => nodes.get(id) || null }, getOptionTextarea: () => null };
vm.createContext(context);
vm.runInContext(helper, context);
// Real LuCI Textarea lacks setValue(); input/change must still reach the form
// and the strategy annotations, without updating UCI before Save.
assert.deepEqual(
  catalog.presets.map((item) => item.id),
  [
    'login-youtube-mgts',
    'login-discord-mgts',
    'login-telegram-mgts',
    'login-youtube-zapret2',
    'login-discord-zapret2',
    'login-telegram-zapret2',
    'login-youtube-byedpi',
    'login-discord-byedpi',
    'login-telegram-byedpi',
  ],
);
assert.deepEqual(
  [...new Set(catalog.presets.map((item) => item.engine))].sort(),
  ['byedpi', 'zapret', 'zapret2'],
);
const discord = catalog.presets.find((item) => item.id === 'login-discord-mgts');
const voice = discord.strategy.split(' --new ').at(-1);
assert.ok(voice.includes('--dpi-desync-any-protocol=1'));
assert.ok(voice.includes('--dpi-desync-cutoff=d6'));
assert.ok(voice.includes('--dpi-desync-repeats=2'));
assert.ok(!voice.includes('--filter-l7='));

const tgZapret = catalog.presets.find((item) => item.id === 'login-telegram-mgts');
assert.ok(tgZapret.strategy.includes('--filter-tcp=80,443,5222'));
assert.ok(tgZapret.strategy.includes('--dpi-desync-any-protocol=1'));
assert.ok(tgZapret.strategy.includes('--dpi-desync-cutoff=d3'));

const tgZapret2 = catalog.presets.find((item) => item.id === 'login-telegram-zapret2');
assert.ok(tgZapret2.strategy.includes('--payload=mtproto_initial,unknown'));
assert.ok(tgZapret2.strategy.includes('--out-range=-d3'));

for (const preset of catalog.presets.filter((item) => item.engine === 'byedpi')) {
  assert.ok(preset.strategy.includes('--auto=t,r,a,s'));
}
for (const preset of catalog.presets) {
  const engine = preset.id;
  const events = [];
  const node = { nodeName: 'TEXTAREA', value: '', dispatchEvent: event => events.push(event.type) };
  nodes.set(`widget.${engine}`, node);
  assert.equal(context.setDpiStrategyValue({cbid: id => id}, engine, preset.strategy), true);
  assert.equal(node.value, preset.strategy);
  assert.deepEqual(events, ['input', 'change']);
}
assert.equal(context.setDpiStrategyValue({cbid: id => id}, 'missing', 'new'), false);
assert.equal(context.setDpiStrategyValue(null, 'zapret', 'new'), false);

// Regression: LuCI GridSection.renderMoreOptionsModal calls option.load()
// and renderWidget() BEFORE map.root is assigned (map.root === undefined).
// Calling opt.getUIElement() or map.findElement() then throws:
// TypeError: Cannot read properties of undefined (reading 'querySelectorAll').
const safeHelpers = source.slice(
  source.indexOf('function safeGetUIElement('),
  source.indexOf('\nfunction applyConflictState('),
);
const safeCtx = {};
vm.createContext(safeCtx);
vm.runInContext(safeHelpers, safeCtx);
const unmountedOption = {
  map: {
    root: undefined,
    findElement() {
      return this.root.querySelectorAll('*');
    },
  },
  getUIElement(sectionId) {
    return this.map.findElement('id', sectionId);
  },
};
assert.equal(safeCtx.safeGetUIElement(unmountedOption, 'youtube'), null);
assert.equal(safeCtx.safeFindMapElement(unmountedOption, 'id', 'youtube'), null);
const mountedOption = {
  map: {
    root: { querySelectorAll: () => ['el'] },
    findElement(attr, val) {
      return `${attr}:${val}`;
    },
  },
  getUIElement(sectionId) {
    return { id: sectionId, found: this.map.findElement('id', sectionId) };
  },
};
assert.deepEqual(safeCtx.safeGetUIElement(mountedOption, 'youtube'), {
  id: 'youtube',
  found: 'id:youtube',
});
assert.equal(
  source.includes('opt.getUIElement(sectionId)') &&
    !source.includes('safeGetUIElement(opt, sectionId)'),
  false,
  'refreshDpiPresetOption must use safeGetUIElement',
);
console.log('DPI preset textarea & modal map.root guard regression checks passed');
