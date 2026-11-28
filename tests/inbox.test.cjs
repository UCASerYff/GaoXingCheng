const test = require("node:test");
const assert = require("node:assert/strict");
const inbox = require("../app/inbox-core.js");

test("reads order text and does not invent location time zone or missing information", () => {
  const [draft] = inbox.extractLocalText("航班 MU502\n2026年11月29日 08:15\n预订编号 A5X-9T\n地址：浦东机场");
  assert.equal(draft.kind, "transit");
  assert.equal(draft.transport, "MU502");
  assert.equal(draft.date, "2026-11-29");
  assert.equal(draft.startTime, "08:15");
  assert.equal(draft.zone, "");
  assert.equal(draft.confirmation, "A5X-9T");
  assert.equal(draft.address, "浦东机场");
});

test("unfolds calendar properties, preserves event zones and ignores alarm and cancelled event", () => {
  const raw = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:cross-zone", 'DTSTART;TZID="Asia/Tokyo":20261129T095000',
    "DTEND:20261129T024500Z", 'SUMMARY:Airport "Express', "LOCATION:Airport\\, Gate 4", "DESCRIPTION:Bring",
    "  passport", "BEGIN:VALARM", "DESCRIPTION:Reminder", "END:VALARM", "END:VEVENT",
    "BEGIN:VEVENT", "UID:series", "RECURRENCE-ID:20261201T120000", "DTSTART:20261201T120000", "SUMMARY:Review",
    "RRULE:FREQ=DAILY", "END:VEVENT", "BEGIN:VEVENT", "STATUS:CANCELLED", "SUMMARY:Cancelled", "END:VEVENT", "END:VCALENDAR",
  ].join("\r\n");
  const { rows, warnings } = inbox.parseICS(raw, "trip.ics");
  assert.equal(rows.length, 2);
  assert.equal(rows[0].title, 'Airport "Express');
  assert.equal(rows[0].zone, "Asia/Tokyo");
  assert.equal(rows[0].endZone, "UTC");
  assert.equal(rows[0].address, "Airport, Gate 4");
  assert.equal(rows[0].notes, "Bring passport");
  assert.match(rows[1].importKey, /^ics:/);
  assert(warnings.some(value => value.includes("时区")));
  assert(warnings.some(value => value.includes("重复")));
});

test("keeps draft source flexible while stripping credentials, query and fragment", () => {
  const draft = inbox.normalDraft({
    title: "双城航班", source: "https://myuser:mypassword@example.com/order?key=secret#other", attachments: ["wrong"],
    kind: "unknown", origin: "上海", zone: null,
  });
  assert.equal(draft.source, "https://example.com/order");
  assert.equal(draft.kind, "note");
  assert.equal(draft.origin, "上海");
  assert.equal(draft.zone, "");
  assert.deepEqual(draft.attachments, []);
});

test("deduplicates repeats both before and after transfer to a trip", () => {
  const row = inbox.normalDraft({ title: "测试车次", kind: "transit", confirmation: "T-590", source: "first" });
  const data = { trips: [{ items: [] }] };
  let id = 0;
  const next = () => String(++id);
  assert.deepEqual(inbox.addDrafts(data, [row, { ...row, source: "second" }], next), { added: 1, duplicates: 1 });
  assert.deepEqual(inbox.addDrafts(data, [row], next), { added: 0, duplicates: 1 });
  data.trips[0].items.push(data.inbox.pop());
  assert.deepEqual(inbox.addDrafts(data, [row], next), { added: 0, duplicates: 1 });
  assert.deepEqual(inbox.addDrafts(data, [{ ...row, confirmation: "T-591" }], next), { added: 1, duplicates: 0 });
});
