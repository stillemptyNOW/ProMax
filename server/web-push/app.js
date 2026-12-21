const stages = ['loading', 'install', 'unsupported', 'denied', 'permission', 'subscribe', 'repair', 'link', 'failed'];
let registration;
let registrationRequest;
let subscription;
function show(stage) {
  for (const name of stages) document.getElementById(name).hidden = name !== stage;
  document.getElementById('status').hidden = stage !== 'link';
}
function standalone() {
  return navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;
}
function timeout(promise, milliseconds, message) {
  let timer;
  return Promise.race([promise, new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(message)), milliseconds);
  })]).finally(() => clearTimeout(timer));
}
async function registerWorker() {
  const unavailable = 'Не удалось запустить службу уведомлений. Проверьте интернет и откройте приложение заново.';
  const registered = await timeout(navigator.serviceWorker.register('sw.js', {updateViaCache: 'none'}), 15000, unavailable);
  if (registered.active?.state === 'activated') return registered;
  const worker = registered.installing ?? registered.waiting ?? registered.active;
  if (!worker) throw new Error(unavailable);
  let onStateChange;
  try {
    await timeout(new Promise((resolve, reject) => {
      onStateChange = () => {
        if (worker.state === 'activated') resolve();
        if (worker.state === 'redundant') reject(new Error(unavailable));
      };
      worker.addEventListener('statechange', onStateChange);
      onStateChange();
    }), 15000, unavailable);
    return registered;
  } finally {
    worker.removeEventListener('statechange', onStateChange);
  }
}
function subscriptionNeedsRepair(current) {
  if (current.expirationTime != null && current.expirationTime <= Date.now()) return true;
  const key = current.options?.applicationServerKey;
  if (!key) return false;
  const actual = new Uint8Array(key);
  const expected = ProMaxPush.keyBytes();
  return actual.length !== expected.length || actual.some((byte, index) => byte !== expected[index]);
}
function failure(error) {
  document.getElementById('error-detail').textContent = `${error?.name || 'Ошибка'}: ${error?.message || 'Повторите с включённым интернетом.'}\nРазрешение: ${globalThis.Notification?.permission || 'недоступно'}\nС экрана «Домой»: ${standalone() ? 'да' : 'нет'}`;
  show('failed');
}
function displayReceipt(value) {
  const date = value?.receivedAt ? new Date(value.receivedAt) : null;
  document.getElementById('remote-status').textContent = date && Number.isFinite(date.getTime())
    ? `Удалённый push получен ${date.toLocaleString('ru-RU')}.`
    : 'Удалённая доставка ещё не проверена. Подтверждение регистрации смотрите в ProMax.';
}
async function workerRequest(message) {
  if (!registration?.active) return null;
  const channel = new MessageChannel();
  try {
    const response = new Promise(resolve => { channel.port1.onmessage = event => resolve(event.data); });
    registration.active.postMessage(message, [channel.port2]);
    return await timeout(response, 2000, 'Проверка доставки пока недоступна.');
  } catch { return null; }
  finally { channel.port1.close(); channel.port2.close(); }
}
const diagnostics = document.getElementById('diagnostics');
const diagnosticsState = document.getElementById('diagnostics-state');
let savingDiagnostics = false;
diagnostics.addEventListener('change', async () => {
  savingDiagnostics = true;
  diagnostics.disabled = true;
  const enabled = diagnostics.checked;
  const saved = await workerRequest({type: 'set-diagnostics', enabled});
  diagnostics.checked = saved === null ? !enabled : saved;
  diagnosticsState.textContent = saved === null ? 'Не удалось сохранить настройку. Попробуйте ещё раз.' : '';
  diagnostics.disabled = false;
  savingDiagnostics = false;
});
async function refresh() {
  if (!standalone()) return show('install');
  if (!('serviceWorker' in navigator) || !('PushManager' in globalThis) || !('Notification' in globalThis)) return show('unsupported');
  if (!registration) {
    registrationRequest ??= registerWorker().finally(() => { registrationRequest = null; });
    registration = await registrationRequest;
  }
  if (Notification.permission === 'denied') return show('denied');
  if (Notification.permission !== 'granted') return show('permission');
  subscription = await registration.pushManager.getSubscription();
  if (!subscription) return show('subscribe');
  if (subscriptionNeedsRepair(subscription)) return show('repair');
  document.getElementById('status-permission').textContent = 'Разрешено';
  document.getElementById('status-subscription').textContent = 'Создана';
  show('link');
  const [receipt, enabled] = await Promise.all([
    workerRequest({type: 'get-receipt'}),
    workerRequest({type: 'get-diagnostics'}),
  ]);
  displayReceipt(receipt);
  if (!savingDiagnostics) {
    diagnostics.checked = enabled === true;
    diagnostics.disabled = enabled === null;
  }
}
async function safeRefresh() { try { await refresh(); } catch (error) { failure(error); } }
function button(id, action) {
  const element = document.getElementById(id);
  element.addEventListener('click', () => {
    element.disabled = true;
    try {
      Promise.resolve(action()).catch(failure).finally(() => element.disabled = false);
    } catch (error) { element.disabled = false; failure(error); }
  });
}
function openProMax() {
  const result = document.getElementById('link-result');
  try {
    if (!subscription) throw new Error('Сначала создайте подписку.');
    location.href = ProMaxPush.subscriptionLink(subscription);
    result.textContent = 'Завершите подключение в ProMax. Если приложение не открылось, скопируйте ссылку привязки.';
  } catch {
    result.textContent = 'Не удалось открыть ProMax. Скопируйте ссылку привязки и откройте её на этом iPhone.';
  }
}
button('btn-permission', () => Notification.requestPermission().then(safeRefresh));
button('btn-subscribe', () => {
  if (!registration) throw new Error('Дождитесь проверки приложения и повторите.');
  return timeout(registration.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: ProMaxPush.keyBytes()}), 20000,
    'iPhone не создал подписку. Проверьте интернет, версию iOS и запуск с экрана «Домой».').then(safeRefresh);
});
button('btn-repair', async () => {
  if (!subscription) return safeRefresh();
  await subscription.unsubscribe();
  await workerRequest({type: 'clear-receipt'});
  await safeRefresh();
});
button('btn-link', openProMax);
button('btn-copy', async () => {
  const result = document.getElementById('link-result');
  try {
    if (!subscription) throw new Error('Сначала создайте подписку.');
    await navigator.clipboard.writeText(ProMaxPush.subscriptionLink(subscription));
    result.textContent = 'Ссылка скопирована. Откройте её на этом iPhone с установленным ProMax.';
  } catch {
    result.textContent = 'Не удалось скопировать ссылку. Попробуйте открыть ProMax кнопкой выше.';
  }
});
button('btn-test', async () => {
  await registration.showNotification('ProMax', {body: 'Проверка показа на этом iPhone. Доставка из MAX этим тестом не проверяется.', data: {url: '/'}});
  document.getElementById('test-result').textContent = 'Местное уведомление показано. Теперь проверьте настоящее сообщение с другого аккаунта.';
});
button('btn-relink', openProMax);
for (const id of ['btn-retry', 'btn-refresh-denied']) button(id, safeRefresh);
navigator.serviceWorker?.addEventListener('message', event => {
  if (event.data?.type === 'remote-push') displayReceipt(event.data);
  if (event.data?.type === 'subscription-changed') safeRefresh();
});
document.addEventListener('visibilitychange', () => { if (!document.hidden) safeRefresh(); });
safeRefresh();
