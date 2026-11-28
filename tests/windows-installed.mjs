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
const usedProfiles = new Set();
const sourceFile = name => fileURLToPath(new URL(name, import.meta.url));
const env = { ...process.env, TMP: root, TEMP: root,
  WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS: '--remote-debugging-port=0 --disable-background-networking' };
const noRuntime = { ...env, WEBVIEW2_BROWSER_EXECUTABLE_FOLDER: join(root, 'missing-runtime') };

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

function start(route, directory = data, environment = env) {
  const options = ['--data-dir', directory, '--legacy-dir', old];
  if (route) options.push(route);
  const child = spawn(application, options, { env: environment, windowsHide: true, stdio: 'ignore' });
  children.push(child);
  child.on('error', console.error);
  return child;
}

async function connect() {
  const target = await retry(async () => {
    for (const entry of await readdir(root)) {
      if (!entry.startsWith('GaoXingCheng-desktop-') || usedProfiles.has(entry)) continue;
      try {
        const active = await readFile(join(root, entry, 'webview', 'EBWebView', 'DevToolsActivePort'), 'utf8');
        const [port] = active.split('\n');
        const response = await fetch('http://127.0.0.1:' + port + '/json/list', { signal: AbortSignal.timeout(700) });
        const selected = (await response.json()).find(page => page.type === 'page' && page.url.endsWith('/app/index.html'));
        if (selected) return { ...selected, profile: entry };
      } catch { /* WebView2 publishes its debugging port after creating the profile. */ }
    }
  }, 'Packaged WebView2 did not open app/index.html.');
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  sockets.push(socket);
  await once(socket, 'open');
  usedProfiles.add(target.profile);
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

async function verifyWebView2(session) {
  const { product } = await session.send('Browser.getVersion');
  assert.match(product, /^(?:Chrome|Edg)\/[\d.]+$/);
  assert.equal(await session.evaluate('typeof window.chrome?.webview?.postMessage'), 'function',
    'The packaged page must run inside the native WebView2 host.');
  return product;
}

async function verifyWebView2Failure(name, environment) {
  const directory = join(root, 'library-' + name);
  const child = start(null, directory, environment);
  const exit = once(child, 'exit');
  const observed = await retry(() => {
    const result = shell('startup-error', [String(child.pid)]);
    return result.dialog && result;
  }, 'Packaged app did not present its native WebView2 repair prompt for ' + name + '.');
  assert.equal(observed.webview2Repair, true, 'The native startup message did not identify the missing x64 WebView2 Runtime.');
  const stopped = await Promise.race([exit, delay(10000, null, { ref: false })]);
  assert.equal(stopped?.[0], 1, 'The isolated startup failure must exit after its native prompt closes.');
  await assert.rejects(readdir(directory), { code: 'ENOENT' });
  return { nativeRepairPrompt: true, exitCode: 1, dataDirectoryAbsent: true };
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

async function verifyPlanner() {
  if (!await browser.evaluate('Boolean(window.GaoPlanner && document.querySelector("[data-page=today]"))')) return null;
  await browser.evaluate('window.acceptanceClock = Date.now; Date.now = () => Date.parse("2026-11-29T00:40:00Z")');
  try {
    await click('[data-page=today]');
    await text('#planner-today', '机场快线车票');
    await text('#planner-countdown', '10 分钟');
    await text('#planner-today', 'RAIL-430');
    await text('#planner-today', '车票.txt');
    await click('#planner-today [data-action=planner-jump]');
  } finally {
    await browser.evaluate('Date.now = window.acceptanceClock; delete window.acceptanceClock');
  }
  await text('.timeline-item.highlight', '机场快线车票');
  await click('.timeline-item.highlight [data-action=planner-shift-open]');
  await fill('#f-shiftMinutes', '120');
  await click('[data-action=planner-shift-preview]');
  await text('#planner-shift-review', '2 项安排将调整');
  await text('#planner-shift-review', '11:50');
  const prior = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(prior.trips[0].items[0].startTime, '09:50', 'Preview must not write the library.');
  await click('[data-action=planner-shift-commit]');
  await text('.timeline-item.highlight .timeline-time', '11:50');
  const adjusted = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(adjusted.trips[0].items[0].endTime, '20:45');
  assert.equal(adjusted.trips[0].items[1].startTime, '22:00');

  const stop = adjusted.trips[0].items[0];
  await quickSearch('武汉市', '武汉市');
  await click('.visit.highlight [data-action=edit-visit]');
  await fill('#f-itemId', stop.id);
  await save();
  const linked = JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).footprints.find(row => row.itemId === stop.id);
  assert(linked?.legacy && linked.tripId === adjusted.trips[0].id);
  await quickSearch('RAIL-430', '机场快线车票');
  const day = await browser.evaluate('[...document.querySelectorAll(".planner-review-day")].find(row => row.innerText.includes("项已到访"))?.textContent');
  assert.match(day || "", /武汉市/);

  await fill('.check-add input[name=text]', '带讲义');
  await fill('.check-add input[name=group]', '会议');
  await click('.check-add button');
  await text('.planner-check-group', '会议');
  await text('.planner-check-group', '带讲义');
  await click('[data-action=planner-template-open]');
  await fill('#f-templateTitle', '验收行前清单');
  await click('[data-action=planner-template-save]');
  await text('#toast', '清单模板已保存');
  const model = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  const template = model.checklistTemplates.find(row => row.title === '验收行前清单');
  assert(template?.rows?.some(row => row.text === '带讲义' && row.group === '会议'));
  await click('#new-button');
  await fields({ title: '复用清单的行程', kind: 'conference', checkSource: 'template:' + template.id });
  await save();
  await text('h1', '复用清单的行程');
  await text('.planner-check-group', '带讲义');
  const handsOff = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  const copied = handsOff.trips.find(row => row.title === '复用清单的行程');
  assert.equal(copied.checklist.length, 2);
  assert(copied.checklist.every(row => !row.done));
  return { todayCountdown: true, previewBeforeWrite: true, adjustedItems: 2, linkedFootprint: true, copiedChecklist: true };
}

async function verifyLocalInbox() {
  if (!await browser.evaluate('Boolean(window.GaoInbox && document.querySelector("[data-page=inbox]"))')) return null;
  const calendar = join(root, '隔离日历.ics');
  const content = [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'BEGIN:VEVENT', 'UID:disposable-training',
    'DTSTART;TZID=Asia/Shanghai:20261130T100000', 'DTEND;TZID=Asia/Shanghai:20261130T110000',
    'SUMMARY:隔离候选培训', 'LOCATION:会议室 24', 'END:VEVENT', 'END:VCALENDAR', '',
  ].join('\r\n');
  await writeFile(calendar, content, 'utf8');
  await click('[data-page=inbox]');
  const calendarInput = 'input[data-inbox-file=ics]';
  await element(calendarInput);
  const attachCalendar = async () => {
    const { root: document } = await browser.send('DOM.getDocument', { depth: 0 });
    const { nodeId } = await browser.send('DOM.querySelector', { nodeId: document.nodeId, selector: calendarInput });
    assert(nodeId, 'Missing calendar input.');
    await browser.send('DOM.setFileInputFiles', { nodeId, files: [calendar] });
  };
  await attachCalendar();
  await text('.inbox-drafts', '隔离候选培训');
  await attachCalendar();
  await text('#toast', '跳过 1 项重复草稿');
  await fill('#inbox-manual', '航班 MU502\n2026年11月29日 08:15\n预订编号 A5X-9T\n地址：浦东机场');
  await click('form[data-inbox-form=text] button[type=submit]');
  await text('.inbox-drafts', 'MU502');
  const contents = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(contents.inbox.length, 2);
  const receipt = contents.inbox.find(row => row.transport === 'MU502');
  assert.equal(receipt.confirmation, 'A5X-9T');
  assert.equal(receipt.zone, '');
  const training = contents.inbox.find(row => row.title === '隔离候选培训');
  assert.equal(training.zone, 'Asia/Shanghai');

  const review = '.inbox-draft [data-action=inbox-review][data-id="' + training.id + '"]';
  await click(review);
  await fields({ target: 'new', newTitle: '从本地日历合入的行程' });
  await save();
  await text('h1', '从本地日历合入的行程');
  await text('.timeline-item.highlight', '隔离候选培训');
  const state = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(state.inbox.length, 1);
  assert.equal(state.trips.at(-1).items[0].address, '会议室 24');
  return { localCalendar: true, repeatedCalendarDeduplicated: true, orderText: true, confirmedTransfer: true };
}

try {
  const oldVisit = JSON.parse(execFileSync(python, ['-B', sourceFile('./make-legacy-fixture.py'), old],
    { cwd: sourceFile('..'), encoding: 'utf8', windowsHide: true }));
  const missingWebView2 = await verifyWebView2Failure('missing-runtime', noRuntime);
  const invalidProfile = join(root, 'profile-is-a-file');
  await writeFile(invalidProfile, 'fixture');
  const failedWebView2Initialization = await verifyWebView2Failure('invalid-profile',
    { ...env, WEBVIEW2_USER_DATA_FOLDER: invalidProfile });
  assert.equal(await readFile(invalidProfile, 'utf8'), 'fixture');
  await writeFile(ticket, '合成行程车票，测试编号 RAIL-430');
  const oldBefore = await readFile(join(old, 'footprints.sqlite'));
  const child = start();
  browser = await connect();
  await text('#content', '还没有行程');
  const webview2Product = await verifyWebView2(browser);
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
  await assert.rejects(readFile(join(data, 'footprints-windows-handoff-v2.json')), { code: 'ENOENT' });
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

  const openedTrain = start('gaoxingcheng://footprints/train');
  assert.equal((await once(openedTrain, 'exit'))[0], 0);
  await text('h1', '旅行列车');
  await element('canvas[data-world-mode=train][data-world-ready=true]');
  assert(await browser.evaluate('Number(document.querySelector("canvas[data-world-mode=train]").dataset.worldObjects) > 0'));
  await text('.train-controls', '可用物资');
  await text('.train-stations', '武汉市');
  await click('[data-train-action=upgrade][data-value=sleeper]');
  await retry(async () => (JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).travelTrain.carriageLevels.sleeper === 1),
    'Carriage upgrade did not reach the local library.');
  await click('[data-train-action=interior][data-value=sleeper]');
  await element('#dialog canvas[data-world-mode=train-interior][data-world-ready=true]');
  await click('#dialog [data-action=close-dialog]');
  const picked = await browser.evaluate(`(() => {
    const select = document.querySelector("#train-destination");
    const other = [...select.options].find(option => option.value && option.value !== select.value);
    select.value = other.value;
    select.dispatchEvent(new Event("change", {bubbles:true}));
    return other.value;
  })()`);
  await retry(() => browser.evaluate(`(() => { const launch = document.querySelector("[data-train-action=depart]");
    return launch?.dataset.value === ${JSON.stringify(picked)} && !launch.disabled; })()`), 'The station was not selected.');
  await click('[data-train-action=depart]');
  await element('#train-progress');
  const trainBeforeRestart = JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).travelTrain;
  assert.equal(trainBeforeRestart.carriageLevels.garden, 2);
  assert.equal(trainBeforeRestart.journey.completed, false);
  if (evidencePath) {
    await browser.evaluate('window.scrollTo(0, 0); document.querySelector("#toast").textContent = "";');
    const capture = await browser.send('Page.captureScreenshot', { format: 'png' });
    await writeFile(resolve(evidencePath).replace(/\.png$/i, '-train.png'), Buffer.from(capture.data, 'base64'));
  }
  const mapLink = start('gaoxingcheng://footprints/map?scope=china');
  assert.equal((await once(mapLink, 'exit'))[0], 0);
  await text('h1', '足迹');
  assert.equal(await browser.evaluate('document.querySelector("#map-scope").value'), 'china');
  await click('[data-action=footprint-widget]');
  await retry(() => shell('widget').visible, 'The native map widget did not open.');
  assert(shell('close-widget').visible);
  await retry(() => !shell('widget').visible, 'The native map widget did not hide.');
  await click('[data-action=footprint-widget]');
  await retry(() => shell('widget').visible, 'The native map widget did not reopen.');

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
  assert(!shell('widget').visible);
  const restarted = start('gaoxingcheng://footprints/train');
  browser = await connect();
  await verifyWebView2(browser);
  await text('h1', '旅行列车');
  await element('#train-progress');
  assert.equal(JSON.parse(await readFile(join(data, 'library.json'), 'utf8')).travelTrain.journey.id, trainBeforeRestart.journey.id);
  await click('[data-page=footprints]');
  try {
    await text('#content', '5 条记录');
  } catch (error) {
    const excerpt = await browser.evaluate('document.querySelector("#content")?.innerText.slice(0, 280)').catch(() => "");
    throw new Error("Fresh-process route did not show 5 records. Visible content: " + excerpt, { cause: error });
  }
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
  const planner = await verifyPlanner();
  const inbox = await verifyLocalInbox();
  shell('exit');
  assert.equal((await once(restarted, 'exit'))[0], 0);
  const preflight = start('--verify-rhythm-handoff', data, noRuntime);
  assert.equal((await once(preflight, 'exit'))[0], 0);
  const receipt = JSON.parse(await readFile(join(data, 'footprints-windows-handoff-v2.json'), 'utf8'));
  assert.equal(receipt.sourceEvidence, "sqlite");
  assert.equal(receipt.train.available, true);
  assert.deepEqual(await readFile(join(old, 'footprints.sqlite')), oldBefore);
  const verified = JSON.parse(await readFile(join(data, 'library.json'), 'utf8'));
  assert.equal(verified.trips[0].items.length, 2);
  assert.equal(verified.imports.rhythmWindows.counts.photos, 3);
  assert.equal(verified.footprints.filter(visit => visit.tripId).length, 2);
  console.log(JSON.stringify({ offline: true, webview2Product, missingWebView2, failedWebView2Initialization,
    transport: 1, lodging: 1, footprints: 5, legacyPhotos: 3,
    tray: true, dpi: current.dpi, windowIcons: current.icons, restart: true, failureRepaired: true,
    originalSourceId: historical.legacy.sourceId, visibleId: historical.id, tripLinkAfterRestart: true,
    legacyViewer: pixels, route: 'gaoxingcheng://footprints', planner, inbox,
    train: { warmAndColdRoute: true, model3D: true, carriageInterior: true, journeyAfterRestart: true, nativeMapWidget: true,
      destinationMap: "china", readOnlyPreflight: true, receiptVersion: receipt.schemaVersion } }));
} finally {
  for (const socket of sockets) if (socket.readyState === WebSocket.OPEN) socket.close();
  for (const child of children) if (child.exitCode === null) {
    try { shell('exit'); } catch {}
    await Promise.race([once(child, 'exit'), delay(1200)]);
    if (child.exitCode === null) child.kill();
  }
  await rm(root, { recursive: true, force: true, maxRetries: 20, retryDelay: 180 });
}
