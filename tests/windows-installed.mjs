import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, readFile, readdir, rm, unlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const [exe, evidencePath, python = 'python'] = process.argv.slice(2);
assert(exe, 'Pass the built or installed GaoXingCheng.exe.');
const application = resolve(exe);
const root = await mkdtemp(join(tmpdir(), 'GaoXingCheng-acceptance-'));
const data = join(root, 'library');
const old = join(root, 'rhythm');
const ticket = join(root, '车票.txt');
const exportPath = join(root, '离线行程.txt');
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
  const options = ['--data-dir', data, '--legacy-dir', old];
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
  let id = 0;
  socket.addEventListener('message', event => {
    const packet = JSON.parse(event.data);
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
  return { socket, send, evaluate };
}

let browser;
const query = selector => 'document.querySelector(' + JSON.stringify(selector) + ')';
const text = (selector, value) => retry(() => browser.evaluate(query(selector) + '?.textContent.includes(' + JSON.stringify(value) + ')'),
  'Missing text "' + value + '" in ' + selector);
const element = selector => retry(() => browser.evaluate('Boolean(' + query(selector) + ')'), 'Missing element ' + selector);
async function click(selector) {
  await element(selector);
  await browser.evaluate(query(selector) + '.click()');
}
async function fill(selector, value) {
  await element(selector);
  await browser.evaluate('(() => {const x=' + query(selector) + ';x.value=' + JSON.stringify(value) +
    ';x.dispatchEvent(new Event("input", {bubbles:true}));x.dispatchEvent(new Event("change", {bubbles:true}));})()');
}
const save = async () => {
  await click('#editor button[type=submit]');
  await retry(async () => {
    const failure = await browser.evaluate('document.querySelector(".form-error")?.textContent');
    if (failure) throw new Error(failure);
    return browser.evaluate('!document.querySelector("#dialog").open');
  }, 'Editor did not save.', 8500);
};
const probeDialog = path => retry(() => shell('file', [path]).filled, 'Native file picker did not accept selection.');
const fields = async rows => { for (const [key, value] of Object.entries(rows)) await fill('#f-' + key, value); };
const quickSearch = async (terms, title) => {
  await click('[data-action=search]');
  await fill('#search-input', terms);
  await text('#search-results', title);
  await click('#search-results button');
};

async function verifyPhoto(id, name, dimensions) {
  const record = JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).footprints.find(visit => visit.id === id);
  const attachment = record.attachments.find(photo => photo.name === name);
  const [sourceBytes, storedBytes] = await Promise.all([
    readFile(join(old, 'Photos', name)), readFile(join(data, 'attachments', attachment.sha256)),
  ]);
  assert.deepEqual(storedBytes, sourceBytes);
  assert.equal(createHash('sha256').update(storedBytes).digest('hex'), attachment.sha256);
  assert.equal(await browser.evaluate('(() => {const button = [...document.getElementById(' +
    JSON.stringify('anchor-' + id) + ').querySelectorAll("[data-action=attachment]")]' +
    '.find(entry => JSON.parse(entry.dataset.attachment).name === ' + JSON.stringify(name) +
    '); button?.click(); return Boolean(button);})()'), true, 'Missing photo on re-opened old record.');
  await text('dialog.photo-preview h2', name);
  const pixels = await retry(() => browser.evaluate('(() => {const image = document.querySelector("dialog.photo-preview img");' +
    'return image?.naturalWidth && {width: image.naturalWidth, height: image.naturalHeight};})()'),
  'Preview did not display the decoded photo.');
  assert.deepEqual(pixels, dimensions);
  if (evidencePath && name.endsWith('.heic')) {
    const capture = await browser.send('Page.captureScreenshot', { format: 'png' });
    await writeFile(resolve(evidencePath).replace(/\.png$/i, '-heic.png'), Buffer.from(capture.data, 'base64'));
  }
  await click('dialog.photo-preview button');
  await retry(() => browser.evaluate('!document.querySelector("dialog.photo-preview")'), 'The preview did not close.');
  return { name, ...pixels, sha256: attachment.sha256 };
}

