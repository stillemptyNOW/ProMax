import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import test from 'node:test';
import vm from 'node:vm';

const root = resolve('server/web-push');
const core = readFileSync(resolve(root, 'push-core.js'), 'utf8');
function context(extra = {}) {
  const value = vm.createContext({URL, URLSearchParams, Uint8Array, atob, Response, AbortController, setTimeout, clearTimeout, ...extra});
  vm.runInContext(core, value);
  return value;
}
test('MAX VAPID key is a 65-byte uncompressed P-256 public key', () => {
  const bytes = context().ProMaxPush.keyBytes();
  assert.equal(bytes.length, 65);
  assert.equal(bytes[0], 4);
});
test('subscription links use the ProMax scheme and preserve escaped keys', () => {
  const value = {endpoint: 'https://web.push.apple.com/synthetic?x=1&y=2', keys: {p256dh: 'synthetic-public', auth: 'synthetic-auth'}};
  const link = new URL(context().ProMaxPush.subscriptionLink({toJSON: () => value}));
  assert.equal(link.protocol, 'promax:');
  assert.equal(link.hostname, 'webpush');
  assert.equal(link.searchParams.get('endpoint'), value.endpoint);
  assert.equal(link.searchParams.get('auth'), value.keys.auth);
});
test('notification routes preserve group, user and incoming call targets', () => {
  const {openLink} = context().ProMaxPush;
  assert.equal(openLink('/messages/c101'), 'promax://open?chatId=-101');
  assert.equal(openLink('/messages/-101'), 'promax://open?chatId=-101');
  assert.equal(openLink('https://web.max.ru/messages/202'), 'promax://open?userId=202');
  assert.equal(openLink('/inbound-call/303/synthetic'), 'promax://open?callerId=303');
  assert.equal(openLink('javascript:alert(1)'), 'promax://open');
});
function worker(prefix = '/') {
  const handlers = new Map();
  const stores = new Map();
  const notifications = [];
  const opened = [];
  const reports = [];
  const caches = {
    async open(name) {
      if (!stores.has(name)) stores.set(name, new Map());
      const store = stores.get(name);
      return {async addAll() {}, async match(key) {return store.get(key)?.clone();},
        async delete(key) {return store.delete(key);},
        async put(key, value) {store.set(key, value.clone());}};
    },
    async keys() {return [...stores.keys()];},
    async delete(name) {return stores.delete(name);},
  };
  const self = {location: {origin: 'https://push.example.test', href: `https://push.example.test${prefix}sw.js`},
    registration: {async showNotification(title, options) {notifications.push({title, options});},
      pushManager: {async subscribe() {throw new Error('Synthetic subscription failure');}}},
    clients: {async matchAll() {return [];}, async openWindow(url) {opened.push(url);}, async claim() {}},
    addEventListener(name, action) {handlers.set(name, action);}, async skipWaiting() {}};
  const value = context({self, caches, importScripts() {}, async fetch(url, options) {
    reports.push({url: url.toString(), options});
    return new Response(null, {status: 202});
  }});
  vm.runInContext(readFileSync(resolve(root, 'sw.js'), 'utf8'), value);
  async function dispatch(name, extra = {}) {
    let work;
    handlers.get(name)({waitUntil(promise) {work = promise;}, ...extra});
    await work;
  }
  return {dispatch, notifications, stores, opened, reports};
}

test('a remote push reports only its display result, after explicit opt-in', async () => {
  const value = worker('/notifications/');
  const push = {data: {json: () => ({body: 'Synthetic private text', url: '/messages/c101'})}};
  await value.dispatch('push', push);
  assert.equal(value.reports.length, 0);

  const changeConsent = enabled => value.dispatch('message', {
    data: {type: 'set-diagnostics', enabled},
    ports: [{postMessage(answer) {assert.equal(answer, enabled);}}],
  });
  await changeConsent(true);
  await value.dispatch('push', push);
  assert.equal(value.reports.length, 1);
  assert.equal(value.reports[0].url, 'https://push.example.test/v1/telemetry/operations');
  assert.equal(value.reports[0].options.credentials, 'omit');
  assert.deepEqual(JSON.parse(value.reports[0].options.body), {
    events: [{stage: 'webPushReceipt', outcome: 'success', platform: 'web', version: 'unknown'}],
  });

  await changeConsent(false);
  await value.dispatch('push', push);
  assert.equal(value.reports.length, 1);
});

