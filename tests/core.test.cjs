const test = require("node:test");
const assert = require("node:assert/strict");
const core = require("../app/core.js");

function itinerary() {
  return {
    id: "trip", title: "开会行程", kind: "conference", startDate: "2026-11-28", endDate: "2026-11-30",
    homeZone: "Asia/Shanghai", checklist: [{ text: "带护照", done: true }], items: [{
      id: "rail", title: "机场火车", kind: "transit", date: "2026-11-29", startTime: "09:50",
      zone: "Asia/Tokyo", endDate: "2026-11-28", endTime: "18:45", endZone: "America/Los_Angeles",
      confirmation: "ZX-042", address: "机场站", attachments: [{ name: "车票.pdf" }],
    }, {
      id: "hotel", title: "酒店", kind: "stay", date: "2026-11-28", startTime: "",
      zone: "America/Los_Angeles", venue: "灯塔酒店", address: "河滨路 140", attachments: [],
    }],
  };
}

test("cross-zone notation shifts date and preserves original departure and arrival", () => {
  const trip = itinerary();
  const [[date, entries]] = core.timeline(trip, "America/Los_Angeles");
  assert.equal(date, "2026-11-28");
  assert.equal(entries[0].displayed.text, "16:50 – 18:45");
  assert.match(entries[0].displayed.original, /Asia\/Tokyo.*America\/Los_Angeles/);
  assert.equal(entries[1].displayed.text, "时间待定");
  assert.equal(core.timeline(trip, "")[1][0], "2026-11-29");
});

test("a skipped civil minute is rejected and repeated minutes choose the earlier instant", () => {
  assert.equal(core.zoneTime("2026-03-08", "02:30", "America/New_York"), null);
  const time = core.zoneTime("2026-11-01", "01:30", "America/New_York");
  assert.equal(time.ambiguous, true);
  assert.equal(new Date(time.timestamp).toISOString(), "2026-11-01T05:30:00.000Z");
  assert.equal(core.zoneTime("2026-02-30", "09:00", "Asia/Shanghai"), null);
});

test("matches both booking numbers and historical trip details", () => {
  const library = { trips: [itinerary()], footprints: [{
    id: "old", title: "武汉", visitedAt: "2020", legacy: { tripTitle: "旧会场", cityId: "CN-42" },
  }] };
  assert.equal(core.query(library, "机场 zx-042")[0].id, "rail");
  assert.equal(core.query(library, "河滨路 140")[0].id, "hotel");
  assert.equal(core.query(library, "车票.pdf")[0].id, "rail");
  assert.equal(core.query(library, "武汉 旧会场")[0].id, "old");
  assert.deepEqual(core.footprintStats(library.footprints), { places: 1, years: [["2020", 1]] });
});

test("offline card keeps locations, itinerary timezone and checked lines, and can include booking numbers", () => {
  const trip = itinerary();
  const cards = core.makeCard(trip, "");
  assert.match(cards, /Asia\/Tokyo/);
  assert.match(cards, /河滨路 140/);
  assert.match(cards, /\[x\] 带护照/);
  assert.doesNotMatch(cards, /ZX-042/);
  assert.match(core.makeCard(trip, "Asia/Shanghai", { includeReservations: true }), /ZX-042/);
});
