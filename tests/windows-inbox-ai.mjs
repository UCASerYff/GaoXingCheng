import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const [exe, evidencePath, python = 'python'] = process.argv.slice(2);
assert(exe, 'Pass the built or installed GaoXingCheng.exe.');
const application = resolve(exe);
const root = await mkdtemp(join(tmpdir(), 'GaoXingCheng-inbox-test-'));
const data = join(root, 'library');
const children = [];
const sockets = [];
const sourceFile = name => fileURLToPath(new URL(name, import.meta.url));
const env = { ...process.env, TMP: root, TEMP: root,
  WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: '--remote-debugging-port=0 --disable-background-networking' };

async function retry(fn, description, timeout = 38000) {
  const until = Date.now() + timeout;
  let error;
  do {
    try {
      const result = await fn();
      if (result) return result;
    } catch (failure) { error = failure; }
    await delay(110);
  } while (Date.now() < until);
  throw new Error(description, { cause: error });
}

function shell(method, extra = []) {
  return JSON.parse(execFileSync(python, ['-B', sourceFile('./windows-shell-probe.py'), data, method, ...extra],
    { encoding: 'utf8', windowsHide: true }) || '{}');
}

function start(route) {
  const options = ['--data-dir', data];
  if (route) options.push(route);
  const child = spawn(application, options, { env, windowsHide: true, stdio: 'ignore' });
  children.push(child);
  child.on('error', console.error);
  return child;
}

async function connect() {
  const target = await retry(async () => {
    for (const entry of await readdir(root)) {
      if (!entry.startsWith('GaoXingCheng-desktop-')) continue;
      try {
        const active = await readFile(join(root, entry, 'webview', 'EBWebView', 'DevToolsActivePort'), 'utf8');
        const [port] = active.split('\n');
        const response = await fetch('http://127.0.0.1:' + port + '/json/list', { signal: AbortSignal.timeout(700) });
        const selected = (await response.json()).find(page => page.type === 'page' && page.url.endsWith('/app/index.html'));
        if (selected) return selected;
      } catch { /* WebView2 publishes its debugging port after creating the profile. */ }
    }
  }, 'Packaged WebView2 did not open app/index.html.');
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  sockets.push(socket);
  await once(socket, 'open');
  const callbacks = new Map();
  const events = new Map();
  let id = 0;
  socket.addEventListener('message', event => {
    const packet = JSON.parse(event.data);
    const eventListener = events.get(packet.method);
    if (eventListener) {
      events.delete(packet.method);
      clearTimeout(eventListener.timer);
      eventListener.resolve(packet.params);
    }
    const call = callbacks.get(packet.id);
    if (!call) return;
    callbacks.delete(packet.id);
    clearTimeout(call.timer);
    if (packet.error) call.reject(new Error(packet.error.message));
    else call.resolve(packet.result);
  });
  function send(method, params = {}) {
    return new Promise((resolve, reject) => {
      const packetId = ++id;
      const timer = setTimeout(() => { callbacks.delete(packetId); reject(new Error(method)); }, 12000);
      callbacks.set(packetId, { timer, resolve, reject });
      socket.send(JSON.stringify({ id: packetId, method, params }));
    });
  }
  async function evaluate(expression) {
    const result = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
    return result.result.value;
  }
  function nextEvent(method) {
    return new Promise((resolve, reject) => {
      assert(!events.has(method), 'Already waiting for ' + method);
      const timer = setTimeout(() => {
        events.delete(method);
        reject(new Error('WebView2 did not emit ' + method));
      }, 10000);
      events.set(method, { timer, resolve });
    });
  }
  return { socket, send, evaluate, nextEvent };
}

const publicURL = 'https://example.com/';
const provider = 'https://api.openai.com/v1/chat/completions';
const fakeKey = 'test-only-gaoxingcheng-key-no-service';
const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=';
const clip = sourceFile('./fixtures/synthetic-import.webm');
const q = selector => 'document.querySelector(' + JSON.stringify(selector) + ')';
const form = '[data-inbox-form=ai]';
const preview = '.inbox-materials';

