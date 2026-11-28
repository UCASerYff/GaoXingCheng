const test = require("node:test");
const assert = require("node:assert/strict");
const planner = require("../app/planner.js");
const core = require("../app/core.js");

function item(id, startTime, endTime = "", additions = {}) {
  return { id, title: id, kind: "activity", date: "2026-11-28", startTime, endTime, endDate: "", zone: "Asia/Shanghai", attachments: [], ...additions };
}

function trip(items, additions = {}) {
  return { id: "trip", title: "工作行程", homeZone: "Asia/Shanghai", startDate: "2026-11-28", endDate: "2026-11-28",
    items, checklist: [], ...additions };
}

const warnings = (inspection, id) => inspection.get(id).filter(row => row.kind === "warning");

test("schedule compares actual instants, flags midnight, and leaves adjacent intervals alone", () => {
  const flight = item("飞机", "23:00", "03:00", { kind: "transit", endDate: "2026-11-29", endZone: "Asia/Tokyo" });
  const connection = item("接驳", "02:40", "03:00", { zone: "Asia/Tokyo", date: "2026-11-29" });
  const adjacent = item("会场", "03:00", "04:00", { zone: "Asia/Tokyo", date: "2026-11-29" });
  const hotel = item("酒店", "20:00", "09:00", { kind: "stay", endDate: "2026-11-29" });
  const midday = item("签收", "08:00", "08:30", { date: "2026-11-29" });
  const schedule = planner.inspectTrip(trip([hotel, connection, adjacent, flight, midday]));
  assert.match(planner.itemWarnings(trip([flight]), connection)[0], /飞机.*时间重叠/);
  assert.deepEqual(planner.itemWarnings(trip([flight]), adjacent), []);
  assert.match(schedule.get(flight.id).map(hint => hint.text).join("\n"), /跨时区\n跨午夜或日期变更/);
  assert.equal(warnings(schedule, flight.id).length, 1);
  assert.equal(warnings(schedule, connection.id).length, 1);
  assert.equal(warnings(schedule, adjacent.id).length, 0);
  assert.equal(warnings(schedule, hotel.id).length, 0);
  assert.equal(warnings(schedule, midday.id).length, 0);
});

test("shift previews a batch in wall times with original zones and duration, and leaves inputs intact", () => {
  const old = item("已结束", "18:00", "19:00");
  const anchor = item("机场快线", "22:30", "01:55", { kind: "transit", endDate: "2026-11-29", endZone: "Asia/Tokyo" });
  const next = item("接机", "02:00", "02:30", { zone: "Asia/Tokyo", date: "2026-11-29" });
  const untimed = item("晚饭", "", "", { date: "2026-11-29" });
  const itinerary = trip([next, old, anchor, untimed]);
  const snapshot = structuredClone(itinerary);
  const plan = planner.shiftPlan(itinerary, anchor.id, 120);
  assert.deepEqual(plan.changes.map(row => row.item.id), [anchor.id, next.id]);
  assert.deepEqual(plan.changes[0].fields, { date: "2026-11-29", startTime: "00:30", endDate: "2026-11-29", endTime: "03:55" });
  assert.equal(plan.endDate, "2026-11-29");
  assert.equal(plan.untimed, 1);
  const after = { ...anchor, ...plan.changes[0].fields };
  assert.equal(core.zoneTime(anchor.endDate, anchor.endTime, anchor.endZone).timestamp -
    core.zoneTime(anchor.date, anchor.startTime, anchor.zone).timestamp,
  core.zoneTime(after.endDate, after.endTime, after.endZone).timestamp -
    core.zoneTime(after.date, after.startTime, after.zone).timestamp);
  assert.deepEqual(itinerary, snapshot);
});

test("shift traverses a spring DST gap by elapsed time and rejects an unrepresentable repeated hour", () => {
  const spring = item("由春令时前出发", "01:30", "", { date: "2026-03-08", zone: "America/New_York" });
  const autumn = item("由冬令时前出发", "00:30", "", { date: "2026-11-01", zone: "America/New_York" });
  assert.equal(planner.shiftPlan(trip([spring]), spring.id, 60).changes[0].fields.startTime, "03:30");
  assert.throws(() => planner.shiftPlan(trip([autumn]), autumn.id, 120), /第二个同名时刻/);
  assert.throws(() => planner.shiftPlan(trip([spring]), spring.id, 0), /整分钟/);
});

