(function (root) {
  "use strict";

  const LIMIT = 128;
  const kinds = new Set(["transit", "stay", "venue", "activity", "note"]);
  const limits = {
    title: 180, kind: 20, date: 10, startTime: 5, zone: 100, endDate: 10, endTime: 5, endZone: 100,
    transport: 250, origin: 250, destination: 250, venue: 250, address: 250, confirmation: 250,
    checkIn: 40, checkOut: 40, notes: 3000, source: 500, importKey: 220,
  };

  function clean(value, size) {
    return typeof value === "string" ? value.replace(/\0/g, "").trim().slice(0, size) : "";
  }

  function normalDraft(detail = {}) {
    const item = Object.fromEntries(Object.entries(limits).map(([key, size]) => [key, clean(detail[key], size)]));
    if (!kinds.has(item.kind)) item.kind = "note";
    if (!item.source && detail.source && typeof detail.source === "object") {
      item.source = clean(detail.source.url || detail.source.label, limits.source);
    }
    if (/^https?:\/\//i.test(item.source)) {
      try {
        const url = new URL(item.source);
        url.username = ""; url.password = ""; url.search = ""; url.hash = "";
        item.source = url.href;
      } catch { item.source = ""; }
    }
    const attachments = Array.isArray(detail.attachments) ? detail.attachments : [];
    item.attachments = attachments.filter(file => file && typeof file.name === "string" &&
      /^[a-f0-9]{64}$/.test(file.sha256 || "") && Number.isSafeInteger(file.size) && file.size >= 0).slice(0, 30);
    return item;
  }

  function fingerprint(text) {
    let left = 0x811c9dc5, right = 0xc85ebb07;
    for (const char of text.normalize("NFC")) {
      const code = char.codePointAt(0);
      left = Math.imul(left ^ code, 16777619);
      right = Math.imul(right ^ code, 1597334677);
    }
    return [left, right].map(value => (value >>> 0).toString(16).padStart(8, "0")).join("");
  }

  function keyFor(row) {
    const data = normalDraft(row);
    if (data.importKey) return data.importKey;
    delete data.importKey;
    delete data.source;
    data.attachments = data.attachments.map(file => file.sha256).sort();
    const detail = JSON.stringify(data).replace(/\s+/g, " ").toLocaleLowerCase();
    return "draft:" + fingerprint(detail);
  }

  function addDrafts(library, rows, identifier, now = new Date().toISOString()) {
    library.inbox ||= [];
    const keys = new Set([...library.inbox, ...library.trips.flatMap(trip => trip.items)]
      .map(row => row.importKey).filter(Boolean));
    let added = 0, duplicates = 0;
    for (const detail of rows.slice(0, LIMIT)) {
      const record = normalDraft(detail);
      const key = keyFor(record);
      if (keys.has(key)) { duplicates++; continue; }
      if (library.inbox.length >= 2000) throw new Error("收件箱已满，请先整理已有草稿。");
      keys.add(key);
      library.inbox.push({ ...record, id: identifier(), createdAt: now, importKey: key });
      added++;
    }
    return { added, duplicates };
  }

  function inferKind(text) {
    if (/航班|登机|出发|车次|高铁|列车|船票|机票|flight|train|rail/i.test(text)) return "transit";
    if (/酒店|公寓|入住|退房|住宿|hotel|check.?in|check.?out/i.test(text)) return "stay";
    if (/会议|会场|论坛|学术|会务|conference|meeting/i.test(text)) return "venue";
    return "note";
  }

  function dateString(year, month, day) {
    const text = String(year).padStart(4, "0") + "-" + String(month).padStart(2, "0") + "-" + String(day).padStart(2, "0");
    try { return new Date(text + "T00:00:00Z").toISOString().slice(0, 10) === text ? text : ""; }
    catch { return ""; }
  }

  function clock(hour, minute) {
    return Number(hour) < 24 && Number(minute) < 60 ? hour.padStart(2, "0") + ":" + minute : "";
  }

  function extractLocalText(text) {
    const note = clean(text, 3000);
    if (!note) throw new Error("请粘贴确认短信、订单或行程文字。");
    const first = note.split(/\r?\n/).find(part => part.trim()) || "";
    const date = /\b(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})日?/.exec(note);
    const time = /(?:^|[^\d])([01]?\d|2[0-3]):([0-5]\d)(?=\D|$)/.exec(note);
    const booked = /(?:预订编号|预订号|订单号|确认号|Booking(?:\s+reference)?|Confirmation)\s*[:：#]?\s*([A-Z0-9][A-Z0-9-]{2,30})/i.exec(note);
    const address = /(?:地址|address)\s*[:：]\s*([^\r\n]+)/i.exec(note);
    const route = /([^，。;\r\n]{1,60})\s*(?:→|->|至)\s*([^，。;\r\n]{1,60})/.exec(note);
    const transport = /(?:航班|车次|flight|train)\s*[:：]?\s*([A-Z0-9-]{2,14})/i.exec(note);
    return [normalDraft({
      title: clean(first, 100), kind: inferKind(first + " " + note), date: date ? dateString(...date.slice(1)) : "",
      startTime: time ? clock(time[1], time[2]) : "", confirmation: booked?.[1], address: address?.[1],
      origin: route?.[1], destination: route?.[2], transport: transport?.[1], notes: note, source: "粘贴的订单文字",
      importKey: "text:" + fingerprint(note.replace(/\r\n/g, "\n")),
    })];
  }

  function unescapeText(raw) {
    return raw.replace(/\\([\\,;nN])/g, (_, char) => char === "n" || char === "N" ? "\n" : char);
  }

  function calendarLine(line) {
    let quoted = false, separator = -1;
    for (let index = 0; index < line.length; index++) {
      if (line[index] === '"') quoted = !quoted;
      if (line[index] === ":" && !quoted) { separator = index; break; }
    }
    if (separator < 0) return null;
    const head = line.slice(0, separator);
    const [name, ...params] = head.split(";");
    const timezone = params.find(value => value.toUpperCase().startsWith("TZID="))?.slice(5).replace(/^"|"$/g, "");
    return { name: name.toUpperCase(), timezone, text: line.slice(separator + 1) };
  }

  function calendarTime(row) {
    if (!row) return {};
    const parsed = /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z?))?$/.exec(row.text);
    if (!parsed) return {};
    return {
      date: dateString(parsed[1], parsed[2], parsed[3]),
      clock: parsed[4] ? clock(parsed[4], parsed[5]) : "",
      zone: parsed[7] === "Z" ? "UTC" : row.timezone || "",
    };
  }

  function parseICS(raw, name = "") {
    if (typeof raw !== "string" || raw.length > 1024 * 1024 || !/(?:^|\n)BEGIN:VCALENDAR\s*(?:\r?\n|$)/i.test(raw.replace(/^\uFEFF/, ""))) {
      throw new Error("请选择有效且不超过 1 MiB 的 .ics 日历文件。");
    }
    const rows = [], warnings = new Set();
    let event = null, nested = 0;
    const lines = raw.replace(/\r?\n[ \t]/g, "").split(/\r?\n/);
    for (const line of lines) {
      const upper = line.toUpperCase();
      if (upper === "BEGIN:VEVENT" && !event) { event = new Map(); nested = 0; continue; }
      if (!event) continue;
      if (upper === "END:VEVENT" && nested === 0) {
        const value = key => unescapeText(event.get(key)?.text || "");
        if (value("STATUS").toUpperCase() !== "CANCELLED") {
          const start = calendarTime(event.get("DTSTART"));
          const end = calendarTime(event.get("DTEND"));
          const title = value("SUMMARY");
          const address = value("LOCATION");
          const notes = value("DESCRIPTION");
          const uid = value("UID");
          const recurrence = value("RECURRENCE-ID");
          if (event.has("RRULE")) warnings.add("重复事件按文件中明确列出的日期导入。");
          if (start.clock && !start.zone) warnings.add("有日历项目缺少时区，需要校对。");
          if (!start.date) warnings.add("有日历项目缺少可识别日期，需要校对。");
          rows.push(normalDraft({ title, kind: inferKind(title + " " + address), date: start.date,
            startTime: start.clock, zone: start.zone, endDate: end.clock ? end.date : "", endTime: end.clock,
            endZone: end.clock ? end.zone : "", address, notes, source: "日历 · " + name,
            importKey: uid ? "ics:" + fingerprint(uid + "|" + recurrence) : "",
          }));
        }
        event = null;
        if (rows.length >= LIMIT) { warnings.add("此次最多读取 " + LIMIT + " 个项目。"); break; }
        continue;
      }
      if (upper.startsWith("BEGIN:")) { nested++; continue; }
      if (upper.startsWith("END:")) { nested = Math.max(0, nested - 1); continue; }
      if (!nested) {
        const row = calendarLine(line);
        if (row && !event.has(row.name)) event.set(row.name, row);
      }
    }
    if (event) warnings.add("末尾有未完整关闭的日历事件。");
    if (!rows.length) throw new Error("该日历没有可以导入的活动。");
    return { rows, warnings: [...warnings] };
  }

  const api = { normalDraft, keyFor, addDrafts, extractLocalText, parseICS, dateString };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.GaoInboxCore = api;
})(typeof globalThis === "object" ? globalThis : this);
