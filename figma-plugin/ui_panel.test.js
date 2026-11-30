const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const uiHtml = fs.readFileSync(path.join(__dirname, 'ui.html'), 'utf8');
const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, 'manifest.json'), 'utf8'));

function inlineScript() {
  const match = uiHtml.match(/<script>([\s\S]*?)<\/script>/);
  assert.ok(match, 'ui.html must contain an inline <script>');
  return match[1];
}

/**
 * Runs the panel script the way Figma does: on a `data:` URL, where any access to
 * `localStorage` throws SecurityError. `storage` overrides that when provided.
 */
function loadPanel({storage} = {}) {
  const elements = new Map();
  const getElementById = (id) => {
    if (!elements.has(id)) {
      elements.set(id, {id, value: '', textContent: '', onclick: null});
    }
    return elements.get(id);
  };
  const throwingStorage = {
    getItem() { throw new DOMException('Storage is disabled inside \'data:\' URLs', 'SecurityError'); },
    setItem() { throw new DOMException('Storage is disabled inside \'data:\' URLs', 'SecurityError'); },
  };
  const context = {
    document: {getElementById},
    localStorage: storage || throwingStorage,
    fetch: async () => ({ok: true, status: 200}),
    setInterval: () => 0,
    clearInterval: () => {},
    window: {},
    console,
  };
  vm.runInNewContext(inlineScript(), context, {filename: 'ui.html<script>'});
  return {getElementById};
}

test('panel script survives a localStorage that throws (Figma data: URL)', () => {
  const {getElementById} = loadPanel();
  // The bug: the script threw on load, so the Connect button was never wired.
  assert.equal(typeof getElementById('connect').onclick, 'function', 'Connect handler must be attached');
  assert.equal(getElementById('baseUrl').value, 'http://localhost:39518');
});

test('panel script connects with the default URL when storage is unavailable', async () => {
  const {getElementById} = loadPanel();
  await getElementById('connect').onclick();
  assert.match(getElementById('status').textContent, /^Connected\./);
});

test('panel script reuses a persisted bridge URL when storage works', async () => {
  const store = new Map([['dmtoolsFigmaBridgeUrl', 'http://10.0.0.5:39518']]);
  const storage = {
    getItem: (key) => (store.has(key) ? store.get(key) : null),
    setItem: (key, value) => store.set(key, value),
  };
  const {getElementById} = loadPanel({storage});
  assert.equal(getElementById('baseUrl').value, 'http://10.0.0.5:39518');
  getElementById('baseUrl').value = 'http://10.0.0.6:39518/';
  await getElementById('connect').onclick();
  assert.equal(store.get('dmtoolsFigmaBridgeUrl'), 'http://10.0.0.6:39518');
  assert.match(getElementById('status').textContent, /^Connected\./);
});

test('manifest allow-lists only origins Figma accepts (no raw IP)', () => {
  for (const domain of manifest.networkAccess.devAllowedDomains) {
    assert.doesNotMatch(domain, /:\/\/\d+\.\d+\.\d+\.\d+/, `${domain} is rejected by Figma as "must be a valid URL"`);
  }
  assert.ok(manifest.networkAccess.devAllowedDomains.includes('http://localhost:39518'));
});