test("Today chooses by instant across trips and handles a local day crossing midnight", () => {
  const now = Date.parse("2026-11-27T23:40:00Z");
  const flight = item("跨夜", "22:50", "01:00", { date: "2026-11-27", zone: "UTC", endDate: "2026-11-28" });
  const dayOnly = item("未定时间", "", "", { date: "2026-11-28", zone: "Asia/Tokyo" });
  const later = item("更晚", "09:15", "", { date: "2026-11-28", zone: "Asia/Tokyo" });
  const soon = item("下一项", "08:50", "", { date: "2026-11-28", zone: "Asia/Tokyo" });
  const library = { trips: [trip([flight, later]), trip([dayOnly, soon], { id: "other" })] };
  const schedule = planner.todaySchedule(library, "Asia/Tokyo", now);
  assert.equal(schedule.today, "2026-11-28");
  assert.equal(schedule.next.item.id, soon.id);
  assert.deepEqual(schedule.plannedToday.map(row => row.item.id), [flight.id, soon.id, later.id, dayOnly.id]);
});

test("copying a checklist or saved template preserves groups, resets checks, and skips same-group duplicates", () => {
  const source = trip([], { id: "old", checklist: [
    { id: "old-a", text: "检查Ａ4材料", group: "工作", done: true },
    { id: "old-b", text: "查看护照", group: "证件", done: true },
    { id: "old-c", text: "查看护照", group: "工作", done: false },
  ] });
  const oldTemplate = { id: "saved", title: "下一站", rows: [{ id: "template-a", text: "确认酒店", group: "住宿" }] };
  const library = { trips: [source], checklistTemplates: [oldTemplate] };
  assert.equal(Object.keys(planner.checklistSourceOptions(library))[0], "");
  assert.deepEqual(planner.checklistCopy(library, "", [], () => assert.fail("No row expected")), []);
  let number = 0;
  const ids = () => "new-" + (++number);
  assert.deepEqual(planner.checklistCopy(library, "trip:old",
    [{ text: "检查A4材料", group: "工作" }, { text: "查看护照", group: "工作" }], ids),
  [{ id: "new-1", text: "查看护照", group: "证件", done: false }]);
  assert.deepEqual(planner.checklistCopy(library, "template:saved", [], ids),
    [{ id: "new-2", text: "确认酒店", group: "住宿", done: false }]);
  assert.match(planner.checklistSourceOptions(library, "trip")["template:saved"], /下一站/);
});

test("review uses stable stop IDs and puts dated and date-unknown footprints in separate groups", () => {
  const station = item("列车到达", "01:00", "", { date: "2026-11-29", zone: "Asia/Tokyo" });
  const itinerary = trip([station], { homeZone: "UTC" });
  const stopped = { id: "v1", tripId: itinerary.id, itemId: station.id, visitedAt: "2026-11-29", title: "东站" };
  const sameDay = { id: "v2", tripId: itinerary.id, day: "2026-11-28", visitedAt: "2026-11-29", title: "会场入口" };
  const unknown = { id: "v3", tripId: itinerary.id, visitedAt: "2026-11", title: "旧足迹" };
  const buckets = planner.planAndVisits(itinerary, [unknown, sameDay, stopped]);
  assert.deepEqual(buckets.map(day => day.date), ["2026-11-28", ""]);
  assert.deepEqual(buckets[0].visits.map(visit => visit.id), ["v2", "v1"]);
  assert.equal(buckets[0].items[0].id, station.id);
  assert.equal(buckets[1].visits[0].id, unknown.id);
});

test("daily share omits unrelated dates, bookings, precise addresses, notes, and attachment names by default", () => {
  const current = item("抵达会场", "09:00", "10:00", { confirmation: "BOOK-SECRET", address: "隐私地址",
    notes: "会场内部备注", source: "https://example.com/?token=PRIVATE", attachments: [{ name: "车票-持有人.pdf" }] });
  const tomorrow = item("下一站", "09:00", "10:00", { date: "2026-11-29" });
  const itinerary = trip([current, tomorrow], { notes: "私人行程备注",
    checklist: [{ id: "1", text: "核对材料", group: "工作", done: true }] });
  const visit = { id: "v1", tripId: itinerary.id, itemId: current.id, visitedAt: current.date, title: "签到", notes: "到访细节" };
  const share = planner.makeShare(itinerary, [visit], "", { day: current.date, mode: "review" });
  assert.match(share, /抵达会场 · 已记录到访[\s\S]*签到/);
  assert.match(share, /\[x\] 核对材料/);
  assert.doesNotMatch(share, /下一站|BOOK-SECRET|隐私地址|备注|持有人|PRIVATE|到访细节/);
  const opted = planner.makeShare(itinerary, [visit], "", { day: current.date, mode: "review",
    reservations: true, addresses: true, notes: true, attachmentNames: true, checklist: false });
  assert.match(opted, /BOOK-SECRET/);
  assert.match(opted, /隐私地址/);
  assert.match(opted, /车票-持有人.pdf/);
  assert.match(opted, /到访细节/);
  assert.doesNotMatch(opted, /核对材料|PRIVATE/);
});
