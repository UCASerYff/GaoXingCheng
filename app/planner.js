(function (root) {
  "use strict";

  const core = typeof module === "object" && module.exports ? require("./core.js") : root.GaoCore;
  const MINUTE = 60_000;
  const presetTemplates = {
    travel: [["证件", "核对证件和有效期"], ["交通", "确认车票、登机信息和接驳"], ["住宿", "核对入住和退房安排"], ["行李", "打包充电器、药品和换洗用品"]],
    business: [["证件", "准备证件和行程单"], ["工作", "准备会议资料和演示文件"], ["交通", "确认去程和返程预订"], ["报销", "整理发票和报销凭证"]],
    conference: [["会务", "确认注册、签到地点和议程"], ["会务", "准备演讲材料或海报"], ["交通", "核对会场路线和出发时间"], ["行李", "准备电脑、转接器和充电器"]],
  };
  const formatters = new Map();
  let shiftState;

  function escapeHtml(value) {
    return String(value ?? "").replace(/[&<>"']/g, character =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[character]);
  }

  function civilTime(timestamp, zone) {
    if (!formatters.has(zone)) {
      formatters.set(zone, new Intl.DateTimeFormat("en-GB", {
        timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit",
        hour: "2-digit", minute: "2-digit", hourCycle: "h23",
      }));
    }
    const parts = Object.fromEntries(formatters.get(zone).formatToParts(timestamp).map(part => [part.type, part.value]));
    return { date: parts.year.padStart(4, "0") + "-" + parts.month + "-" + parts.day, time: parts.hour + ":" + parts.minute };
  }

  function resolveTime(date, time, zone) {
    try { return time ? core.zoneTime(date, time, zone) : null; }
    catch { return null; }
  }

  function itemTimes(item) {
    const start = resolveTime(item.date, item.startTime, item.zone);
    const end = resolveTime(item.endDate || item.date, item.endTime, item.endZone || item.zone);
    return { start, end, invalid: Boolean(item.startTime && !start || item.endTime && (!end || !start || end.timestamp < start.timestamp)) };
  }

  function inspectTrip(trip) {
    const result = new Map();
    const intervals = [];
    for (const item of trip.items) {
      const { start, end, invalid } = itemTimes(item);
      const hints = [];
      if (invalid) hints.push({ kind: "warning", text: "有时间未能核对，请检查日期和时区" });
      if (item.endZone && item.zone !== item.endZone) hints.push({ kind: "info", text: "跨时区" });
      if (start && end && !invalid) {
        const endInStartZone = civilTime(end.timestamp, item.zone).date;
        if ((item.endDate || item.date) !== item.date || endInStartZone !== item.date) {
          hints.push({ kind: "info", text: "跨午夜或日期变更" });
        }
      }
      if (start?.ambiguous || end?.ambiguous) hints.push({ kind: "info", text: "时钟回拨，使用较早时刻" });
      result.set(item.id, hints);
      if (start && !invalid) {
        const limit = item.kind === "stay" ? start.timestamp : end?.timestamp ?? start.timestamp;
        intervals.push({ item, start: start.timestamp, end: Math.max(limit, start.timestamp + 1) });
        if (item.kind === "stay" && end && end.timestamp !== start.timestamp) {
          intervals.push({ item, start: end.timestamp, end: end.timestamp + 1 });
        }
      }
    }
    intervals.sort((a, b) => a.start - b.start || b.end - a.end);
    const clashing = new Set();
    const flag = (left, right) => {
      if (!clashing.has(left.id)) {
        result.get(left.id).push({ kind: "warning", text: "与「" + right.title + "」时间重叠" });
        clashing.add(left.id);
      }
    };
    let longest;
    for (const current of intervals) {
      if (longest && longest.item.id !== current.item.id && current.start < longest.end) {
        flag(current.item, longest.item);
        flag(longest.item, current.item);
      }
      if (!longest || current.end > longest.end) longest = current;
    }
    return result;
  }

  function itemHints(trip, item, inspection = inspectTrip(trip)) {
    const hints = inspection.get(item.id) || [];
    return hints.length ? '<div class="planner-hints">' + hints.map(hint =>
      '<span class="planner-hint ' + hint.kind + '">' + escapeHtml(hint.text) + "</span>").join("") + "</div>" : "";
  }

  function itemWarnings(trip, item) {
    const items = [...trip.items.filter(row => row.id !== item.id), item];
    return inspectTrip({ ...trip, items }).get(item.id).filter(hint => hint.kind === "warning").map(hint => hint.text);
  }

  function shiftedFields(item, offset) {
    const { start, end } = itemTimes(item);
    const startLocal = civilTime(start.timestamp + offset, item.zone);
    if (resolveTime(startLocal.date, startLocal.time, item.zone)?.timestamp !== start.timestamp + offset) {
      throw new Error("「" + item.title + "」调整后落在时钟回拨的第二个同名时刻。请改为逐项设置。");
    }
    let endDate = "", endTime = "";
    if (end) {
      const endZone = item.endZone || item.zone;
      const endLocal = civilTime(end.timestamp + offset, endZone);
      if (resolveTime(endLocal.date, endLocal.time, endZone)?.timestamp !== end.timestamp + offset) {
        throw new Error("「" + item.title + "」的结束时间调整后落在时钟回拨的第二个同名时刻。");
      }
      endDate = item.endDate || endLocal.date !== startLocal.date ? endLocal.date : "";
      endTime = endLocal.time;
    }
    return { date: startLocal.date, startTime: startLocal.time, endDate, endTime };
  }

  function shiftPlan(trip, anchorId, minutes) {
    if (!Number.isInteger(minutes) || minutes === 0 || Math.abs(minutes) > 43_200) {
      throw new Error("请输入非零整分钟数，最多可提前或推迟 30 天。");
    }
    const anchorIndex = trip.items.findIndex(item => item.id === anchorId);
    const anchor = trip.items[anchorIndex];
    if (!anchor) throw new Error("找不到要改签的安排。");
    const from = itemTimes(anchor);
    if (!from.start || from.invalid) throw new Error("请先设置这项安排的时间和时区。");

    const changes = [];
    let untimed = 0;
    let first = trip.startDate;
    let last = trip.endDate;
    for (const [index, item] of trip.items.entries()) {
      const timing = itemTimes(item);
      if (!timing.start) {
        if (item.date >= anchor.date) untimed++;
        continue;
      }
      if (timing.start.timestamp < from.start.timestamp ||
          timing.start.timestamp === from.start.timestamp && index < anchorIndex) continue;
      if (timing.invalid) throw new Error("「" + item.title + "」的原时间无效。请先核对。");
      const fields = shiftedFields(item, minutes * MINUTE);
      const projectedStart = civilTime(timing.start.timestamp + minutes * MINUTE, trip.homeZone).date;
      const projectedEnd = timing.end ? civilTime(timing.end.timestamp + minutes * MINUTE, trip.homeZone).date : projectedStart;
      first = first < projectedStart ? first : projectedStart;
      last = last > projectedEnd ? last : projectedEnd;
      changes.push({ item, fields, effectiveStart: timing.start.timestamp + minutes * MINUTE });
    }
    changes.sort((left, right) => left.effectiveStart - right.effectiveStart);
    const shifted = new Map(changes.map(change => [change.item.id, change.fields]));
    const inspection = inspectTrip({ ...trip, items: trip.items.map(item => ({ ...item, ...shifted.get(item.id) })) });
    return { changes, startDate: first, endDate: last, untimed, inspection };
  }

  function itemActions(env, trip, item) {
    const attributes = 'data-id="' + env.e(item.id) + '" data-trip="' + env.e(trip.id) + '"';
    return env.btn("记到访", "planner-visit", attributes, "ghost subtle") +
      (item.startTime ? env.btn("改签平移", "planner-shift-open", attributes, "ghost subtle") : "");
  }

  function todaySchedule(library, zone, now) {
    const today = civilTime(now, zone).date;
    const entries = library.trips.flatMap(trip => trip.items.map(item => ({ trip, item, ...itemTimes(item) })));
    const upcoming = entries.filter(entry => entry.start && !entry.invalid && entry.start.timestamp >= now)
      .sort((a, b) => a.start.timestamp - b.start.timestamp);
    const plannedToday = entries.filter(entry => {
      if (!entry.start || entry.invalid) return entry.item.date === today;
      const date = civilTime(entry.start.timestamp, zone).date;
      const endDate = entry.end ? civilTime(entry.end.timestamp, zone).date : date;
      return date <= today && endDate >= today;
    }).sort((a, b) => (a.start?.timestamp ?? Infinity) - (b.start?.timestamp ?? Infinity));
    return { today, next: upcoming[0], plannedToday };
  }

  function countdown(start, now) {
    const remaining = Math.max(0, Math.ceil((start - now) / MINUTE));
    if (remaining === 0) return "到达开始时间";
    const days = Math.floor(remaining / 1440);
    const hours = Math.floor(remaining % 1440 / 60);
    const minutes = remaining % 60;
    return "还有 " + (days ? days + " 天 " : "") + (hours ? hours + " 小时 " : "") + minutes + " 分钟";
  }

  function todayRow(env, row, zone, featured = false) {
    const { e, btn, attachments } = env;
    const { item, trip } = row;
    const displayed = row.invalid ? { date: item.date, text: "时间待核对" } : core.displayTime(item, zone);
    const attrs = 'data-trip="' + e(trip.id) + '" data-id="' + e(item.id) + '"';
    const details = [
      item.origin && item.destination ? item.origin + " → " + item.destination : item.origin || item.destination,
      item.transport, item.venue, item.address, item.confirmation && "预订编号 " + item.confirmation,
    ].filter(Boolean).map(text => '<span>' + e(text) + '</span>').join("");
    return '<article class="planner-today-row"><div><p class="meta">' + e(trip.title) +
      ' · ' + e(core.itemKinds[item.kind]) + '</p><h3>' + e(item.title) +
      '</h3><p class="planner-clock">' + e(displayed.date + " " + displayed.text) + '</p>' +
      (displayed.original ? '<p class="meta">' + e(displayed.original) + '</p>' : "") +
      (featured && row.start ? '<p class="planner-count" id="planner-countdown" data-start="' + row.start.timestamp +
        '">' + e(countdown(row.start.timestamp, Date.now())) + '</p>' : "") +
      '<div class="planner-today-details">' + details + '</div>' + attachments(item.attachments) +
      '</div><div>' + btn("查看安排", "planner-jump", attrs, "ghost subtle") + "</div></article>";
  }

  function todayBody(env, schedule, zone) {
    const next = schedule.next;
    return '<section class="box"><div class="section-header"><h2>下一项</h2></div>' +
      (next ? todayRow(env, next, zone, true) : '<p class="meta">没有已定时的后续安排。</p>') +
      '</section><section class="box day"><div class="section-header"><h2>今天的安排</h2></div>' +
      (schedule.plannedToday.length ? schedule.plannedToday.map(row => todayRow(env, row, zone)).join("") :
        '<p class="meta">今天没有安排。</p>') + "</section>";
  }

  function todaySignature(schedule) {
    return [schedule.today, schedule.next?.trip.id, schedule.next?.item.id].join("|");
  }

  function todayPage(env) {
    const zone = env.getState().deviceZone;
    const schedule = todaySchedule(env.library(), zone, Date.now());
    return env.heading("今天", schedule.today + " · " + zone) + '<div id="planner-today" data-day="' + env.e(schedule.today) + '" data-schedule="' +
      env.e(todaySignature(schedule)) + '">' + todayBody(env, schedule, zone) + "</div>";
  }

  function updateToday(env) {
    const node = document.querySelector("#planner-today");
    if (!node) return;
    const now = Date.now();
    const clock = node.querySelector("#planner-countdown");
    const zone = env.getState().deviceZone;
    if (clock) clock.textContent = countdown(Number(clock.dataset.start), now);
    if (!document.querySelector("dialog[open]") &&
        (civilTime(now, zone).date !== node.dataset.day || clock && Number(clock.dataset.start) < now)) {
      const schedule = todaySchedule(env.library(), zone, now);
      const signature = todaySignature(schedule);
      if (node.dataset.schedule !== signature) env.render();
    }
  }

  function groupedChecklist(checklist) {
    const byGroup = new Map();
    for (const row of checklist) {
      const group = (row.group || "").trim();
      if (!byGroup.has(group)) byGroup.set(group, []);
      byGroup.get(group).push(row);
    }
    return [...byGroup.entries()].sort(([a], [b]) => Number(!a) - Number(!b));
  }

  function checklistRows(env, trip) {
    const groups = groupedChecklist(trip.checklist);
    const id = env.e(trip.id);
    return groups.map(([group, rows]) => '<section class="planner-check-group">' +
      (group || groups.length > 1 ? '<h3>' + env.e(group || "未分组") + '</h3>' : "") +
      rows.map(row => '<div class="check-row"><input aria-label="' + env.e(row.text) + '" type="checkbox" data-check="' +
        env.e(row.id) + '" data-trip="' + id + '"' + (row.done ? " checked" : "") + "><span>" + env.e(row.text) +
        "</span>" + env.btn("分组", "planner-check-edit", 'data-id="' + env.e(row.id) + '" data-trip="' + id + '"', "ghost subtle") +
        env.btn("移除", "remove-check", 'data-id="' + env.e(row.id) + '" data-trip="' + id + '"', "ghost subtle") + "</div>").join("") +
      "</section>").join("");
  }

  function checklistGroupField(trip) {
    const id = "planner-groups-" + escapeHtml(trip.id);
    const groups = groupedChecklist(trip.checklist).map(([group]) => group).filter(Boolean);
    return '<input class="planner-group-input" name="group" list="' + id +
      '" maxlength="60" aria-label="分组" placeholder="分组（可选）"><datalist id="' + id + '">' +
      groups.map(group => '<option value="' + escapeHtml(group) + '"></option>').join("") + "</datalist>";
  }

  function checklistExtras(env, trip) {
    const attrs = 'data-trip="' + env.e(trip.id) + '"';
    return '<div class="inline-actions planner-check-actions">' +
      env.btn("套用模板或复制", "planner-check-open", attrs, "ghost subtle") +
      (trip.checklist.length ? env.btn("存为模板", "planner-template-open", attrs, "ghost subtle") : "") + "</div>";
  }

  function checklistSourceOptions(library, exceptId) {
    const entries = Object.keys(presetTemplates).map(kind => ["preset:" + kind, core.tripKinds[kind] + "模板"]);
    if (exceptId === undefined) entries.unshift(["", "从空白开始"]);
    entries.push(...(library.checklistTemplates || []).map(template => ["template:" + template.id, "已保存 · " + template.title]));
    entries.push(...library.trips.filter(trip => trip.id !== exceptId && trip.checklist.length)
      .map(trip => ["trip:" + trip.id, "从行程复制 · " + trip.title]));
    return Object.fromEntries(entries);
  }

  function sourceRows(library, reference) {
    if (!reference) return [];
    const separator = reference.indexOf(":");
    const kind = reference.slice(0, separator);
    const id = reference.slice(separator + 1);
    if (kind === "preset" && Object.hasOwn(presetTemplates, id)) return presetTemplates[id].map(([group, text]) => ({ group, text }));
    if (kind === "template") return library.checklistTemplates?.find(template => template.id === id)?.rows;
    if (kind === "trip") return library.trips.find(trip => trip.id === id)?.checklist;
    return [];
  }

  function checklistCopy(library, reference, existing, newId) {
    const source = sourceRows(library, reference);
    if (!source) throw new Error("找不到所选清单。");
    const key = row => (row.group || "").trim().normalize("NFKC") + "\n" + row.text.trim().normalize("NFKC");
    const used = new Set(existing.map(key));
    const rows = [];
    for (const row of source) {
      const signature = key(row);
      if (used.has(signature)) continue;
      used.add(signature);
      rows.push({ id: newId(), text: row.text, group: row.group || "", done: false });
    }
    return rows;
  }

  function readableDate(visit) {
    const value = (visit.visitedAt || "").slice(0, 10);
    return /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : "";
  }

  function planAndVisits(trip, visits) {
    const index = new Map();
    const itemDays = new Map();
    const itemStarts = new Map();
    const bucket = date => {
      if (!index.has(date)) index.set(date, { date, items: [], visits: [] });
      return index.get(date);
    };
    for (const item of trip.items) {
      const start = itemTimes(item).start;
      const day = start ? civilTime(start.timestamp, trip.homeZone).date : item.date;
      itemDays.set(item.id, day);
      itemStarts.set(item.id, start?.timestamp ?? Infinity);
      bucket(day).items.push(item);
    }
    for (const visit of visits) {
      if (visit.tripId !== trip.id) continue;
      bucket(itemDays.get(visit.itemId) || visit.day || readableDate(visit)).visits.push(visit);
    }
    if (!index.size) bucket(trip.startDate);
    for (const day of index.values()) day.items.sort((a, b) => itemStarts.get(a.id) - itemStarts.get(b.id));
    return [...index.values()].sort((left, right) => {
      if (!left.date) return 1;
      if (!right.date) return -1;
      return left.date.localeCompare(right.date);
    });
  }

  function tripExtras(env, trip) {
    const days = planAndVisits(trip, env.library().footprints);
    const itemById = new Map(trip.items.map(item => [item.id, item]));
    const details = days.map(day => {
      const linked = new Set(day.visits.filter(visit => itemById.has(visit.itemId)).map(visit => visit.itemId));
      const caption = day.date || "日期未指定";
      const attrs = 'data-trip="' + env.e(trip.id) + '" data-day="' + env.e(day.date) + '"';
      return '<details class="planner-review-day"><summary><span>' + env.e(caption) +
        '</span><span class="meta">' + day.items.length + ' 项计划 · ' + linked.size + ' 项已到访 · ' +
        day.visits.length + ' 条到访记录</span></summary>' +
        '<div class="planner-review-rows">' + (day.items.length ? day.items.map(item =>
          '<div class="planner-review-row"><span>' + env.e(item.title) + '</span><span class="meta">' +
          (linked.has(item.id) ? "有到访记录" : "无到访记录") + '</span></div>').join("") : "") +
        day.visits.map(visit => '<div class="planner-visit-summary"><div>' +
          env.btn(visit.title, "visit-jump", 'data-id="' + env.e(visit.id) + '"', "ghost") +
          '<span class="meta">' + env.e(itemById.get(visit.itemId)?.title || (readableDate(visit) !== day.date ? readableDate(visit) : "")) +
          '</span></div>' + (visit.notes ? '<p>' + env.e(visit.notes) + '</p>' : "") +
          env.attachments(visit.attachments) + '</div>').join("") +
        (day.date ? env.btn("添加当天到访", "planner-visit", attrs, "ghost subtle") : "") + "</div></details>";
    }).join("");
    return '<section class="box day"><div class="section-header"><h2>计划与到访</h2></div>' + details + '</section>';
  }

  function itemOptions(trip) {
    return Object.fromEntries([["", "仅关联行程或日期"], ...(trip?.items || []).map(item => [item.id, item.date + " · " + item.title])]);
  }

  function visitFields(env, trip, visit, defaults = {}) {
    const match = trip?.items.some(item => item.id === (visit?.itemId || defaults.itemId));
    const editItemId = match ? visit?.itemId || defaults.itemId : "";
    const disabled = trip ? "" : "disabled";
    return env.field("itemId", "关联停靠点", editItemId, { options: itemOptions(trip), full: true, extra: disabled }) +
      env.field("day", "关联行程日期", visit?.day || defaults.day, { type: "date",
        full: true, hint: "关联停靠点后，归属日期跟随该安排。", extra: editItemId ? "disabled" : disabled });
  }

  function syncVisitFields(env, form) {
    const trip = env.findTrip(form.elements.tripId.value);
    const item = form.elements.itemId;
    const day = form.elements.day;
    if (!item || !day) return;
    const prior = item.value;
    item.innerHTML = Object.entries(itemOptions(trip)).map(([key, label]) =>
      '<option value="' + env.e(key) + '">' + env.e(label) + '</option>').join("");
    if ([...item.options].some(option => option.value === prior)) item.value = prior;
    item.disabled = !trip;
    day.disabled = !trip || Boolean(item.value);
    if (day.disabled) day.value = "";
  }

  function makeShare(trip, visits, viewZone, options = {}) {
    const day = options.day || "";
    const review = options.mode === "review";
    const lines = [trip.title + (review ? " · 回顾" : ""), day || (trip.startDate + " 至 " + trip.endDate),
      "分组时区 " + trip.homeZone];
    if (options.notes && trip.notes) lines.push(trip.notes);
    const selectedDays = planAndVisits(trip, visits).filter(bucket => !day || bucket.date === day);
    for (const bucket of selectedDays) {
      lines.push("", bucket.date || "日期未指定");
      const visitedIds = new Set(bucket.visits.map(visit => visit.itemId).filter(Boolean));
      for (const item of bucket.items) {
        const displayed = core.displayTime(item, viewZone || "");
        lines.push("  " + displayed.date + " " + displayed.text + (displayed.zone ? " " + displayed.zone : "") +
          " · " + item.title + (review ? (visitedIds.has(item.id) ? " · 已记录到访" : " · 无到访记录") : ""));
        const details = [displayed.original];
        if (options.details !== false) {
          details.push(item.transport, item.venue, item.origin && item.destination ? item.origin + " → " + item.destination : item.origin || item.destination);
        }
        if (options.addresses) details.push(item.address);
        if (options.reservations && item.confirmation) details.push("预订编号 " + item.confirmation);
        if (options.notes) details.push(item.notes);
        if (options.attachmentNames && item.attachments?.length) details.push("附件 " + item.attachments.map(file => file.name).join("、"));
        for (const detail of details.filter(Boolean)) lines.push("    " + detail);
      }
      if (review && bucket.visits.length) {
        lines.push("  到访记录");
        for (const visit of bucket.visits) {
          lines.push("    " + [visit.title, readableDate(visit), options.addresses ? visit.address : ""].filter(Boolean).join(" · "));
          if (options.notes && visit.notes) lines.push("      " + visit.notes);
          if (options.attachmentNames && visit.attachments?.length) lines.push("      附件 " + visit.attachments.map(file => file.name).join("、"));
        }
      }
    }
    if (options.checklist !== false && trip.checklist.length) {
      lines.push("", "行前清单");
      for (const [group, rows] of groupedChecklist(trip.checklist)) {
        if (group) lines.push("  " + group);
        for (const row of rows) lines.push((row.done ? "[x] " : "[ ] ") + row.text);
      }
    }
    return lines.join("\n").trimEnd() + "\n";
  }

  function currentDialog() { return document.querySelector("#dialog"); }

  function modalAction(env, label, action, attrs = "") {
    return '<p class="form-error" role="alert"></p><div class="dialog-actions">' +
      env.btn("关闭", "close-dialog") + env.btn(label, action, attrs, "primary") + "</div>";
  }

  function openShare(env, trip, viewZone) {
    const dates = planAndVisits(trip, env.library().footprints).map(bucket => bucket.date).filter(Boolean);
    const options = Object.fromEntries([["", "全部日期"], ...dates.map(date => [date, date])]);
    const checkbox = (id, caption, checked = false) => '<label class="planner-share-check"><input type="checkbox" id="' +
      id + '"' + (checked ? " checked" : "") + '><span>' + env.e(caption) + '</span></label>';
    env.customDialog("离线卡与分享",
      '<div class="fields">' + env.field("shareDate", "选择日期", "", { options }) +
      env.field("shareMode", "导出内容", "plan", { options: { plan: "行程卡", review: "计划与到访回顾" } }) + '</div>' +
      '<fieldset class="planner-share-fields"><legend>分享字段</legend>' +
      checkbox("share-details", "交通和地点名称", true) + checkbox("share-checklist", "行前清单", true) +
      checkbox("share-addresses", "完整地址") + checkbox("reservations", "预订编号") +
      checkbox("share-notes", "备注") + checkbox("share-attachments", "附件文件名") + '</fieldset>' +
      '<textarea id="card-preview" readonly aria-label="行程卡预览"></textarea>' +
      '<p class="meta">导出纯文本，附件文件留在本机。</p>' + modalAction(env, "保存分享文件", "share"));
    const dialog = currentDialog();
    const checked = id => dialog.querySelector("#" + id).checked;
    const update = () => {
      dialog.querySelector("#card-preview").value = makeShare(trip, env.library().footprints, viewZone, {
        day: dialog.querySelector("#f-shareDate").value, mode: dialog.querySelector("#f-shareMode").value,
        details: checked("share-details"), checklist: checked("share-checklist"), addresses: checked("share-addresses"),
        reservations: checked("reservations"), notes: checked("share-notes"), attachmentNames: checked("share-attachments"),
      });
    };
    dialog.querySelectorAll("input,select").forEach(field => field.addEventListener("change", update));
    update();
  }

  async function saveShare(env, trip) {
    const dialog = currentDialog();
    const title = trip.title.replace(/[<>:"\/\\|?*\u0000-\u001f]/g, "_").slice(0, 65).trim() || "行程卡";
    const day = dialog.querySelector("#f-shareDate").value;
    const review = dialog.querySelector("#f-shareMode").value === "review";
    const suffix = (day ? "-" + day : "") + (review ? "-回顾" : "");
    const result = await env.native("share", { name: title + suffix + ".txt", text: dialog.querySelector("#card-preview").value });
    if (result.saved) env.message(review ? "回顾已保存。" : "行程卡已保存。");
  }

  function openShift(env, data) {
    const trip = env.findTrip(data.trip);
    const item = trip?.items.find(row => row.id === data.id);
    if (!item) throw new Error("找不到所选安排。");
    const attrs = 'data-trip="' + env.e(trip.id) + '" data-id="' + env.e(item.id) + '"';
    shiftState = undefined;
    env.customDialog("改签与批量平移",
      '<p class="meta">从「' + env.e(item.title) + '」起调整已定时的安排，各项保留原时区和时长。</p>' +
      '<div class="planner-shift-controls">' + env.field("shiftMinutes", "平移分钟", "", { type: "number",
        hint: "负数提前，正数推迟。", required: true, extra: 'min="-43200" max="43200" step="1"' }) +
      env.btn("预览调整", "planner-shift-preview", attrs) + '</div><div id="planner-shift-review"></div>' +
      '<p class="form-error" role="alert"></p><div class="dialog-actions">' + env.btn("关闭", "close-dialog") +
      '<button type="button" class="primary" data-action="planner-shift-commit" ' + attrs + ' hidden>应用调整</button></div>');
    const dialog = currentDialog();
    dialog.querySelector("#f-shiftMinutes").addEventListener("input", () => {
      shiftState = undefined;
      dialog.querySelector("#planner-shift-review").replaceChildren();
      dialog.querySelector('[data-action="planner-shift-commit"]').hidden = true;
      dialog.querySelector(".form-error").textContent = "";
    });
  }

  function showShiftPreview(env, data) {
    const dialog = currentDialog();
    const trip = env.findTrip(data.trip);
    const minutes = Number(dialog.querySelector("#f-shiftMinutes").value);
    const plan = shiftPlan(trip, data.id, minutes);
    shiftState = { plan, tripId: trip.id, revision: env.library().revision };
    const brief = plan.changes.length + " 项安排将调整" + (plan.untimed ? " · " + plan.untimed + " 项待定时间保留" : "");
    const range = plan.startDate !== trip.startDate || plan.endDate !== trip.endDate ?
      '<p class="meta">行程日期会扩展到 ' + env.e(plan.startDate + " 至 " + plan.endDate) + '</p>' : "";
    const rows = plan.changes.map(({ item, fields }) => {
      const oldTime = core.displayTime(item, "");
      const newTime = core.displayTime({ ...item, ...fields }, "");
      return '<div class="planner-shift-row"><strong>' + env.e(item.title) + '</strong><div>' +
        '<span>' + env.e(oldTime.date + " " + oldTime.text) + '</span><span aria-hidden="true"> → </span><span>' +
        env.e(newTime.date + " " + newTime.text) + '</span></div>' + itemHints(trip, item, plan.inspection) + '</div>';
    }).join("");
    dialog.querySelector("#planner-shift-review").innerHTML = '<p class="meta">' + env.e(brief) + '</p>' + range + rows;
    dialog.querySelector(".form-error").textContent = "";
    dialog.querySelector('[data-action="planner-shift-commit"]').hidden = false;
  }

  async function applyShift(env, data) {
    const pending = shiftState;
    if (!pending || pending.tripId !== data.trip) throw new Error("请先预览调整。");
    const revisions = new Map(pending.plan.changes.map(change => [change.item.id, change.fields]));
    await env.commit(library => {
      if (library.revision !== pending.revision) throw new Error("行程已变化，请重新预览。");
      const trip = library.trips.find(row => row.id === pending.tripId);
      trip.items = trip.items.map(item => revisions.has(item.id) ? { ...item, ...revisions.get(item.id) } : item);
      trip.startDate = pending.plan.startDate;
      trip.endDate = pending.plan.endDate;
    });
    shiftState = undefined;
    env.closeDialog(true);
    env.route("trips", data.trip, data.id);
    env.message("已调整 " + revisions.size + " 项安排。");
  }

  function openChecklist(env, trip) {
    const attrs = 'data-trip="' + env.e(trip.id) + '"';
    env.customDialog("套用清单模板或复制",
      env.field("checkSource", "清单来源", "", { options: checklistSourceOptions(env.library(), trip.id), full: true }) +
      '<p class="meta">复制时保留分组，完成状态重新勾选。同组同名事项自动跳过。</p>' +
      modalAction(env, "添加到清单", "planner-check-apply", attrs));
  }

  async function applyChecklist(env, data) {
    const source = currentDialog().querySelector("#f-checkSource").value;
    let added = 0;
    await env.commit(library => {
      const trip = library.trips.find(row => row.id === data.trip);
      const rows = checklistCopy(library, source, trip.checklist, env.newId);
      trip.checklist.push(...rows);
      added = rows.length;
    });
    env.closeDialog(true);
    env.render();
    env.message(added ? "已添加 " + added + " 项清单。" : "已有这些清单事项。");
  }

  function openTemplate(env, trip) {
    env.customDialog("保存清单模板", env.field("templateTitle", "模板名称", trip.title, { max: 80, required: true, full: true }) +
      '<p class="meta">模板保留事项和分组，可应用到其他行程。</p>' +
      modalAction(env, "保存模板", "planner-template-save", 'data-trip="' + env.e(trip.id) + '"'));
  }

  async function saveTemplate(env, data) {
    const title = currentDialog().querySelector("#f-templateTitle").value.trim();
    if (!title || title.length > 80) throw new Error("请输入 1 至 80 字的模板名称。");
    const existing = env.library().checklistTemplates?.find(row => row.title === title);
    if (existing && !window.confirm("替换同名模板「" + title + "」？")) return;
    await env.commit(library => {
      const trip = library.trips.find(row => row.id === data.trip);
      const templates = library.checklistTemplates ||= [];
      const template = templates.find(row => row.id === existing?.id);
      const rows = trip.checklist.map(row => ({ id: env.newId(), text: row.text, group: row.group || "" }));
      if (template) template.rows = rows;
      else templates.push({ id: env.newId(), title, rows });
    });
    env.closeDialog(true);
    env.message("清单模板已保存。");
  }

  function openChecklistEdit(env, data) {
    const trip = env.findTrip(data.trip);
    const row = trip.checklist.find(entry => entry.id === data.id);
    env.customDialog("调整清单事项",
      '<div class="fields">' + env.field("checkText", "事项", row.text, { max: 160, required: true }) +
      env.field("checkGroup", "分组", row.group, { max: 60 }) + "</div>" +
      modalAction(env, "保存", "planner-check-save", 'data-trip="' + env.e(trip.id) + '" data-id="' + env.e(row.id) + '"'));
  }

  async function saveChecklistEdit(env, data) {
    const dialog = currentDialog();
    const text = dialog.querySelector("#f-checkText").value.trim();
    const group = dialog.querySelector("#f-checkGroup").value.trim();
    if (!text || text.length > 160 || group.length > 60) throw new Error("请核对事项和分组。");
    await env.commit(library => {
      const row = library.trips.find(trip => trip.id === data.trip).checklist.find(entry => entry.id === data.id);
      Object.assign(row, { text, group });
    });
    env.closeDialog(true);
    env.render();
  }

  async function action(env, name, data) {
    switch (name) {
      case "planner-jump": env.route("trips", data.trip, data.id); break;
      case "planner-visit": {
        const item = data.id ? env.findTrip(data.trip)?.items.find(row => row.id === data.id) : null;
        env.visitEditor(null, data.trip, { itemId: item?.id, day: data.day, title: item?.destination || item?.venue || item?.title });
        break;
      }
      case "planner-shift-open": openShift(env, data); break;
      case "planner-shift-preview": showShiftPreview(env, data); break;
      case "planner-shift-commit": await applyShift(env, data); break;
      case "planner-check-open": openChecklist(env, env.findTrip(data.trip)); break;
      case "planner-check-apply": await applyChecklist(env, data); break;
      case "planner-template-open": openTemplate(env, env.findTrip(data.trip)); break;
      case "planner-template-save": await saveTemplate(env, data); break;
      case "planner-check-edit": openChecklistEdit(env, data); break;
      case "planner-check-save": await saveChecklistEdit(env, data); break;
      default: return false;
    }
    return true;
  }

  const api = { action, todayPage, todaySchedule, updateToday, inspectTrip, itemHints, itemWarnings, itemActions, shiftPlan,
    checklistExtras, checklistRows, checklistGroupField, checklistSourceOptions, checklistCopy,
    tripExtras, planAndVisits, visitFields, syncVisitFields, makeShare, openShare, saveShare };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.GaoPlanner = api;
})(typeof globalThis === "object" ? globalThis : this);
