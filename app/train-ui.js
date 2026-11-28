(() => {
  "use strict";
  const epoch = 978307200;
  const carriages = [
    ["sleeper", "卧铺车", "每级缩短巡游奖励间隔 2 小时"],
    ["dining", "餐车", "每级增加巡游奖励 1 份物资"],
    ["observation", "观景车", "每级增加新城市奖励 1 份物资"],
    ["garden", "花园车", "每级增加新照片奖励 1 份物资"],
    ["library", "书房车", "每级增加回忆文字奖励 1 份物资"],
  ];
  const name = key => carriages.find(carriage => carriage[0] === key)?.[1] || "";
  const time = () => Date.now() / 1000 - epoch;
  let active, artPromise, tripFilter = "";

  function page(env) {
    if (env.getState().nativeTrain) {
      return env.heading("旅行列车", "在到访城市间巡游，用物资建造、升级和编排车厢。",
        env.btn("打开旅行列车", "open-native-train", "", "primary"));
    }
    return env.heading("旅行列车") + '<div id="travel-train" aria-live="polite"><p class="loading">正在打开列车…</p></div>';
  }

  function mount(content, env) {
    const root = content.querySelector("#travel-train");
    if (!root) return;
    active = { root, env, view: null, locked: false };
    const session = active;
    refresh(session, "sync");
    session.timer = setInterval(() => tick(session), 500);
  }

  function unmount(content) {
    if (active && content.contains(active.root)) {
      clearInterval(active.timer);
      active = null;
    }
    window.GaoWorld.releaseWithin(content);
  }

  async function refresh(session, action, payload = {}) {
    if (session.locked || session !== active) return false;
    session.locked = true;
    try {
      session.view = await session.env.native("changeTrain", { action, payload });
      if (session !== active) return true;
      render(session);
      return true;
    } catch (error) {
      if (session !== active) return false;
      if (!session.view) {
        session.root.innerHTML = '<div class="box"><p role="alert">' + session.env.e(error.message) +
          '</p><button type="button" data-train-retry>重试打开</button></div>';
        session.root.querySelector("[data-train-retry]").onclick = () => refresh(session, "sync");
      } else {
        session.env.message(error.message);
        render(session);
      }
      return false;
    } finally { session.locked = false; }
  }

  function routeMap(session) {
    const journey = session.view?.train.journey;
    if (!journey) return;
    const stations = session.view.stations;
    window.GaoFootprintMap.draw(session.root.querySelector("#train-map"), stations, {
      journey,
      progress: journey.completed ? 1 : Math.max(0, Math.min(1, (time() - journey.startedAt) / (journey.arrivesAt - journey.startedAt))),
    });
  }

  function tick(session) {
    const journey = session.view?.train.journey;
    if (!journey || journey.completed || session !== active) return;
    const seconds = Math.max(0, Math.ceil(journey.arrivesAt - time()));
    const meter = session.root.querySelector("#train-progress");
    meter.value = 1 - seconds / Math.max(1, journey.arrivesAt - journey.startedAt);
    session.root.querySelector("#train-countdown").textContent = "剩余 " + Math.floor(seconds / 60) + " 分 " + seconds % 60 + " 秒";
    routeMap(session);
    if (!seconds && (!session.nextSync || Date.now() >= session.nextSync)) {
      session.nextSync = Date.now() + 5000;
      refresh(session, "sync");
    }
  }

  function render(session) {
    const { root, env, view } = session;
    const { e, btn, attachments, library } = env;
    const { train, stations } = view;
    const moving = Boolean(train.journey && !train.journey.completed);
    const visits = library().footprints;
    const trips = new Map(library().trips.map(trip => [trip.id, trip.title]));
    for (const visit of visits) {
      if (visit.legacy?.tripId && !trips.has(visit.legacy.tripId)) trips.set(visit.legacy.tripId, visit.legacy.tripTitle || "历史旅程");
    }
    if (!trips.has(tripFilter)) tripFilter = "";
    const visibleVisits = tripFilter ? visits.filter(visit => visit.tripId === tripFilter || visit.legacy?.tripId === tripFilter) : visits;
    const visibleIds = new Set(visibleVisits.map(visit => visit.id));
    const options = (rows, current) => rows.map(([id, title]) => '<option value="' + e(id) + '"' +
      (id === current ? " selected" : "") + ">" + e(title) + "</option>").join("");
    const operation = (label, action, value, disabled = false) => '<button type="button" data-train-action="' + action +
      '" data-value="' + e(value) + '"' + (disabled ? " disabled" : "") + ">" + e(label) + "</button>";
    const destinations = stations.filter(station => station.id !== train.currentStation?.id);
    const selected = destinations.find(station => station.id === train.routeCityID);
    const levels = train.carriageLevels;
    const built = [...new Set([...train.carriageOrder, ...carriages.map(([key]) => key)])].filter(key => levels[key] && name(key));
    const memory = new Map(visibleVisits.flatMap(visit => (visit.attachments || []).filter(entry =>
      /\.(avif|bmp|gif|hei[cf]|jpe?g|png|tiff?|webp)$/i.test(entry.name)).map(entry => [entry.sha256, entry])));
    const journey = train.journey;
    const cars = built.map(key => '<button type="button" draggable="true" class="train-car" data-carriage="' + key +
      '" data-train-action="interior" data-value="' + key + '">' + e(name(key)) + "</button>").join("");

    window.GaoWorld.releaseWithin(root);
    root.innerHTML = `<div class="train-board">
      <section aria-label="列车场景" class="train-scene">
        <div class="fp-train-world" hidden></div>
        <div class="fp-train-scene"><span class="train-locomotive">机车</span>${cars}</div>
      </section>
      <section class="box train-controls">
        <h2>巡游调度</h2><p class="train-balance"><strong>${train.materials}</strong> 份可用物资</p>
        <p>当前车站 <strong>${e(train.currentStation?.name || "暂无")}</strong></p>
        ${moving ? `<p>${e(journey.origin.name)} → ${e(journey.destination.name)}</p>
          <progress id="train-progress" max="1" value="0" aria-label="巡游进度"></progress><p id="train-countdown"></p>` :
          `<label>下一站 <select id="train-destination" ${destinations.length ? "" : "disabled"}>${options(
            [["", "选择下一站"], ...destinations.map(station => [station.id, station.name])], selected?.id || "")}
          </select></label>${operation("发车", "depart", selected?.id || "", !selected)}
          ${destinations.length ? "" : '<p class="meta">记录两座到访地点后即可巡游。</p>'}`}
        <h3>旅途图鉴</h3>
        <div class="train-collection">${[[stations.length, "车站"], [train.claimedTripIDs.length, "旅行"],
          [train.claimedPhotoIDs.length, "照片"], [train.claimedNoteIDs.length, "回忆"]].map(([total, label]) =>
          `<div><strong>${total}</strong><span>${label}</span></div>`).join("")}</div>
        <p class="meta">累计 ${train.lifetimeMaterials} 份物资 · 巡游 ${train.cruiseCount} 次</p>
      </section></div>
      <section class="box day"><div class="train-section"><h2>沿途车站</h2>
        <label>旅行线路 <select id="train-trip">${options([["", "全部足迹"], ...trips], tripFilter)}</select></label></div>
        ${journey ? '<canvas id="train-map" class="map train-map" role="img" aria-label="巡游路线地图"></canvas>' : ""}
        <div class="train-stations">${stations.map(station => {
          const matches = station.visitIds.filter(id => visibleIds.has(id));
          return matches.length ? `<div>${btn(station.name, "train-station", 'data-id="' + e(matches[0]) + '"', "ghost")}
            <small>${matches.length} 次到访 · ${Math.min(3, matches.length)} 级站</small></div>` : "";
        }).join("")}</div>
        ${stations.length ? "" : '<p class="meta">记录足迹即可解锁车站。</p>'}
      </section>
      <section class="day"><div class="train-section"><h2>列车改装</h2><p class="meta">已建造 ${built.length} / 5 节</p></div>
        <div class="train-carriages">${carriages.map(([key, title, benefit]) => {
          const level = levels[key] || 0, cost = [6, 12, 20, 30][level], slot = built.indexOf(key);
          return `<article class="box"><h3>${title}</h3><p class="meta">${level} / 4 级</p>
            <progress max="4" value="${level}" aria-label="${title}等级"></progress><p>${benefit}</p>
            <div class="inline-actions">${level < 4 ? operation(`${level ? "升级" : "建造"} · ${cost} 物资`,
              "upgrade", key, train.materials < cost) : "<span>已满级</span>"}
            ${level ? operation("查看内部", "interior", key) : ""}
            ${slot > 0 ? operation("前移", "reorder", key + ":" + (slot - 1)) : ""}
            ${slot >= 0 && slot < built.length - 1 ? operation("后移", "reorder", key + ":" + (slot + 1)) : ""}</div></article>`;
        }).join("")}</div></section>
      <section class="box day"><h2>车厢里的回忆</h2>${memory.size ? attachments([...memory.values()].slice(0, 8)) :
        '<p class="meta">添加足迹照片后，就可以在这里查看。</p>'}</section>`;

    const change = (action, payload) => refresh(session, action, payload);
    const openInterior = (title, detail) => {
      env.customDialog(title, '<div class="fp-train-interior"></div><p>' + e(detail) +
        '</p><div class="dialog-actions">' + btn("关闭", "close-dialog") + "</div>");
      return document.querySelector(".fp-train-interior");
    };
    root.onclick = event => {
      const button = event.target.closest("[data-train-action]");
      if (!button || session.locked) return;
      const { trainAction: action, value } = button.dataset;
      if (action === "interior") window.TrainWorld.interior(value, levels[value], openInterior);
      if (action === "upgrade") change(action, { carriage: value });
      if (action === "depart") change(action, { destinationID: value });
      if (action === "reorder") {
        const [carriage, slot] = value.split(":");
        change(action, { carriage, slot: Number(slot) });
      }
    };
    root.querySelector("#train-trip").onchange = event => { tripFilter = event.target.value; render(session); };
    const select = root.querySelector("#train-destination");
    if (select) select.onchange = () => change("route", { destinationID: select.value });
    for (const [slot, car] of [...root.querySelectorAll(".train-car")].entries()) {
      car.ondragstart = event => event.dataTransfer.setData("application/x-gao-carriage", car.dataset.carriage);
      car.ondragover = event => { if (event.dataTransfer.types.includes("application/x-gao-carriage")) event.preventDefault(); };
      car.ondrop = event => {
        const carriage = event.dataTransfer.getData("application/x-gao-carriage");
        if (built.includes(carriage) && carriage !== car.dataset.carriage) { event.preventDefault(); change("reorder", { carriage, slot }); }
      };
    }
    const host = root.querySelector(".fp-train-world");
    artPromise ||= env.native("loadTrainArt").catch(() => ({}));
    artPromise.then(art => { if (active === session && host.isConnected) window.TrainWorld.mount(host, view, change, openInterior, art); });
    routeMap(session);
    tick(session);
  }

  window.addEventListener("resize", () => { if (active) routeMap(active); });
  window.GaoTrain = { page, mount, unmount };
})();
