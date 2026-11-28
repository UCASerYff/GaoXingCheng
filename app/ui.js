(() => {
  "use strict";
  const core = window.GaoCore;
  const planner = window.GaoPlanner;
  const inbox = window.GaoInbox;
  const content = document.querySelector("#content");
  const dialog = document.querySelector("#dialog");
  let state, selectedTrip, viewZone = "", dialogState, activeWrite, messageTimer, routePending;
  let page = "trips";
  let mapScope = "world";
  let mapPins = [];
  const native = async (method, args = {}) => {
    if (typeof window.gaoNative === "function") return window.gaoNative(method, args);
    if (window.pywebview?.api?.dispatch) {
      const result = await window.pywebview.api.dispatch(method, args);
      if (!result.ok) throw new Error(result.error);
      return result.value;
    }
    throw new Error("桌面资料服务尚未连接。");
  };

  function e(value) {
    return String(value ?? "").replace(/[&<>"']/g, char => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[char]);
  }

  function newId() {
    if (crypto.randomUUID) return crypto.randomUUID();
    return [...crypto.getRandomValues(new Uint8Array(16))].map(byte => byte.toString(16).padStart(2, "0")).join("");
  }
  function library() { return state.library; }
  function findTrip(id = selectedTrip) { return library().trips.find(entry => entry.id === id); }
  function findVisit(id) { return library().footprints.find(entry => entry.id === id); }
  function dateRange(trip) { return trip.startDate === trip.endDate ? trip.startDate : trip.startDate + " 至 " + trip.endDate; }
  function dayString() { return core.localNow(state.deviceZone).slice(0, 10); }
  function fmtError(error) { return error?.message || String(error); }

  function message(text) {
    const toast = document.querySelector("#toast");
    toast.textContent = text;
    clearTimeout(messageTimer);
    messageTimer = setTimeout(() => { toast.textContent = ""; }, 5500);
  }

  function route(next, id, anchor, action, scope) {
    if (!state) { routePending = [next, id, anchor, action, scope]; return; }
    page = ["trips", "today", "inbox", "checklist", "footprints", "train"].includes(next) ? next : "trips";
    if (scope === "china" || scope === "world") mapScope = scope;
    selectedTrip = id;
    render();
    window.scrollTo(0, 0);
    if (anchor) {
      const row = document.getElementById("anchor-" + anchor);
      row?.scrollIntoView({ block: "center" });
      row?.classList.add("highlight");
    }
    if (page === "footprints" && !dialog.open) {
      if (action === "new") visitEditor();
      if (action === "search") { search(); updateSearch(""); }
      if (action === "map") document.querySelector("#map-scope")?.focus();
      if (action === "timeline" || action === "trips") document.querySelector(".visit")?.scrollIntoView();
    }
  }
  window.gaoRoute = route;
  window.gaoFlushPending = async () => {
    while (activeWrite) await activeWrite;
    if ((dialog.open && dialogState?.dirty) || inbox.hasUnsavedResult()) throw new Error("当前编辑或 AI 草稿尚未保存。");
  };

  async function commit(edit) {
    while (activeWrite) await activeWrite;
    const next = JSON.parse(JSON.stringify(library()));
    edit(next);
    activeWrite = native("write", { library: next, expectedRevision: library().revision });
    try { state.library = (await activeWrite).library; }
    finally { activeWrite = null; }
  }

  function heading(title, lead = "", actions = "") {
    return '<div class="heading"><div><h1>' + e(title) + '</h1>' +
      (lead ? '<p class="lead">' + e(lead) + '</p>' : "") + '</div>' +
      (actions ? '<div class="heading-actions">' + actions + '</div>' : "") + '</div>';
  }

  function btn(label, action, attrs = "", classes = "") {
    return '<button type="button" class="' + classes + '" data-action="' + action + '" ' + attrs + ">" + e(label) + "</button>";
  }

  function empty(title, detail, actions = "") {
    return '<div class="empty"><h2>' + e(title) + '</h2><p class="lead">' + e(detail) + "</p>" + actions + "</div>";
  }

  function sortedTrips() {
    const today = dayString();
    return [...library().trips].sort((a, b) => {
      const aPast = a.endDate < today;
      const bPast = b.endDate < today;
      if (aPast !== bPast) return aPast ? 1 : -1;
      return aPast ? b.startDate.localeCompare(a.startDate) : a.startDate.localeCompare(b.startDate);
    });
  }

  function tripsPage() {
    const trip = findTrip();
    if (trip) return tripPage(trip);
    return heading("我的行程") + (library().trips.length ? '<div class="cards">' + sortedTrips().map(row => {
      const done = row.checklist.filter(item => item.done).length;
      return '<button type="button" class="trip-tile" data-action="trip" data-id="' + e(row.id) + '">' +
        '<span class="badge">' + e(core.tripKinds[row.kind]) + '</span><strong>' + e(row.title) +
        '</strong><span>' + e(dateRange(row)) + '</span><span class="meta">' + row.items.length +
        " 项安排 · 清单 " + done + "/" + row.checklist.length + "</span></button>";
    }).join("") + "</div>" : empty("还没有行程", "设定日期后，可以按天添加车票、酒店、会场和其他安排。",
      btn("新建第一个行程", "new-trip", "", "primary")));
  }

  function attachments(rows, removable = false) {
    if (!rows?.length) return "";
    return '<div class="inline-actions">' + rows.map((row, index) => (
      btn("附件 · " + row.name, "attachment", 'data-attachment="' + e(JSON.stringify(row)) + '"', "file") +
      (removable ? btn("移除", "remove-attachment", 'data-index="' + index + '"', "ghost subtle") : "")
    )).join("") + "</div>";
  }

  function tripPage(trip) {
    const info = e(dateRange(trip)) + " · " + e(trip.homeZone);
    const selector = '<label class="meta">时间显示 <select id="view-zone"><option value="">各地原时区</option>' +
      [...new Set([trip.homeZone, state.deviceZone, "UTC", ...trip.items.flatMap(item => [item.zone, item.endZone])])]
        .filter(Boolean).map(zone => '<option value="' + e(zone) + '"' + (zone === viewZone ? " selected" : "") + ">" + e(zone) + "</option>").join("") +
      "</select></label>";
    const days = core.timeline(trip, viewZone);
    const analysis = planner.inspectTrip(trip);
    const items = days.map(([date, entries]) => '<section class="day"><h3>' + e(date) + '</h3>' + entries.map(({ item, displayed }) => {
      const data = 'data-id="' + e(item.id) + '"';
      return '<article class="timeline-item anchor" id="anchor-' + e(item.id) + '"><div class="timeline-time">' +
        e(displayed.text) + (displayed.zone ? '<small>' + e(displayed.zone) + "</small>" : "") +
        '</div><div><div class="timeline-title"><strong>' + e(item.title) + '</strong><span class="badge ' +
        e(item.kind) + '">' + e(core.itemKinds[item.kind]) + '</span></div>' +
        '<div class="item-info">' + [displayed.original, item.transport, [item.origin, item.destination].filter(Boolean).join(" → "),
          item.venue, item.address, [item.checkIn && "入住 " + item.checkIn, item.checkOut && "退房 " + item.checkOut].filter(Boolean).join(" · "),
          item.source && "来源 " + item.source,
          item.confirmation && "预订编号 " + item.confirmation, item.notes].filter(Boolean).map(value => "<div>" + e(value) + "</div>").join("") +
        attachments(item.attachments) + planner.itemHints(trip, item, analysis) + '</div></div><div class="timeline-actions">' +
        btn("编辑", "edit-item", data, "ghost") + planner.itemActions(environment, trip, item) + "</div></article>";
    }).join("") + "</section>").join("");
    const linked = library().footprints.filter(visit => visit.tripId === trip.id);
    return btn("‹ 所有行程", "back", "", "ghost back") +
      heading(trip.title, trip.notes, btn("离线卡与分享", "card") + btn("编辑行程", "edit-trip")) +
      '<div class="section-header"><div class="meta">' + info + '</div>' + selector + '</div>' +
      '<div class="split"><section><div class="section-header"><h2>日期与时间线</h2>' + btn("＋ 添加安排", "new-item", "", "primary") +
      '</div>' + (items || empty("时间线为空", "按当地日期保存交通、住宿、会议和活动。")) +
      '</section><div>' + checklistBox(trip) + '<section class="box day"><div class="section-header"><h2>关联足迹</h2>' +
      btn("记录足迹", "new-visit", 'data-trip="' + e(trip.id) + '"', "ghost") + '</div>' +
      (linked.length ? linked.map(visit => btn(visit.title, "visit-jump", 'data-id="' + e(visit.id) + '"', "ghost")).join("") :
        '<p class="meta">可在足迹页关联已有地点。</p>') + "</section></div></div>" + planner.tripExtras(environment, trip);
  }

  function checklistBox(trip, showTitle = false) {
    const done = trip.checklist.filter(row => row.done).length;
    const id = e(trip.id);
    return '<section class="box"><div class="section-header"><h2>' + e(showTitle ? trip.title : "行前清单") +
      '</h2><span class="meta">' + done + "/" + trip.checklist.length + ' 已完成</span></div><div class="checks">' +
      planner.checklistRows(environment, trip) +
      '</div><form class="check-add" data-check-form="' + id + '"><input name="text" required maxlength="160" aria-label="清单事项" placeholder="添加清单事项">' +
      planner.checklistGroupField(trip) + '<button type="submit">添加</button></form>' + planner.checklistExtras(environment, trip) + "</section>";
  }

  function checklistPage() {
    return heading("行前清单") + (library().trips.length ?
      '<div class="cards">' + sortedTrips().map(trip => checklistBox(trip, true)).join("") + "</div>" :
      empty("先新建一份行程", "每个行程有独立清单，可以预先准备证件、车票和行李。",
        btn("新建行程", "new-trip", "", "primary")));
  }

  function footprintsPage() {
    const visits = [...library().footprints].sort((a, b) => (b.visitedAt || "").localeCompare(a.visitedAt || ""));
    const stats = core.footprintStats(visits);
    const available = state.legacyAvailable || state.legacyPicker;
    const receipts = Object.values(library().imports);
    const receipt = receipts.find(entry => entry?.counts);
    const text = receipt ? "已导入历史足迹。可用原数据库和照片重新核对，也可以查回已导入的资料。" :
      "读取旧足迹库与同目录的照片，包括日期、历史旅程和旅行列车存档。";
    const migration = available || receipts.length ? '<details class="migration"><summary>导入搞节奏历史资料</summary><p class="lead">' + e(text) +
      (state.legacyWarning ? '</p><p class="lead">' + e(state.legacyWarning) : "") +
      '</p><div class="inline-actions">' + btn("导入或重新核对", "import", "", "primary") +
      (state.chooseLegacyFile ? btn("选取 SQLite 文件", "pick-legacy") : "") + "</div></details>" : "";
    const map = '<label class="meta">地图范围 <select id="map-scope"><option value="world">世界</option><option value="china"' +
      (mapScope === "china" ? " selected" : "") + '>中国</option></select></label>' +
      '<canvas id="visit-map" class="map" role="img" aria-label="足迹地图，地点也在下方列表中"></canvas>' +
      '<p class="meta">底图资料源自 Natural Earth。</p>';
    const years = stats.years.map(([year, count]) => "<div><span>" + e(year) + "</span><strong>" + count + "</strong></div>").join("");
    return heading("足迹", visits.length ? visits.length + " 条记录 · " + stats.places + " 个地点" : "",
      btn("＋ 记录足迹", "new-visit", "", "primary") +
      (state.desktopWidget ? btn("点亮地图小组件", "footprint-widget") : "")) + migration +
      '<section class="box day"><h2>足迹分布</h2>' + map + '<div class="chart">' + years + "</div></section>" +
      '<div class="day">' + (visits.length ? '<div class="cards">' + visits.map(visit => {
        const trip = findTrip(visit.tripId);
        const legacy = visit.legacy;
        const originalTrip = legacy?.tripTitle ? "历史旅程 · " + legacy.tripTitle : "";
        const date = legacy?.dateLabel || (visit.visitedAt?.length > 10 ? visit.visitedAt.slice(0, 10) : visit.visitedAt) || "日期未知";
        return '<article class="visit anchor" id="anchor-' + e(visit.id) + '"><h3>' + e(visit.title) + '</h3><p class="meta">' +
          e(date) + (originalTrip ? " · " + e(originalTrip) : "") + '</p>' + (visit.address ? "<div>" + e(visit.address) + "</div>" : "") +
          (visit.notes ? '<p class="lead">' + e(visit.notes) + "</p>" : "") + attachments(visit.attachments) +
          '<div class="inline-actions">' + (trip ? btn(trip.title, "trip", 'data-id="' + e(trip.id) + '"') : "") +
          btn(legacy ? "关联行程" : "编辑", "edit-visit", 'data-id="' + e(visit.id) + '"', "ghost") +
          (Number.isFinite(visit.latitude) && Number.isFinite(visit.longitude) ?
            btn("打开地图", "map", 'data-id="' + e(visit.id) + '"', "ghost") : "") + "</div></article>";
      }).join("") + "</div>" : empty("还没有足迹", "记录到访地点，也可以把它关联到某次行程。")) + "</div>";
  }

  function drawMap(canvas) {
    mapPins = window.GaoFootprintMap.draw(canvas, library().footprints, { scope: mapScope });
  }

  function render() {
    for (const button of document.querySelectorAll("[data-page]")) {
      if (button.dataset.page === page) button.setAttribute("aria-current", "page");
      else button.removeAttribute("aria-current");
    }
    window.GaoTrain.unmount(content);
    const pages = { trips: tripsPage, today: () => planner.todayPage(environment), inbox: () => inbox.page(environment),
      footprints: footprintsPage, checklist: checklistPage, train: () => window.GaoTrain.page(environment) };
    content.innerHTML = pages[page]();
    if (page === "train") window.GaoTrain.mount(content, environment);
    const map = document.querySelector("#visit-map");
    if (map) {
      drawMap(map);
      map.addEventListener("click", event => {
        const nearby = mapPins.map(pin => ({ pin, distance: Math.hypot(event.offsetX - pin.x, event.offsetY - pin.y) }))
          .filter(point => point.distance < 12).sort((a, b) => a.distance - b.distance)[0];
        if (nearby) route("footprints", undefined, nearby.pin.visit.id);
      });
    }
  }
  window.addEventListener("resize", () => {
    const map = document.querySelector("#visit-map");
    if (map) drawMap(map);
  });

  function field(name, label, value = "", config = {}) {
    const { type = "text", full = false, required = false, max = 250, options, hint = "", extra = "" } = config;
    let control;
    const properties = 'id="f-' + name + '" name="' + name + '"' + (required ? " required" : "") + " " + extra;
    if (options) {
      control = "<select " + properties + ">" + Object.entries(options).map(([key, caption]) => '<option value="' +
        e(key) + '"' + (value === key ? " selected" : "") + ">" + e(caption) + "</option>").join("") + "</select>";
    } else if (type === "textarea") {
      control = "<textarea " + properties + ' rows="3" maxlength="' + max + '">' + e(value) + "</textarea>";
    } else {
      control = "<input " + properties + ' type="' + type + '" maxlength="' + max + '" value="' + e(value) + '">';
    }
    return '<div class="field' + (full ? " full" : "") + '"><label for="f-' + name + '">' + e(label) + "</label>" + control +
      (hint ? "<small>" + e(hint) + "</small>" : "") + "</div>";
  }

  function form(kind, title, fields, options = {}) {
    if (dialog.open) dialog.close();
    dialogState = { kind, ...options, dirty: false };
    dialog.innerHTML = '<form id="editor"><h2 id="dialog-title">' + e(title) + '</h2><div class="fields">' + fields +
      '</div><p class="form-error" role="alert"></p><div class="dialog-actions">' +
      (options.remove ? btn("删除", "remove-editor", "", "danger ghost") : "") +
      btn("取消", "close-dialog") + '<button type="submit" class="primary">保存</button></div></form>';
    dialog.showModal();
    dialog.querySelector("input,select,textarea")?.focus();
  }

  function tripEditor(trip) {
    const copy = trip ? "" : field("checkSource", "行前清单", "", {
      options: planner.checklistSourceOptions(library()), full: true });
    form("trip", trip ? "编辑行程" : "新建行程",
      field("title", "名称", trip?.title, { required: true, max: 140, full: true }) +
      field("kind", "类型", trip?.kind || "travel", { options: core.tripKinds }) +
      field("homeZone", "行程时区", trip?.homeZone || state.deviceZone, { required: true, max: 100, extra: 'list="zones"' }) +
      field("startDate", "开始日期", trip?.startDate || dayString(), { type: "date", required: true }) +
      field("endDate", "结束日期", trip?.endDate || dayString(), { type: "date", required: true }) +
      field("notes", "备注", trip?.notes, { type: "textarea", max: 3000, full: true }) + copy + zoneOptions(),
      { id: trip?.id, remove: Boolean(trip) });
  }

  function zoneOptions() {
    const zones = new Set([state.deviceZone, "UTC", "Asia/Shanghai", "Asia/Hong_Kong", "Asia/Tokyo", "Asia/Singapore",
      "America/Los_Angeles", "America/New_York", "Europe/London", "Europe/Paris", "Australia/Sydney", "Pacific/Auckland",
      ...(Intl.supportedValuesOf ? Intl.supportedValuesOf("timeZone") : [])]);
    return '<datalist id="zones">' + [...zones].map(zone => '<option value="' + e(zone) + '"></option>').join("") + "</datalist>";
  }

  function itemEditor(trip, item) {
    form("item", item ? "编辑安排" : "添加安排",
      field("title", "名称", item?.title, { required: true, max: 180, full: true }) +
      field("kind", "类别", item?.kind || "transit", { options: core.itemKinds }) +
      field("date", "当地日期", item?.date || trip.startDate, { type: "date", required: true }) +
      field("startTime", "开始时间", item?.startTime, { type: "time" }) +
      field("zone", "开始时区", item?.zone || trip.homeZone, { required: true, max: 100, extra: 'list="zones"' }) +
      field("endDate", "结束日期", item?.endDate, { type: "date" }) +
      field("endTime", "结束时间", item?.endTime, { type: "time" }) +
      field("endZone", "结束时区", item?.endZone, { max: 100, hint: "留空沿用开始时区", extra: 'list="zones"' }) +
      field("transport", "交通与班次", item?.transport, { max: 250 }) +
      field("origin", "出发地", item?.origin) + field("destination", "到达地", item?.destination) +
      field("venue", "酒店、会场或服务商", item?.venue) +
      field("checkIn", "入住", item?.checkIn, { max: 40 }) + field("checkOut", "退房", item?.checkOut, { max: 40 }) +
      field("confirmation", "预订编号", item?.confirmation) +
      field("address", "地址", item?.address, { full: true }) +
      field("source", "来源", item?.source, { max: 500, full: true }) +
      field("notes", "备注", item?.notes, { type: "textarea", max: 3000, full: true }) +
      '<div class="field full"><div id="form-attachments">' + attachments(item?.attachments, true) +
      '</div><div>' + btn("＋ 添加本地附件", "add-attachment") + "</div></div>" + zoneOptions(),
      { tripId: trip.id, id: item?.id, remove: Boolean(item), attachments: [...(item?.attachments || [])] });
  }

  function visitEditor(visit, tripId, defaults = {}) {
    const legacy = Boolean(visit?.legacy);
    const options = Object.fromEntries([["", "暂不关联"], ...sortedTrips().map(trip => [trip.id, trip.title])]);
    const linked = visit?.tripId || tripId;
    let fields = field("tripId", "关联行程", linked || "", { options, full: true }) +
      planner.visitFields(environment, linked ? findTrip(linked) : null, visit, defaults);
    if (!legacy) fields = field("title", "地点", visit?.title || defaults.title, { required: true, max: 180 }) +
      field("visitedAt", "到访日期", visit ? visit.visitedAt?.slice(0, 10) : dayString(), { type: "date" }) +
      field("address", "地址", visit?.address, { full: true }) +
      field("latitude", "纬度", visit?.latitude, { type: "number", extra: 'min="-90" max="90" step="any"' }) +
      field("longitude", "经度", visit?.longitude, { type: "number", extra: 'min="-180" max="180" step="any"' }) +
      fields + field("notes", "备注", visit?.notes, { type: "textarea", max: 3000, full: true }) +
      '<div class="field full"><div id="form-attachments">' + attachments(visit?.attachments, true) +
      '</div><div>' + btn("＋ 添加本地附件", "add-attachment") + "</div></div>";
    form("visit", legacy ? "关联 · " + visit.title : visit ? "编辑足迹" : "记录足迹", fields,
      { id: visit?.id, legacy, remove: Boolean(visit) && !legacy, attachments: [...(visit?.attachments || [])] });
  }

  function validateZone(zone) {
    if (!zone || zone.length > 100) throw new Error("请填写 IANA 时区，例如 Asia/Shanghai。");
    try { new Intl.DateTimeFormat("zh-CN", { timeZone: zone }); }
    catch { throw new Error("无法识别时区 " + zone + "。请选择或输入 IANA 时区。"); }
  }

  function validateItemTime(record) {
    validateZone(record.zone);
    if (record.endZone) validateZone(record.endZone);
    if (record.endTime && !record.startTime) throw new Error("填写结束时间前，请先填写开始时间。");
    if ((record.endDate || record.endZone) && !record.endTime) throw new Error("填写结束日期或时区后，请补充结束时间。");
    const start = record.startTime && core.zoneTime(record.date, record.startTime, record.zone);
    const end = record.endTime && core.zoneTime(record.endDate || record.date, record.endTime, record.endZone || record.zone);
    if ((record.startTime && !start) || (record.endTime && !end)) throw new Error("当地钟表跳时使该时间不存在。请选择另一个时间。");
    if (end && end.timestamp < start.timestamp) throw new Error("结束时间早于开始时间。跨夜时请填写结束日期。");
    if (start?.ambiguous || end?.ambiguous) message("该日期存在时钟回拨。同名时间使用较早的一次。");
  }

  async function submitEditor(formNode) {
    const edit = dialogState;
    const record = Object.fromEntries([...new FormData(formNode)].map(([key, value]) => [key, value.trim()]));
    if (await inbox.submit(environment, formNode, edit, record)) return;
    const id = edit.id || newId();
    if ("title" in record && !record.title) throw new Error("名称不能为空。");
    if (edit.kind === "trip") {
      validateZone(record.homeZone);
      if (record.endDate < record.startDate) throw new Error("结束日期早于开始日期。");
      await commit(data => {
        const source = record.checkSource;
        delete record.checkSource;
        const old = data.trips.find(row => row.id === id);
        if (old) Object.assign(old, record);
        else data.trips.push({ ...record, id, items: [], checklist: planner.checklistCopy(data, source, [], newId) });
      });
      dialog.close();
      viewZone = "";
      route("trips", id);
      return;
    }
    if (edit.kind === "item") {
      validateItemTime(record);
      await commit(data => {
        const rows = data.trips.find(row => row.id === edit.tripId).items;
        const old = rows.find(row => row.id === id);
        const result = { ...record, id, attachments: edit.attachments };
        if (old) Object.assign(old, result);
        else rows.push(result);
      });
      dialog.close();
      route("trips", edit.tripId, id);
      return;
    }
    if (!edit.legacy) {
      if (Boolean(record.latitude) !== Boolean(record.longitude)) throw new Error("经度和纬度需要同时填写。");
      record.latitude = record.latitude ? Number(record.latitude) : null;
      record.longitude = record.longitude ? Number(record.longitude) : null;
      record.visitedAt ||= null;
      record.attachments = edit.attachments;
    }
    record.tripId ||= null;
    record.itemId = record.tripId && record.itemId || null;
    record.day = record.tripId && record.day || null;
    await commit(data => {
      const old = data.footprints.find(row => row.id === id);
      if (old) Object.assign(old, record);
      else data.footprints.push({ ...record, id });
    });
    dialog.close();
    if (page === "trips") render();
    else route("footprints", undefined, id);
  }

  function closeDialog(force = false) {
    if (!force && dialogState?.dirty && !window.confirm("放弃尚未保存的编辑？")) return;
    dialog.close();
    dialogState = null;
  }

  async function removeEditor() {
    const edit = dialogState;
    if (!window.confirm(edit.kind === "trip" ? "删除此行程及安排和清单？已关联的足迹会保留。" : "删除这条记录？")) return;
    await commit(data => {
      if (edit.kind === "trip") {
        data.trips = data.trips.filter(row => row.id !== edit.id);
        for (const visit of data.footprints) if (visit.tripId === edit.id) Object.assign(visit, { tripId: null, itemId: null, day: null });
      } else if (edit.kind === "item") {
        const trip = data.trips.find(row => row.id === edit.tripId);
        trip.items = trip.items.filter(row => row.id !== edit.id);
        for (const visit of data.footprints) if (visit.tripId === edit.tripId && visit.itemId === edit.id) visit.itemId = null;
      } else data.footprints = data.footprints.filter(row => row.id !== edit.id);
    });
    closeDialog(true);
    route(edit.kind === "visit" ? "footprints" : "trips", edit.tripId);
  }

  function customDialog(title, inner) {
    if (dialog.open) dialog.close();
    dialogState = {};
    dialog.innerHTML = '<div class="dialog-body"><h2 id="dialog-title">' + e(title) + "</h2>" + inner + "</div>";
    dialog.showModal();
  }

  function search() {
    customDialog("搜索", '<input id="search-input" type="search" aria-label="搜索行程地址和预订号" placeholder="输入名称、地址、预订编号或附件名">' +
      '<div class="result-list" id="search-results"></div><div class="dialog-actions">' + btn("关闭", "close-dialog") + "</div>");
    dialog.querySelector("input").focus();
  }

  function updateSearch(value) {
    const results = core.query(library(), value).slice(0, 80);
    dialog.querySelector("#search-results").innerHTML = results.length ? results.map(row =>
      '<button type="button" data-action="search-result" data-result="' + e(JSON.stringify(row)) + '"><strong>' +
      e(row.title) + '</strong><span class="meta">' + e(row.summary) + "</span></button>").join("") :
      '<p class="meta">' + (value.trim() ? "没有匹配记录" : "可同时输入多个关键词。") + "</p>";
  }

  const environment = {
    core, getState: () => state, library, findTrip, findVisit, heading, btn, empty, attachments, native, commit, render,
    route, field, form, customDialog, closeDialog, e, message, dayString, newId, validateZone, validateItemTime,
    visitEditor, zoneOptions, getZone: () => viewZone, setZone: zone => { viewZone = zone; },
  };

  function showPhoto(name, url) {
    if (!/^data:image\/png;base64,[A-Za-z0-9+/=]+$/.test(url)) throw new Error("照片预览格式无效。");
    const preview = document.createElement("dialog");
    preview.className = "photo-preview";
    preview.setAttribute("aria-label", name);
    preview.innerHTML = '<div class="dialog-body"><h2>' + e(name) + '</h2><img alt="' + e(name) +
      '" src="' + url + '"><div class="dialog-actions"><button type="button">关闭</button></div></div>';
    preview.querySelector("button").addEventListener("click", () => preview.close());
    preview.addEventListener("close", () => preview.remove(), { once: true });
    document.body.append(preview);
    preview.showModal();
  }

  document.addEventListener("click", async event => {
    const button = event.target.closest("button");
    if (!button || !state) return;
    const { page: destination, action, id, trip } = button.dataset;
    if (destination) { route(destination); return; }
    if (!action) return;
    try {
      switch (action) {
        case "trip": viewZone = ""; route("trips", id); break;
        case "back": route("trips"); break;
        case "new-trip": tripEditor(); break;
        case "edit-trip": tripEditor(findTrip()); break;
        case "new-item": itemEditor(findTrip()); break;
        case "edit-item": itemEditor(findTrip(), findTrip().items.find(row => row.id === id)); break;
        case "new-visit": visitEditor(null, trip); break;
        case "edit-visit": visitEditor(findVisit(id)); break;
        case "visit-jump": route("footprints", undefined, id); break;
        case "close-dialog": closeDialog(); break;
        case "remove-editor": await removeEditor(); break;
        case "search": search(); updateSearch(""); break;
        case "search-result": {
          const row = JSON.parse(button.dataset.result);
          closeDialog(true);
          viewZone = "";
          route(row.type === "footprint" ? "footprints" : "trips", row.tripId, row.id);
          break;
        }
        case "card": planner.openShare(environment, findTrip(), viewZone); break;
        case "share": await planner.saveShare(environment, findTrip()); break;
        case "add-attachment": {
          button.disabled = true;
          const editing = dialogState;
          try {
            const { attachment } = await native("attach");
            if (attachment && dialogState === editing && !editing.attachments.some(row => row.sha256 === attachment.sha256 && row.name === attachment.name)) {
              editing.attachments.push(attachment);
              editing.dirty = true;
              dialog.querySelector("#form-attachments").innerHTML = attachments(editing.attachments, true);
            }
          } finally { button.disabled = false; }
          break;
        }
        case "remove-attachment":
          dialogState.attachments.splice(Number(button.dataset.index), 1);
          dialogState.dirty = true;
          dialog.querySelector("#form-attachments").innerHTML = attachments(dialogState.attachments, true);
          break;
        case "attachment": {
          button.disabled = true;
          const attachment = JSON.parse(button.dataset.attachment);
          try {
            const result = await native("openAttachment", { attachment });
            if (result?.preview) showPhoto(attachment.name, result.preview);
          } finally { button.disabled = false; }
          break;
        }
        case "remove-check":
          await commit(data => {
            const item = data.trips.find(row => row.id === trip);
            item.checklist = item.checklist.filter(row => row.id !== id);
          });
          render();
          break;
        case "footprint-widget": await native("showFootprintWidget"); break;
        case "train-station": route("footprints", undefined, id); break;
        case "open-native-train": await native("openTrain"); break;
        case "import":
        case "pick-legacy": {
          button.disabled = true;
          try {
            while (activeWrite) await activeWrite;
            const oldResult = state.legacyTransferred;
            const operation = native(action === "pick-legacy" ? "pickLegacy" : "importLegacy");
            activeWrite = operation;
            const { library: next, importResult } = await operation;
            if (importResult?.cancelled) break;
            state.library = next;
            state.legacyTransferred = importResult?.transferred ?? oldResult;
            if (importResult?.trainStatus) state.legacyWarning = importResult.trainStatus === "conflict" ?
              "两边的列车进度均有变化。已保留旧列车存档和搞行程当前进度。" : "";
            render();
            const conflict = importResult?.trainStatus === "conflict" ?
              " 两边的列车进度均有变化，旧存档已归档，搞行程的游玩进度已保留。" : "";
            const details = (importResult?.message || ("核对完成，新增 " + (importResult?.added ?? 0) + " 条历史足迹。")) + conflict;
            message(details);
          } finally { activeWrite = null; button.disabled = false; }
          break;
        }
        case "map": {
          const visit = findVisit(id);
          await native("openURL", { url: "https://maps.apple.com/?ll=" + visit.latitude + "," + visit.longitude + "&q=" + encodeURIComponent(visit.title) });
          break;
        }
        default:
          if (!await inbox.action(environment, action, button.dataset)) await planner.action(environment, action, button.dataset, button);
      }
    } catch (error) {
      const target = dialog.open && dialog.querySelector(".form-error");
      if (target) target.textContent = fmtError(error);
      else message(fmtError(error));
    }
  });

  document.addEventListener("input", event => {
    if (event.target.id === "search-input") updateSearch(event.target.value);
    inbox.input(event.target);
    if (event.target.closest("#editor") && dialogState) dialogState.dirty = true;
  });
  document.addEventListener("change", async event => {
    const input = event.target;
    if (input.id === "view-zone") { viewZone = input.value; render(); return; }
    if (input.id === "map-scope") { mapScope = input.value; drawMap(document.querySelector("#visit-map")); return; }
    try {
      if (await inbox.change(environment, input)) return;
      if (input.id === "f-tripId" || input.id === "f-itemId") planner.syncVisitFields(environment, input.form);
      if (!input.dataset.check) return;
      await commit(data => {
        data.trips.find(row => row.id === input.dataset.trip).checklist.find(row => row.id === input.dataset.check).done = input.checked;
      });
      render();
    } catch (error) { render(); message(fmtError(error)); }
  });
  document.addEventListener("submit", async event => {
    event.preventDefault();
    const target = event.target;
    const button = target.querySelector('button[type="submit"]');
    if (button?.disabled) return;
    if (button) button.disabled = true;
    try {
      if (target.id === "editor") await submitEditor(target);
      else if (target.dataset.inboxForm) await inbox.submit(environment, target);
      else if (target.dataset.checkForm) {
        const value = target.elements.text.value.trim();
        if (!value) throw new Error("请输入清单事项。");
        const group = target.elements.group?.value.trim() || "";
        await commit(data => {
          data.trips.find(trip => trip.id === target.dataset.checkForm).checklist.push({ id: newId(), text: value, group, done: false });
        });
        render();
        (Array.from(document.querySelectorAll("[data-check-form]")).find(form => form.dataset.checkForm === target.dataset.checkForm))?.elements.text.focus();
      }
    } catch (error) {
      const failure = dialog.open && dialog.querySelector(".form-error");
      if (failure) failure.textContent = fmtError(error);
      else message(fmtError(error));
    } finally { if (button) button.disabled = false; }
  });
  dialog.addEventListener("cancel", event => { event.preventDefault(); closeDialog(); });
  document.addEventListener("keydown", event => {
    if (!state || dialog.open || !(event.metaKey || event.ctrlKey) || event.key.toLowerCase() !== "k") return;
    event.preventDefault();
    search(); updateSearch("");
  });

  async function start() {
    try {
      state = await native("bootstrap");
      state.deviceZone ||= Intl.DateTimeFormat().resolvedOptions().timeZone || "UTC";
      document.querySelector("#version").textContent = "V" + state.version + "+" + state.build;
      if (/Mac/.test(navigator.userAgent)) document.querySelector("#search-shortcut").textContent = "⌘ K";
      route(...(routePending || ["trips"]));
      setInterval(() => { if (page === "today") planner.updateToday(environment); }, 1000);
    } catch (error) {
      content.innerHTML = '<div class="box"><h1>资料未能打开</h1><p class="lead">' + e(fmtError(error)) + "</p></div>";
    }
  }
  const logo = document.querySelector(".brand img");
  logo.addEventListener("error", () => { logo.src = "../assets/AppIcon.png"; }, { once: true });
  if (typeof window.gaoNative === "function" || window.pywebview?.api?.dispatch) start();
  else window.addEventListener("pywebviewready", start, { once: true });
})();
