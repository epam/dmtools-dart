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

function bridgeReply(url) {
  return {ok: true, status: url.endsWith('/v1/next') ? 204 : 200};
}

/**
 * Runs the panel script the way Figma does: on a `data:` URL, where any access to
 * `localStorage` throws SecurityError. `storage` overrides that when provided.
 */
function loadPanel({storage, fetch = bridgeReply} = {}) {
  const elements = new Map();
  const timers = new Map();
  const requests = [];
  const posted = [];
  let timerId = 0;
  const getElementById = (id) => {
    if (!elements.has(id)) {
      elements.set(id, {
        id, value: '', textContent: id === 'connect' ? 'Connect' : '', onclick: null,
      });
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
    fetch: async (url, options) => {
      requests.push({url, ...options});
      return fetch(url, options);
    },
    AbortController,
    setInterval: (callback) => {
      timers.set(++timerId, callback);
      return timerId;
    },
    clearInterval: (id) => timers.delete(id),
    parent: {postMessage: ({pluginMessage}) => posted.push(pluginMessage)},
    window: {},
    console,
  };
  vm.runInNewContext(inlineScript(), context, {filename: 'ui.html<script>'});
  const click = async () => {
    await getElementById('connect').onclick();
    // Let an immediately resolved first poll settle before driving the timer.
    await new Promise(setImmediate);
  };
  const complete = (message) => context.window.onmessage({data: {pluginMessage: message}});
  return {getElementById, timers, requests, posted, click, complete};
}

test('panel script survives a localStorage that throws (Figma data: URL)', () => {
  const {getElementById} = loadPanel();
  // The bug: the script threw on load, so the Connect button was never wired.
  assert.equal(typeof getElementById('connect').onclick, 'function', 'Connect handler must be attached');
  assert.equal(getElementById('baseUrl').value, 'http://localhost:39518');
});

test('panel script connects with the default URL when storage is unavailable', async () => {
  const {getElementById, click} = loadPanel();
  await click();
  assert.equal(getElementById('connect').textContent, 'Disconnect');
  assert.match(getElementById('status').textContent, /^Connected\./);
});

test('manual disconnect stops polling and ignores an old poll after reconnect', async () => {
  let delayPoll = false;
  let finishPoll;
  const {getElementById, timers, requests, posted, click} = loadPanel({
    fetch(url) {
      if (delayPoll && url.endsWith('/v1/next')) {
        return new Promise((resolve) => { finishPoll = resolve; });
      }
      return bridgeReply(url);
    },
  });
  const button = getElementById('connect');
  await click();
  delayPoll = true;
  const poll = timers.values().next().value;
  const inFlight = poll();
  await click();
  assert.equal(timers.size, 0);
  assert.equal(requests.at(-1).signal.aborted, true);
  assert.equal(button.textContent, 'Connect');
  assert.match(getElementById('status').textContent, /^Disconnected/);

  delayPoll = false;
  await click();
  finishPoll({status: 200, json: async () => ({requestId: 'old-command'})});
  await inFlight;
  assert.equal(timers.size, 1);
  assert.equal(button.textContent, 'Disconnect');
  assert.match(getElementById('status').textContent, /^Connected\./);
  assert.equal(posted.length, 0);
  const count = requests.length;
  await poll();
  assert.equal(requests.length, count);
});

test('bridge shutdown shows a disconnect message and allows reconnecting', async () => {
  let stopped = false;
  const {getElementById, timers, click} = loadPanel({
    fetch(url) {
      if (stopped) throw new Error('Failed to fetch');
      return bridgeReply(url);
    },
  });
  const button = getElementById('connect');
  await click();
  stopped = true;
  await timers.values().next().value();
  assert.equal(button.textContent, 'Connect');
  assert.match(getElementById('status').textContent, /^Disconnected: Failed to fetch/);
  assert.equal(timers.size, 0);

  stopped = false;
  await click();
  assert.equal(button.textContent, 'Disconnect');
  assert.equal(timers.size, 1);
});

test('failure reporting an action result also returns the panel to Connect', async () => {
  let queued = false;
  const {getElementById, timers, click, complete} = loadPanel({
    fetch(url) {
      if (queued && url.endsWith('/v1/next')) {
        return {status: 200, json: async () => ({requestId: 'batch-1'})};
      }
      if (url.endsWith('/v1/complete')) return {ok: false, status: 503};
      return bridgeReply(url);
    },
  });
  const button = getElementById('connect');
  await click();
  queued = true;
  await timers.values().next().value();
  await complete({type: 'completed', requestId: 'batch-1', success: true, results: []});
  assert.equal(button.textContent, 'Connect');
  assert.match(getElementById('status').textContent, /^Disconnected: could not report result.*HTTP 503/);
  assert.equal(timers.size, 0);
});

test('an edit already dispatched reports to its original bridge after reconnect', async () => {
  let queued = false;
  const {getElementById, timers, requests, posted, click, complete} = loadPanel({
    fetch(url) {
      if (queued && url.endsWith('/v1/next')) {
        queued = false;
        return {status: 200, json: async () => ({requestId: 'batch-1'})};
      }
      return bridgeReply(url);
    },
  });
  await click();
  queued = true;
  await timers.values().next().value();
  assert.equal(posted[0].command.requestId, 'batch-1');
  await click();
  getElementById('baseUrl').value = 'http://bridge.example:39518';
  await click();
  await complete({type: 'completed', requestId: 'batch-1', success: true, results: []});
  assert.equal(requests.find(({method}) => method === 'POST').url, 'http://localhost:39518/v1/complete');
  assert.equal(requests.at(-1).url, 'http://bridge.example:39518/v1/next');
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