try {
  const oldVisit = JSON.parse(execFileSync(python, ['-B', sourceFile('./make-legacy-fixture.py'), old],
    { cwd: sourceFile('..'), encoding: 'utf8', windowsHide: true }));
  await writeFile(ticket, '合成行程车票，测试编号 RAIL-430');
  const oldBefore = await readFile(join(old, 'footprints.sqlite'));
  const child = start();
  browser = await connect();
  await text('#content', '还没有行程');
  assert(await browser.evaluate('document.querySelector(".brand img").naturalWidth > 0'));
  await browser.send('Network.enable');
  await browser.send('Network.emulateNetworkConditions', { offline: true, latency: 0, downloadThroughput: 0, uploadThroughput: 0 });
  await click('#new-button');
  await fields({ title: '双城会议行程', kind: 'conference', startDate: '2026-11-28', endDate: '2026-11-30', homeZone: 'Asia/Tokyo' });
  await save();
  await text('h1', '双城会议行程');
  await click('[data-action=new-item]');
  await fields({ title: '机场快线车票', kind: 'transit', date: '2026-11-29', startTime: '09:50', zone: 'Asia/Tokyo',
    endDate: '2026-11-28', endTime: '18:45', endZone: 'America/Los_Angeles', transport: '机场快线 430', address: '机场站', confirmation: 'RAIL-430' });
  await click('[data-action=add-attachment]');
  await probeDialog(ticket);
  await text('#form-attachments', '车票.txt');
  await save();
  await text('.timeline-item', 'RAIL-430');
  await click('[data-action=new-item]');
  await fields({ title: '酒店入住', kind: 'stay', date: '2026-11-28', startTime: '20:00', zone: 'America/Los_Angeles',
    venue: '河滨酒店', address: '河滨路 140', confirmation: 'HOT-225' });
  await save();
  await fill('#view-zone', 'America/Los_Angeles');
  await text('.timeline-item', '16:50 – 18:45');
  await fill('.check-add input', '核对护照和车票');
  await click('.check-add button');
  await click('input[data-check]');
  await text('.section-header + .checks', '核对护照和车票');
  await retry(() => browser.evaluate('document.querySelector("input[data-check]")?.checked'), 'Checklist check did not persist.');
  await quickSearch('河滨路 HOT-225', '酒店入住');
  await click('[data-action=card]');
  assert(!((await browser.evaluate('document.querySelector("#card-preview").value')).includes('RAIL-430')));
  await click('#reservations');
  assert((await browser.evaluate('document.querySelector("#card-preview").value')).includes('RAIL-430'));
  await click('[data-action=share]');
  await probeDialog(exportPath);
  const exported = await retry(async () => readFile(exportPath, 'utf8'), 'Offline card file was not written.');
  assert.match(exported, /河滨酒店/);
  assert.match(exported, /RAIL-430/);
  assert.match(exported, /\[x\] 核对护照和车票/);
  await click('[data-action=close-dialog]');
  if (evidencePath) {
    await browser.evaluate('window.scrollTo(0, 0); document.querySelector("#toast").textContent = "";');
    const capture = await browser.send('Page.captureScreenshot', { format: 'png' });
    await writeFile(resolve(evidencePath).replace(/\.png$/i, '-itinerary.png'), Buffer.from(capture.data, 'base64'));
  }

  await click('[data-page=footprints]');
  await click('.migration summary').catch(async () => {
    await browser.evaluate('document.querySelector(".migration").open = true');
  });
  const originalPngPath = join(old, 'Photos', 'legacy.png');
  const originalPng = await readFile(originalPngPath);
  await unlink(originalPngPath);
  await click('[data-action=import]');
  await text('#toast', '足迹照片缺失或无法读取');
  assert.equal(JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).footprints.length, 0);
  await assert.rejects(readFile(join(data, 'footprints-windows-handoff.json')), { code: 'ENOENT' });
  await writeFile(originalPngPath, originalPng);
  await click('[data-action=import]');
  await text('#content', '4 条记录');
  const original = await readFile(join(old, 'footprints.sqlite'));
  assert.deepEqual(original, oldBefore);
  await browser.evaluate('document.querySelector(".migration").open = true');
  await click('[data-action=import]');
  await text('#toast', '新增 0 条历史足迹');
  await quickSearch('武汉市  武汉出差', '武汉市');
  await click('.visit.highlight [data-action=edit-visit]');
  const model = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  await fill('#f-tripId', model.trips[0].id);
  await save();
  await text('.visit.highlight', '双城会议行程');
  await element('#visit-map');
  await click('[data-action=new-visit]');
  await fields({ title: '河滨会场', visitedAt: '2026-11-29', address: '测试地点 22', latitude: '34.05',
    longitude: '-118.24', tripId: model.trips[0].id });
  await save();
  await text('#content', '5 条记录');

  if (evidencePath) {
    await browser.evaluate('window.scrollTo(0, 0); document.querySelector("#toast").textContent = "";');
    const capture = await browser.send('Page.captureScreenshot', { format: 'png' });
    await writeFile(resolve(evidencePath), Buffer.from(capture.data, 'base64'));
  }
  const current = await retry(() => {
    const view = shell('probe');
    return view?.visible && view?.registered && view;
  }, 'Windows main window or tray registration missing.');
  assert.equal(current.dpi, 144);
  for (const icon of Object.values(current.icons)) {
    assert.deepEqual(icon.actual, icon.expected);
    assert.equal(icon.matchesArtwork, true);
  }
  shell('close');
  await retry(() => !shell('probe').visible, 'Window stayed visible after close.');
  shell('open-from-tray');
  await retry(() => shell('probe').visible, 'Tray click did not restore the window.');
  shell('close');
  await retry(() => !shell('probe').visible, 'Window stayed visible after second close.');
  const activated = start('gaoxingcheng://footprints');
  await once(activated, 'exit');
  await text('h1', '足迹');
  await retry(() => shell('probe').visible, 'Reopened protocol did not restore the existing window.');
  shell('exit');
  const [exit] = child.exitCode === null ? await once(child, 'exit') : [child.exitCode];
  assert.equal(exit, 0);
  await retry(() => !shell('probe').window, 'Tray or window remained after exit.');
  const restarted = start('gaoxingcheng://footprints');
  browser = await connect();
  await text('#content', '5 条记录');
  await quickSearch('武汉市', '武汉市');
  const historical = JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).footprints.find(row => row.id === oldVisit.id);
  assert.equal(historical.legacy.sourceId, oldVisit.sourceId);
  assert.equal(historical.tripId, model.trips[0].id);
  await text('.visit.highlight', '双城会议行程');
  const pixels = [
    await verifyPhoto(oldVisit.id, 'one.heic', { width: 96, height: 64 }),
    await verifyPhoto(oldVisit.id, 'legacy.png', { width: 1, height: 1 }),
  ];
  await quickSearch('RAIL-430', '机场快线车票');
  await text('.timeline-item.highlight', '车票.txt');
  assert(await browser.evaluate('document.querySelector("input[data-check]").checked'));
  shell('exit');
  assert.equal((await once(restarted, 'exit'))[0], 0);
  assert.deepEqual(await readFile(join(old, 'footprints.sqlite')), oldBefore);
  const verified = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(verified.trips[0].items.length, 2);
  assert.equal(verified.imports.rhythmWindows.counts.photos, 3);
  assert.equal(verified.footprints.filter(visit => visit.tripId).length, 2);
  console.log(JSON.stringify({ offline: true, transport: 1, lodging: 1, footprints: 5, legacyPhotos: 3,
    tray: true, dpi: current.dpi, windowIcons: current.icons, restart: true, failureRepaired: true,
    originalSourceId: historical.legacy.sourceId, visibleId: historical.id, tripLinkAfterRestart: true,
    legacyViewer: pixels, route: 'gaoxingcheng://footprints' }));
} finally {
  for (const socket of sockets) if (socket.readyState === WebSocket.OPEN) socket.close();
  for (const child of children) if (child.exitCode === null) {
    try { shell('exit'); } catch {}
    await Promise.race([once(child, 'exit'), delay(1200)]);
    if (child.exitCode === null) child.kill();
  }
  await rm(root, { recursive: true, force: true, maxRetries: 20, retryDelay: 180 });
}