try {
  const image = join(root, '合成票据.png');
  await writeFile(image, Buffer.from(png, 'base64'));
  start();
  const { send, evaluate, nextEvent } = await connect();
  const element = selector => retry(() => evaluate('Boolean(' + q(selector) + ')'), 'Missing ' + selector);
  const text = (target, value) => retry(() => evaluate(q(target) + '?.textContent.includes(' + JSON.stringify(value) + ')'),
    'Missing ' + value + ' in ' + target, 48000);
  const click = async target => {
    await element(target);
    await evaluate(q(target) + '.click()');
  };
  const fill = async (target, value) => {
    await element(target);
    await evaluate('(() => { const x = ' + q(target) + '; x.value = ' + JSON.stringify(value) +
      '; x.dispatchEvent(new Event("input", {bubbles:true})); x.dispatchEvent(new Event("change", {bubbles:true})); })()');
  };
  const readBytes = () => readFile(join(data, 'library.json'));
  const readLibrary = async () => JSON.parse(await readBytes());
  const answered = [];
  const confirm = async (button, message, accept, name) => {
    await element(button);
    const [dialog] = await Promise.all([
      nextEvent('Page.javascriptDialogOpening'),
      evaluate('setTimeout(() => ' + q(button) + '.click(), 0); true'),
    ]);
    try {
      assert.equal(dialog.type, 'confirm');
      assert.match(dialog.message, message);
    } catch (error) {
      await send('Page.handleJavaScriptDialog', { accept: false });
      throw error;
    }
    await send('Page.handleJavaScriptDialog', { accept });
    answered.push({ name, accepted: accept });
  };
  const save = async () => {
    await click('#editor button[type=submit]');
    await retry(() => evaluate('!document.querySelector("#dialog")?.open'), 'Editor save did not finish.');
  };
  const attach = async file => {
    await element('input[data-inbox-file=ai]');
    const dom = await send('DOM.getDocument');
    const field = await send('DOM.querySelector', { nodeId: dom.root.nodeId, selector: 'input[data-inbox-file=ai]' });
    assert(field.nodeId, 'File control was missing.');
    await send('DOM.setFileInputFiles', { nodeId: field.nodeId, files: [file] });
    await text(form, file.split(/[\\/]/).at(-1));
  };
  const prepare = () => click(form + ' button[type=submit]');
  const extracts = () => evaluate('window.__AIProbe.extracts');
  const pictures = () => retry(() => evaluate(`(() => {
    const imgs = Array.from(document.querySelectorAll('.inbox-materials img'));
    return imgs.length && imgs.every(img => img.naturalWidth > 0) && imgs.length;
  })()`), 'The WebView did not render the selected file.');

  await retry(() => evaluate('Boolean(window.pywebview?.api?.dispatch)'), 'Actual native bridge was not ready.');
  await send('Page.enable');
  // Substitute the paid provider and inject a single local write failure. Other operations stay native.
  await evaluate(`(() => {
    const probe = window.__AIProbe = { extracts: 0, status: null, latest: null, model: 'public' };
    const dispatch = window.pywebview.api.dispatch;
    window.gaoNative = async (method, args) => {
      if (method === 'aiExtract') {
        probe.extracts++;
        if (probe.model === 'failure') throw new Error('OpenAI 提取请求超时。');
        if (probe.model === 'hold') await new Promise(resolve => { probe.finish = resolve; });
        return {
          drafts: [{
            title: '合成公开订单', kind: 'transit', date: '2027-01-06',
            startTime: '22:10', endDate: '2027-01-07', endTime: '01:10', zone: '',
            endZone: 'Asia/Tokyo', origin: '上海虹桥', destination: '接驳站',
            confirmation: 'SYN-029', source: probe.latest.label,
          }],
          warnings: ['第 1 项有不合格式的字段，已留空待核对。'],
        };
      }
      if (method === 'write' && probe.failNextWrite) {
        probe.failNextWrite = false;
        throw new Error('合成资料写入失败');
      }
      const result = await dispatch(method, args);
      if (!result.ok) throw new Error(result.error);
      if (method === 'aiStatus') probe.status = result.value;
      if (method === 'aiPrepare') probe.latest = result.value;
      return result.value;
    };
  })()`);

  await click('button[data-page=inbox]');
  await text('#content', '行程收件箱');
  await click('[data-action=inbox-settings]');
  await fill('#f-key', fakeKey);
  await fill('#f-model', 'gpt-5.4-mini');
  await save();
  const credentials = join(root, '.library-gaoxingcheng-ai');
  const profile = (await readdir(credentials)).find(file => file.endsWith('.dpapi'));
  assert(profile, 'Isolated DPAPI credential file was missing.');
  assert(!(await readFile(join(credentials, profile))).includes(Buffer.from(fakeKey)));
  assert(!(await readFile(join(data, 'library.json'), 'utf8')).includes(fakeKey));

  await fill('#inbox-ai-value', 'http://127.0.0.1/private');
  await prepare();
  await text('#toast', '公开网站');
  assert.equal(await extracts(), 0);

  await fill('#inbox-ai-value', publicURL);
  await prepare();
  await text(preview, 'Example Domain');
  await text(preview, provider);
  await text(preview, 'gpt-5.4-mini');
  assert.equal(await extracts(), 0);
  assert.equal((await readLibrary()).inbox?.length || 0, 0);
  assert(await evaluate('window.__AIProbe.status.configured && window.__AIProbe.status.maskedKey.length > 0'));
  assert(!(await evaluate('JSON.stringify(window.__AIProbe.status)')).includes(fakeKey));
  await evaluate('window.__AIProbe.model = "failure"');
  await click('[data-action=inbox-ai-send]');
  await text('#toast', '提取请求超时');
  await text(preview, 'Example Domain');
  assert.equal((await readLibrary()).inbox?.length || 0, 0);
  const beforeFailedSave = await readBytes();
  await evaluate('window.__AIProbe.model = "public"; window.__AIProbe.failNextWrite = true');
  await click('[data-action=inbox-ai-send]');
  await element('[data-action=inbox-ai-save-result]');
  assert.equal(await extracts(), 2);
  assert.deepEqual(await readBytes(), beforeFailedSave, 'A failed local write altered the library.');
  await click('[data-action=inbox-ai-save-result]');
  await text('.inbox-drafts', '合成公开订单');
  await text('.inbox-notices', '已留空待核对');
  assert.equal(await extracts(), 2, 'Retrying a saved model result sent it to the provider again.');
  assert.equal((await readLibrary()).trips.length, 0, 'AI result skipped the draft inbox.');
  await click('[data-action=inbox-review]');
  assert.equal(await evaluate(q('#f-zone') + '.value'), '');
  await fill('#f-title', '校对后的机场车次');
  await fill('#f-zone', 'Asia/Shanghai');
  await save();
  await text('.inbox-drafts', '校对后的机场车次');
  assert.equal((await readLibrary()).trips.length, 0);
  await click('[data-action=inbox-review]');
  await fill('#f-target', 'new');
  await fill('#f-newTitle', '合成审核行程');
  await save();
  await text('h1', '合成审核行程');
  let library = await readLibrary();
  assert.equal(library.trips[0].items[0].title, '校对后的机场车次');
  assert.equal(library.trips[0].items[0].zone, 'Asia/Shanghai');
  assert.equal(library.trips[0].items[0].endZone, 'Asia/Tokyo');
  assert.equal(library.inbox.length, 0);

  await click('button[data-page=inbox]');
  await fill('#inbox-ai-kind', 'image');
  await attach(image);
  await prepare();
  assert.equal(await pictures(), 1);
  assert.equal(await extracts(), 2, 'Preparing an image contacted the paid provider.');
  const imageStage = await evaluate('window.__AIProbe.latest.id');
  await click('[data-action=inbox-ai-cancel]');
  await element(form);
  assert.equal(await extracts(), 2);
  const rejected = await evaluate('window.pywebview.api.dispatch("aiExtract",{id:' + JSON.stringify(imageStage) + '})');
  assert.equal(rejected.ok, false, 'A canceled native stage remained eligible for sending.');
  assert.match(rejected.error, /过期或取消/);

  await fill('#inbox-ai-kind', 'video');
  await attach(clip);
  await prepare();
  const frames = await pictures();
  assert(frames >= 2 && frames <= 4, 'The local WebM should yield a bounded multi-frame preview.');
  await text(preview, '代表帧');
  assert.equal(await extracts(), 2);
  if (evidencePath) {
    const capture = await send('Page.captureScreenshot', { format: 'png' });
    await writeFile(resolve(evidencePath), Buffer.from(capture.data, 'base64'));
  }
  await evaluate('window.__AIProbe.model = "hold"');
  await click('[data-action=inbox-ai-send]');
  await retry(() => evaluate('Boolean(window.__AIProbe.finish)'), 'Simulated provider request did not start.');
  await click('[data-action=inbox-ai-cancel]');
  await element(form);
  await evaluate('window.__AIProbe.finish()');
  await delay(300);
  library = await readLibrary();
  assert.equal(library.inbox.length, 0, 'A canceled operation retained its late provider response.');
  assert.equal(library.trips.length, 1);
  assert(!(await readFile(join(data, 'library.json'), 'utf8')).includes(fakeKey));
  assert(!(await evaluate('document.body.innerText')).includes(fakeKey));

  await click('[data-action=inbox-settings]');
  const visionSwitch = '#editor input[name=vision]';
  await element(visionSwitch);
  assert(await evaluate(q(visionSwitch) + '.checked'));
  await click(visionSwitch);
  await save();
  const mixed = await evaluate(`(() => {
    const image = window.__AIProbe.latest.materials.find(row => row.kind === 'image').previewThumb;
    return window.gaoNative('aiPrepare', {
      id: crypto.randomUUID(), kind: 'video', source: '合成视频.webm', text: '可保留的原始字幕',
      images: [image],
    });
  })()`);
  assert.deepEqual(mixed.materials.map(row => row.kind), ['text']);
  assert.equal(mixed.materials[0].excerpt, '可保留的原始字幕');
  assert(mixed.warnings.some(warning => /文字/.test(warning)));
  await evaluate('window.gaoNative("aiCancel", { id: ' + JSON.stringify(mixed.id) + ' })');

  const tripId = library.trips[0].id;
  const addDraft = async (title, details) => {
    await fill('#inbox-manual', [title, details].filter(Boolean).join('\n'));
    await click('[data-inbox-form=text] button[type=submit]');
    await text('.inbox-drafts', title);
    const draft = (await readLibrary()).inbox.find(row => row.title === title);
    assert(draft, 'Pasted draft did not persist: ' + title);
    return draft;
  };
  const overlapping = await addDraft('与机场车次重叠的会议', '2027-01-06 22:20');
  await click('[data-action=inbox-review][data-id="' + overlapping.id + '"]');
  await fill('#f-zone', 'Asia/Shanghai');
  await fill('#f-endTime', '22:45');
  await fill('#f-target', tripId);
  const mergeButton = '#editor button[type=submit]';
  const beforeMerge = await readBytes();
  await confirm(mergeButton, /校对后的机场车次.*时间重叠/s, false, 'overlap');
  assert(await evaluate('document.querySelector("#dialog").open'));
  assert.deepEqual(await readBytes(), beforeMerge, 'Declining overlap changed the library.');
  await confirm(mergeButton, /校对后的机场车次.*时间重叠/s, true, 'overlap');
  await text('h1', '合成审核行程');
  library = await readLibrary();
  assert.equal(library.trips.find(trip => trip.id === tripId).items.length, 2);
  assert(library.trips.find(trip => trip.id === tripId).items.some(row => row.title === overlapping.title));
  assert(!library.inbox.some(row => row.id === overlapping.id));

  const addChecklist = async (name, group) => {
    await fill('.check-add input[name=text]', name);
    await fill('.check-add input[name=group]', group);
    await click('.check-add button[type=submit]');
    await retry(async () => (await readLibrary()).trips.find(trip => trip.id === tripId)
      .checklist.some(row => row.text === name && row.group === group), 'Checklist did not persist.');
  };
  const templateTitle = '验收用同名模板';
  const openTemplate = async () => {
    await click('[data-action=planner-template-open]');
    await fill('#f-templateTitle', templateTitle);
  };
  const templateButton = '[data-action=planner-template-save]';
  await addChecklist('办理证件', '准备');
  await openTemplate();
  await click(templateButton);
  await retry(() => evaluate('!document.querySelector("#dialog").open'), 'Initial template save did not finish.');
  const firstTemplate = (await readLibrary()).checklistTemplates.find(row => row.title === templateTitle);
  assert.deepEqual(firstTemplate.rows.map(row => [row.text, row.group]), [['办理证件', '准备']]);
  await addChecklist('核对会场地址', '会务');
  await openTemplate();
  const beforeTemplate = await readBytes();
  await confirm(templateButton, /替换同名模板.*验收用同名模板/s, false, 'template');
  assert(await evaluate('document.querySelector("#dialog").open'));
  assert.deepEqual(await readBytes(), beforeTemplate, 'Declining template replacement changed the library.');
  await confirm(templateButton, /替换同名模板.*验收用同名模板/s, true, 'template');
  await retry(() => evaluate('!document.querySelector("#dialog").open'), 'Replacement template save did not finish.');
  const replacements = (await readLibrary()).checklistTemplates.filter(row => row.title === templateTitle);
  assert.equal(replacements.length, 1);
  assert.equal(replacements[0].id, firstTemplate.id);
  assert.deepEqual(replacements[0].rows.map(row => [row.text, row.group]), [
    ['办理证件', '准备'], ['核对会场地址', '会务'],
  ]);

  await click('button[data-page=inbox]');
  const removable = await addDraft('取消与确认的删除草稿');
  const deleteButton = '[data-action=inbox-remove][data-id="' + removable.id + '"]';
  const beforeDelete = await readBytes();
  await confirm(deleteButton, /移除此草稿/, false, 'draft');
  await text('.inbox-drafts', removable.title);
  assert.deepEqual(await readBytes(), beforeDelete, 'Declining draft deletion changed the library.');
  await confirm(deleteButton, /移除此草稿/, true, 'draft');
  await retry(() => evaluate('!document.querySelector(' + JSON.stringify(deleteButton) + ')'), 'Deleted draft remained visible.');
  assert(!(await readLibrary()).inbox.some(row => row.id === removable.id));

  await click('[data-action=inbox-settings]');
  const clearButton = '[data-action=inbox-ai-clear]';
  const protectedKey = join(credentials, profile);
  const beforeClear = await readFile(protectedKey);
  await confirm(clearButton, /删除本应用保存的 OpenAI API Key/, false, 'credential');
  assert(await evaluate('document.querySelector("#dialog").open'));
  assert.deepEqual(await readFile(protectedKey), beforeClear, 'Declining key clear changed the DPAPI file.');
  assert((await evaluate('window.gaoNative("aiStatus",{})')).configured);
  await confirm(clearButton, /删除本应用保存的 OpenAI API Key/, true, 'credential');
  await retry(() => evaluate('!document.querySelector("#dialog").open'), 'Credential clear did not close settings.');
  const cleared = await evaluate('window.gaoNative("aiStatus",{})');
  assert.equal(cleared.configured, false);
  assert.equal(cleared.maskedKey, '');
  assert.equal(cleared.model, 'gpt-5.4-mini');
  assert.equal(cleared.vision, false);
  const preferencesOnly = await readFile(protectedKey);
  assert(!preferencesOnly.equals(beforeClear));
  assert(!preferencesOnly.includes(Buffer.from(fakeKey)));
  await click('[data-action=inbox-settings]');
  await retry(() => evaluate('document.querySelector("#dialog").open && ' +
    '!document.querySelector("[data-action=inbox-ai-clear]")'), 'Cleared settings did not reopen without the delete action.');
  await click('[data-action=close-dialog]');

  console.log(JSON.stringify({
    realWindowsWebView2: true, publicHTTPS: publicURL, privateAddressRejected: true, localImages: 1,
    localVideoFrames: frames, dpapiMasked: true, consentPreviewWithoutModel: true, modelResponse: 'synthetic',
    networkFailureRetried: true, invalidZoneRequiresEdit: true, explicitMerge: true, activeAndPreparedCancellation: true,
    nativeConfirmations: answered, declinedWritesByteIdentical: true, protectedPreferencesPreserved: true,
    noResendAfterSaveFailure: true, mixedMediaFallbackToText: true,
  }));
} finally {
  for (const socket of sockets) if (socket.readyState === WebSocket.OPEN) socket.close();
  for (const child of children) if (child.exitCode === null) {
    try { shell('exit'); } catch { /* The process may have already exited. */ }
    await Promise.race([once(child, 'exit'), delay(1500)]);
    if (child.exitCode === null) child.kill();
  }
  assert(root.startsWith(join(tmpdir(), 'GaoXingCheng-inbox-test-')));
  await rm(root, { recursive: true, force: true, maxRetries: 20, retryDelay: 180 });
}