test('notifications remain within their deployment subpath', async () => {
  const value = worker('/notifications/');
  await value.dispatch('push');
  assert.equal(value.notifications[0].options.icon, '/notifications/icons/icon-1024.png');
  await value.dispatch('notificationclick', {notification: {close() {}, data: {url: '/messages/202'}}});
  assert.equal(new URL(value.opened[0], 'https://push.example.test').pathname, '/notifications/open.html');
});
test('a malformed remote payload still produces a visible notification and a receipt', async () => {
  const value = worker();
  await value.dispatch('push', {data: {json() {throw new Error('Synthetic malformed payload');}}});
  assert.equal(value.notifications.length, 1);
  assert.equal(value.notifications[0].title, 'ProMax');
  const receipt = await [...value.stores.get('promax-push-status-v1').values()][0].json();
  assert.ok(Number.isFinite(Date.parse(receipt.receivedAt)));
  assert.deepEqual(Object.keys(receipt), ['receivedAt']);
});
test('remote title and body are displayed without persisting message text', async () => {
  const value = worker();
  await value.dispatch('push', {data: {json: () => ({title: 'Synthetic sender', body: 'Synthetic private text', url: '/messages/c101'})}});
  assert.equal(value.notifications[0].options.body, 'Synthetic private text');
  const receipt = await [...value.stores.get('promax-push-status-v1').values()][0].text();
  assert.ok(!receipt.includes('Synthetic private text'));
});
test('notification clicks open a same-origin page with a generated native target', async () => {
  const value = worker();
  await value.dispatch('notificationclick', {notification: {close() {}, data: {url: '/messages/202'}}});
  const opened = new URL(value.opened[0], 'https://push.example.test');
  assert.equal(opened.origin, 'https://push.example.test');
  assert.equal(opened.searchParams.get('to'), 'promax://open?userId=202');
});
test('a subscription change clears old receipt and requests relinking even when renewal fails', async () => {
  const value = worker();
  await value.dispatch('push');
  await value.dispatch('pushsubscriptionchange');
  assert.ok(!value.stores.has('promax-push-status-v1'));
  assert.match(value.notifications.at(-1).options.body, /заново/);
});
function webApp({existing, ready, installing} = {}) {
  const elements = new Map();
  function element(id) {
    if (!elements.has(id)) elements.set(id, {hidden: true, textContent: '', handlers: {},
      addEventListener(name, action) {this.handlers[name] = action;}});
    return elements.get(id);
  }
  const local = [];
  class Channel {
    constructor() {
      this.port1 = {close() {}, onmessage: null};
      this.port2 = {close() {}, postMessage: data => this.port1.onmessage?.({data})};
    }
  }
  let subscription = existing ?? {toJSON: () => ({endpoint: 'https://web.push.apple.com/synthetic', keys: {p256dh: 'synthetic-public', auth: 'synthetic-auth'}})};
  const active = {state: 'activated', postMessage(_, ports) {ports[0].postMessage(null);}};
  const registration = {active: installing ? null : active, installing,
    pushManager: {async getSubscription() {return subscription;}},
    async showNotification(title, options) {local.push({title, options});}};
  const location = {href: 'https://push.example.test'};
  const value = context({MessageChannel: Channel, location,
    Notification: {permission: 'granted'}, matchMedia: () => ({matches: true}),
    navigator: {standalone: true, serviceWorker: {async register() {return registration;}, ready: Promise.resolve(ready ?? registration), addEventListener() {}}},
    PushManager: {}, document: {getElementById: element, addEventListener() {}}});
  vm.runInContext(readFileSync(resolve(root, 'app.js'), 'utf8'), value);
  return {element, local, location, value, activate() {registration.active = active;}, clearSubscription() {subscription = null;}};
}

test('setup uses the registered notification worker rather than an older root worker', async () => {
  let wrongWorkerRead = false;
  const ready = {pushManager: {async getSubscription() {wrongWorkerRead = true; return null;}}};
  const {element, value} = webApp({ready});
  await value.safeRefresh();
  assert.equal(wrongWorkerRead, false);
  assert.equal(element('link').hidden, false);
});

test('setup waits for its worker to activate and detaches the listener', async () => {
  let stateChange;
  const installing = {state: 'installing',
    addEventListener(_, listener) {stateChange = listener;},
    removeEventListener(_, listener) {if (stateChange === listener) stateChange = null;}};
  const app = webApp({installing});
  const checking = app.value.safeRefresh();
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(app.element('link').hidden, true);
  app.activate();
  installing.state = 'activated';
  stateChange();
  await checking;
  assert.equal(app.element('link').hidden, false);
  assert.equal(stateChange, null);
});

test('an expired or old-key subscription has to be replaced before linking', async () => {
  for (const metadata of [{expirationTime: 1}, {options: {applicationServerKey: Uint8Array.of(4, 17).buffer}}]) {
    let replaced = false;
    const app = webApp({existing: {...metadata, async unsubscribe() {replaced = true; app.clearSubscription(); return true;}}});
    await app.value.safeRefresh();
    assert.equal(app.element('repair').hidden, false);
    assert.equal(app.element('link').hidden, true);
    app.element('btn-repair').handlers.click();
    await new Promise(resolve => setTimeout(resolve, 10));
    assert.equal(replaced, true);
    assert.equal(app.element('subscribe').hidden, false);
  }
});

test('opening ProMax and a local test never claim a remote push was received', async () => {
  const {element, local, location, value} = webApp();
  await value.safeRefresh();
  element('btn-link').handlers.click();
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.match(location.href, /^promax:\/\/webpush\?/);
  assert.equal(element('link').hidden, false);
  assert.match(element('remote-status').textContent, /ещё не проверена/);
  Object.defineProperty(location, 'href', {set() {throw new Error('Synthetic open failure');}});
  await element('btn-link').handlers.click();
  assert.equal(element('link').hidden, false);
  assert.equal(element('failed').hidden, true);
  assert.match(element('link-result').textContent, /скопируйте ссылку/i);
  element('btn-copy').handlers.click();
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(element('link').hidden, false);
  assert.match(element('link-result').textContent, /не удалось скопировать/i);
  element('btn-test').handlers.click();
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(local.length, 1);
  assert.match(local[0].options.body, /не проверяется/);
  assert.match(element('remote-status').textContent, /ещё не проверена/);
});
