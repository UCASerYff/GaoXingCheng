(function (root) {
  "use strict";

  const tripKinds = { travel: "旅行", business: "出差", conference: "会议" };
  const itemKinds = { transit: "交通", stay: "住宿", venue: "会议", activity: "活动", note: "其他" };
  const formatterCache = new Map();

  function zoneTime(date, time, zone) {
    const input = date + "T" + time;
    const wall = Date.parse(input + ":00Z");
    if (!Number.isFinite(wall) || new Date(wall).toISOString().slice(0, 16) !== input || !zone) return null;
    const offsets = new Set();
    for (const shift of [-86400000, 0, 86400000]) {
      const sample = wall + shift;
      offsets.add(Date.parse(localMinute(sample, zone) + ":00Z") - sample);
    }
    const candidates = [...offsets].map(offset => wall - offset)
      .filter(value => localMinute(value, zone) === input).sort((a, b) => a - b);
    return candidates.length ? { timestamp: candidates[0], ambiguous: candidates.length > 1 } : null;
  }

  function localMinute(timestamp, zone) {
    if (!formatterCache.has(zone)) {
      formatterCache.set(zone, new Intl.DateTimeFormat("en-GB", {
        timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit",
        hour: "2-digit", minute: "2-digit", hourCycle: "h23",
      }));
    }
    const parts = Object.fromEntries(formatterCache.get(zone).formatToParts(timestamp).map(part => [part.type, part.value]));
    return parts.year + "-" + parts.month + "-" + parts.day + "T" + parts.hour + ":" + parts.minute;
  }

  function localNow(zone) {
    return localMinute(Date.now(), zone);
  }

  function displayTime(item, viewZone) {
    if (!item.startTime) return { date: item.date, text: "时间待定", original: "" };
    const start = zoneTime(item.date, item.startTime, item.zone);
    const endZone = item.endZone || item.zone;
    const endDate = item.endDate || item.date;
    const end = item.endTime && zoneTime(endDate, item.endTime, endZone);
    const shownZone = viewZone || item.zone;
    const first = start ? localMinute(start.timestamp, shownZone) : item.date + "T" + item.startTime;
    const last = end && localMinute(end.timestamp, viewZone || endZone);
    const changingZones = item.zone !== endZone;
    const endLabel = last && (last.slice(0, 10) === first.slice(0, 10) ? last.slice(11) : last.replace("T", " "));
    let original = "";
    if (item.zone !== shownZone || changingZones) {
      original = item.date + " " + item.startTime + " " + item.zone;
      if (item.endTime) original += " → " + endDate + " " + item.endTime + " " + endZone;
    }
    return {
      date: first.slice(0, 10),
      text: first.slice(11) + (endLabel ? " – " + endLabel + (!viewZone && changingZones ? " " + endZone : "") : ""),
      zone: shownZone, original,
    };
  }

  function timeline(trip, viewZone) {
    const days = new Map();
    for (const item of trip.items) {
      const displayed = displayTime(item, viewZone);
      const entries = days.get(displayed.date) || [];
      entries.push({ item, displayed });
      days.set(displayed.date, entries);
    }
    return [...days].sort(([a], [b]) => a.localeCompare(b)).map(([day, entries]) => [
      day, entries.sort((a, b) => (a.displayed.text.startsWith("时") ? "99" : a.displayed.text)
        .localeCompare(b.displayed.text.startsWith("时") ? "99" : b.displayed.text)),
    ]);
  }

  function query(library, search) {
    const terms = search.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean);
    if (!terms.length) return [];
    const test = (...values) => {
      const text = values.flat(Infinity).filter(value => value != null).join(" ").toLocaleLowerCase();
      return terms.every(term => text.includes(term));
    };
    const matches = [];
    for (const trip of library.trips) {
      if (test(trip.title, tripKinds[trip.kind], trip.notes, trip.startDate, trip.endDate, trip.checklist.map(row => row.text))) {
        matches.push({ type: "trip", tripId: trip.id, title: trip.title, summary: trip.startDate });
      }
      for (const item of trip.items) {
        if (test(trip.title, item.title, itemKinds[item.kind], item.date, item.transport, item.venue,
          item.address, item.origin, item.destination, item.checkIn, item.checkOut, item.source,
          item.confirmation, item.notes, item.attachments.map(entry => entry.name))) {
          matches.push({ type: "item", tripId: trip.id, id: item.id, title: item.title, summary: trip.title + " · " + item.date });
        }
      }
    }
    for (const visit of library.footprints) {
      if (test(visit.title, visit.address, visit.notes, visit.visitedAt, visit.legacy?.tripTitle, visit.legacy?.dateLabel,
        visit.attachments?.map(entry => entry.name))) {
        matches.push({ type: "footprint", id: visit.id, title: visit.title, summary: visit.address || "足迹" });
      }
    }
    return matches;
  }

  function footprintStats(footprints) {
    const places = new Set();
    const years = new Map();
    for (const visit of footprints) {
      if (visit.legacy?.cityId || visit.title) {
        places.add(visit.legacy?.cityId || (visit.title + "|" + (visit.address || "")).toLocaleLowerCase());
      }
      const year = /^\d{4}/.exec(visit.visitedAt || "")?.[0];
      if (year) years.set(year, (years.get(year) || 0) + 1);
    }
    return { places: places.size, years: [...years].sort(([a], [b]) => b.localeCompare(a)).slice(0, 8) };
  }

  function makeCard(trip, viewZone, options = {}) {
    const includeReservations = Boolean(options.includeReservations);
    const lines = [trip.title, trip.startDate + " 至 " + trip.endDate, viewZone || "时间按各地时区", trip.notes || ""];
    for (const [day, entries] of timeline(trip, viewZone)) {
      lines.push("", day);
      for (const { item, displayed } of entries) {
        lines.push("  " + displayed.text + (!viewZone && displayed.zone ? " " + displayed.zone : "") +
          "  " + item.title + " · " + itemKinds[item.kind]);
        for (const detail of [displayed.original, item.transport, item.venue, item.address,
          includeReservations && item.confirmation && "预订编号 " + item.confirmation, item.notes]) {
          if (detail) lines.push("    " + detail);
        }
      }
    }
    if (trip.checklist.length) {
      lines.push("", "行前清单");
      for (const row of trip.checklist) lines.push((row.done ? "[x] " : "[ ] ") + row.text);
    }
    return lines.join("\n").trimEnd() + "\n";
  }

  const api = { tripKinds, itemKinds, zoneTime, localNow, displayTime, timeline, query, footprintStats, makeCard };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.GaoCore = api;
})(typeof globalThis === "object" ? globalThis : this);
