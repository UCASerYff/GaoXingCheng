(() => {
  "use strict";

  const model = window.GaoInboxCore;
  const endpoint = "https://api.openai.com/v1/chat/completions";
  const sourceOptions = { url: "公开链接", image: "本地图片", video: "本地视频", text: "文字或字幕" };
  const choices = {
    image: "image/jpeg,image/png,image/webp",
    video: "video/*,.mp4,.webm,.mov",
    text: ".txt,.md,.vtt,.srt,text/plain,text/vtt",
  };
  let status, prepared, operation, picked, resultToSave;
  let savingResult = false;
  let manualText = "", aiKind = "url", aiText = "", notices = [], followSources = false;

  function draftList(env) {
    const rows = env.library().inbox || [];
    if (!rows.length) return env.empty("收件箱为空", "粘贴订单或导入文件后，可在这里核对日期、地点和预订信息。");
    return '<div class="inbox-drafts">' + [...rows].reverse().map(row => {
      const id = 'data-id="' + env.e(row.id) + '"';
      return '<article class="box inbox-draft"><div><h3>' + env.e(row.title || "待填写名称") +
        '</h3><p class="lead">' + env.e([env.core.itemKinds[row.kind], row.date || "日期待校对",
          row.startTime, row.zone, row.origin && row.destination ? row.origin + " → " + row.destination : row.address,
          row.source].filter(Boolean).join(" · ")) + '</p></div><div class="inline-actions">' +
        env.btn("校对或合入", "inbox-review", id, "primary") + env.btn("移除", "inbox-remove", id, "ghost") +
        "</div></article>";
    }).join("") + "</div>";
  }

  function plainImport(env) {
    return '<section class="box inbox-input"><h2>本地收件</h2><form data-inbox-form="text">' +
      '<label class="meta" for="inbox-manual">确认短信或订单文本</label><textarea rows="5" maxlength="3000" id="inbox-manual" placeholder="粘贴确认短信、行程订单或会务通知">' +
      env.e(manualText) + '</textarea><div class="inline-actions"><button type="submit" class="primary">提取到收件箱</button>' +
      '<label class="file-control">导入 .ics<input type="file" accept=".ics,text/calendar" data-inbox-file="ics"></label>' +
      env.btn("登记票据", "inbox-ticket") + "</div></form></section>";
  }

  function materialPreview(env) {
    if (!prepared) return "";
    const entries = prepared.materials.map(material => {
      const image = /^data:image\/jpeg;base64,[a-zA-Z0-9+/=]+$/.test(material.previewThumb || "") ?
        '<img alt="' + env.e(material.label) + '" src="' + material.previewThumb + '">' : "";
      return '<li><strong>' + env.e(material.label) + '</strong> <span class="meta">' +
        env.e(material.chars ? material.chars + " 字符" : material.bytes ? Math.ceil(material.bytes / 1024) + " KiB" : "") +
        "</span>" + image + (material.excerpt ? '<details><summary>查看文字</summary><pre>' +
          env.e(material.excerpt) + "</pre></details>" : "") + "</li>";
    }).join("");
    return '<div class="inbox-materials"><h3>将发送的材料</h3><p class="meta">' + env.e(prepared.destination) +
      " · " + env.e(prepared.model) + '</p><ul>' + entries + "</ul>" + noticeList(env, prepared.warnings) +
      '<div class="inline-actions">' + env.btn("确认发送并生成草稿", "inbox-ai-send", status?.configured ? "" : 'disabled', "primary") +
      env.btn("取消并清除材料", "inbox-ai-cancel") + "</div></div>";
  }

  function aiImport(env) {
    const options = Object.entries(sourceOptions).map(([value, title]) => '<option value="' + value + '"' +
      (value === aiKind ? " selected" : "") + ">" + env.e(title) + "</option>").join("");
    const source = aiKind === "url" ?
      '<label class="meta" for="inbox-ai-value">公开网址</label><input id="inbox-ai-value" type="url" maxlength="1800" placeholder="https://…" value="' + env.e(aiText) + '">' +
      '<label class="check-row"><input id="inbox-follow-public" type="checkbox"' + (followSources ? " checked" : "") +
      '><span>也读取该网页链接的公开字幕或视频</span></label>' :
      (aiKind === "text" ? '<label class="meta" for="inbox-ai-value">原文或字幕</label><textarea id="inbox-ai-value" rows="4" maxlength="25000">' +
        env.e(aiText) + "</textarea>" : "") + '<label class="file-control">选择' + sourceOptions[aiKind] +
        '<input type="file" data-inbox-file="ai" accept="' + choices[aiKind] + '"></label>' +
        (picked ? '<p class="meta">' + env.e(picked.name) + "</p>" : "");
    const note = operation ? '<div role="status" class="inline-actions"><span>' + env.e(operation.label) +
      "</span>" + env.btn("取消", "inbox-ai-cancel") + "</div>" : "";
    return '<section class="box inbox-input"><div class="section-header"><h2>AI 导入</h2>' +
      env.btn(status?.configured ? "OpenAI 设置" : "配置 OpenAI", "inbox-settings") +
      '</div><p class="meta">准备网页文字、图片或视频代表帧。先预览材料，再确认发送给 OpenAI。</p>' +
      (resultToSave ? '<div class="inbox-materials"><h3>已生成 ' + resultToSave.drafts.length +
        ' 项草稿，等待保存</h3><p class="meta">可以重试写入本机收件箱。</p><div class="inline-actions">' +
        env.btn("重试保存草稿", "inbox-ai-save-result", savingResult ? 'disabled' : "", "primary") +
        env.btn("放弃这次结果", "inbox-ai-discard-result", savingResult ? 'disabled' : "", "ghost") + "</div></div>" :
        prepared ? materialPreview(env) : '<form data-inbox-form="ai"><label class="meta" for="inbox-ai-kind">素材来源</label>' +
        '<select id="inbox-ai-kind">' + options + "</select>" + source +
        '<div class="inline-actions"><button type="submit" class="primary"' + (operation ? " disabled" : "") +
        '>准备材料</button></div></form>') + note + "</section>";
  }

  function noticeList(env, messages) {
    if (!messages?.length) return "";
    return '<ul class="inbox-notices">' + messages.map(value => "<li>" + env.e(value) + "</li>").join("") + "</ul>";
  }

  function page(env) {
    return env.heading("行程收件箱", "把订单、日历和素材先整理成草稿，再校对并分配到行程。") +
      '<div class="inbox-panels">' + plainImport(env) + aiImport(env) + "</div>" + noticeList(env, notices) +
      '<div class="section-header inbox-section"><h2>待校对</h2></div>' + draftList(env);
  }

  function statusResult(result) {
    status = { ...result };
    return status;
  }

  async function stash(env, rows, warnings = []) {
    let saved;
    await env.commit(data => { saved = model.addDrafts(data, rows, env.newId); });
    notices = warnings;
    env.render();
    env.message("已登记 " + saved.added + " 项" + (saved.duplicates ? "，跳过 " + saved.duplicates + " 项重复草稿" : "") + "。");
  }

  async function change(env, input) {
    if (input.id === "inbox-ai-kind") {
      aiKind = input.value;
      picked = undefined;
      aiText = "";
      env.render();
      return true;
    }
    if (input.dataset.inboxFile === "ai") {
      picked = input.files?.[0];
      env.render();
      return true;
    }
    if (input.dataset.inboxFile !== "ics") return false;
    const file = input.files?.[0];
    if (!file) return true;
    if (file.size > 1024 * 1024) throw new Error("日历文件不能超过 1 MiB。");
    const result = model.parseICS(await file.text(), file.name);
    await stash(env, result.rows, result.warnings);
    return true;
  }

  function input(control) {
    if (control.id === "inbox-manual") manualText = control.value;
    if (control.id === "inbox-ai-value") aiText = control.value;
    if (control.id === "inbox-follow-public") followSources = control.checked;
  }

  function startOperation(env, id, label) {
    const pending = { id, label, controller: new AbortController() };
    operation = pending;
    env.render();
    return pending;
  }

  async function prepare(env) {
    if (operation || resultToSave) return;
    if (aiKind !== "url" && aiKind !== "text" && !picked) throw new Error("请先选择本地素材。");
    if (aiKind === "url" && !aiText.trim()) throw new Error("请填写公开网址。");
    if (aiKind === "text" && !picked && !aiText.trim()) throw new Error("请填写文字、字幕或选择文件。");
    const id = env.newId();
    const kind = aiKind;
    const value = aiText.trim();
    const file = picked;
    const pending = startOperation(env, id, "正在准备材料…");
    try {
      statusResult(await env.native("aiStatus"));
      if (operation !== pending) return;
      let data;
      const options = { signal: pending.controller.signal };
      if (kind === "url") {
        const fetched = await env.native("aiFetch", { id, url: value });
        if (operation !== pending) return;
        data = await window.GaoAIMedia.preparePublic(fetched, options);
        if (followSources) {
          const candidates = ["subtitle", "video"].map(target => data.related?.find(row => row.kind === target)).filter(Boolean);
          for (const link of candidates) {
            if (operation !== pending) return;
            try {
              const related = await env.native("aiFetch", { id, url: link.url });
              if (operation !== pending) return;
              const material = await window.GaoAIMedia.preparePublic(related, options);
              data.text = [data.text, material.text].filter(Boolean).join("\n\n").slice(0, 25_000);
              data.images = [...(data.images || []), ...(material.images || [])].slice(0, 4);
              data.warnings = [...(data.warnings || []), ...(material.warnings || [])];
            } catch (error) {
              if (operation !== pending) return;
              data.warnings = [...(data.warnings || []), "一项公开字幕或视频不可读取，可补充本地素材。"];
            }
          }
        }
      } else if (file) data = await window.GaoAIMedia.prepareFile(file, kind, options);
      else data = { text: value, images: [], source: "粘贴的文字" };
      if (operation !== pending) return;
      const reply = await env.native("aiPrepare", {
        id, kind, value: kind === "url" ? value : "", source: data.source || file?.name,
        text: data.text || (kind === "text" ? value : ""), images: data.images || [],
      });
      if (operation !== pending) return;
      prepared = { ...reply, warnings: [...(data.warnings || []), ...(reply.warnings || [])] };
      picked = undefined;
    } catch (error) {
      if (operation === pending) {
        await env.native("aiCancel", { id }).catch(() => {});
        throw error;
      }
    } finally {
      if (operation === pending) { operation = undefined; env.render(); }
    }
  }

  async function extract(env) {
    if (!prepared || operation) return;
    const id = prepared.id;
    const pending = startOperation(env, id, "正在生成可编辑草稿…");
    try {
      const result = await env.native("aiExtract", { id });
      if (operation !== pending) return;
      if (!result.drafts?.length) throw new Error("模型没有找到可用的行程信息。可换用截图、字幕或确认短信。");
      prepared = undefined;
      resultToSave = result;
    } catch (error) {
      if (operation === pending) throw error;
    } finally {
      if (operation === pending) { operation = undefined; env.render(); }
    }
    await saveResult(env);
  }

  async function saveResult(env) {
    if (!resultToSave || savingResult) return;
    savingResult = true;
    try {
      await stash(env, resultToSave.drafts, resultToSave.warnings || []);
      resultToSave = undefined;
      aiText = "";
    } catch (error) {
      throw new Error("草稿暂未写入。可处理本机资料问题后重试保存。" + (error?.message ? " " + error.message : ""));
    } finally {
      savingResult = false;
      env.render();
    }
  }

  async function cancel(env) {
    const id = operation?.id || prepared?.id;
    operation?.controller.abort();
    prepared = undefined;
    operation = undefined;
    picked = undefined;
    env.render();
    if (id) await env.native("aiCancel", { id });
  }

  async function settings(env) {
    statusResult(await env.native("aiStatus"));
    const fields = env.field("key", "OpenAI API Key", "", { type: "password", max: 300, full: true,
      extra: 'autocomplete="new-password" placeholder="' + env.e(status.maskedKey || "输入自己的 API Key") + '"' }) +
      env.field("model", "模型 ID", status.model || "gpt-5.4-mini", { required: true, max: 100, full: true }) +
      '<label class="check-row full"><input name="vision" type="checkbox"' + (status.vision !== false ? " checked" : "") +
      '><span>模型支持图片</span></label><p class="meta full">OpenAI · ' + env.e(endpoint) +
      "</p>" + (status.configured ? env.btn("删除已保存的密钥", "inbox-ai-clear", "", "danger ghost full") : "");
    env.form("ai-settings", "AI 导入设置", fields);
  }

  function review(env, id) {
    const row = (env.library().inbox || []).find(entry => entry.id === id);
    if (!row) throw new Error("草稿已整理，请刷新收件箱。");
    const targets = Object.fromEntries([["", "仅保存草稿"], ...env.library().trips.map(trip => [trip.id, trip.title]), ["new", "新建行程"]]);
    const field = env.field;
    const names = { title: "名称", date: "当地日期", zone: "开始时区", startTime: "开始时间", endDate: "结束日期",
      endTime: "结束时间", endZone: "结束时区", transport: "交通与班次", origin: "出发地", destination: "到达地",
      venue: "酒店或会场", address: "地址", checkIn: "入住", checkOut: "退房", confirmation: "预订编号",
      source: "来源", notes: "备注" };
    const fields = ["title", "date", "zone", "startTime", "endDate", "endTime", "endZone", "transport", "origin", "destination",
      "venue", "address", "checkIn", "checkOut", "confirmation", "source", "notes"].map(key => field(
      key, names[key], row[key], { type: key === "notes" ? "textarea" : /Time$/.test(key) ? "time" :
        /date$/i.test(key) ? "date" : "text", full: ["title", "address", "notes", "source"].includes(key),
      max: key === "notes" ? 3000 : key === "source" ? 500 : 250, extra: /zone$/i.test(key) ? 'list="zones"' : "" })).join("");
    env.form("inbox-review", "校对行程草稿", fields + env.zoneOptions() +
      field("kind", "类别", row.kind, { options: env.core.itemKinds }) +
      field("target", "合入行程", "", { options: targets }) +
      field("newTitle", "新行程名称", "", { max: 140, full: true, hint: "选择新建行程时填写。" }) +
      '<div class="full">' + env.attachments(row.attachments) + "</div>", { id });
  }

  function checkDate(value) {
    const parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
    return parts && model.dateString(...parts.slice(1)) === value;
  }

  async function saveReview(env, edit, fields) {
    const original = (env.library().inbox || []).find(row => row.id === edit.id);
    if (!original) throw new Error("找不到待校对草稿。");
    const item = model.normalDraft({ ...original, ...fields });
    const target = fields.target;
    let trip = env.findTrip(target);
    if (target && target !== "new" && !trip) throw new Error("所选行程已经不存在。");
    for (const zone of [item.zone, item.endZone]) if (zone) env.validateZone(zone);
    if (item.date && !checkDate(item.date) || item.endDate && !checkDate(item.endDate)) throw new Error("请核对日期。");
    if (!target) {
      await env.commit(data => Object.assign(data.inbox.find(row => row.id === edit.id), item));
      env.closeDialog(true);
      env.render();
      return;
    }
    if (!item.title || !item.date) throw new Error("合入行程前请输入名称和当地日期。");
    if (!item.zone) {
      if (item.startTime) throw new Error("有开始时间的安排需要校对开始时区，例如 Asia/Shanghai。");
      item.zone = trip?.homeZone || env.getState().deviceZone;
    }
    env.validateItemTime(item);
    const finalId = env.newId();
    if (target === "new") {
      if (!fields.newTitle) throw new Error("请输入新行程名称。");
      trip = { id: env.newId(), title: fields.newTitle, kind: item.kind === "venue" ? "conference" : "travel",
        startDate: item.date, endDate: item.endDate && item.endDate > item.date ? item.endDate : item.date,
        homeZone: item.zone, items: [], checklist: [], notes: "" };
    }
    if (trip.items.some(existing => existing.importKey === original.importKey)) throw new Error("该项目已经合入此行程。");
    const candidate = { ...item, id: finalId };
    const warnings = window.GaoPlanner.itemWarnings(trip, candidate);
    if (warnings.length && !window.confirm(warnings.join("\n") + "\n仍将它加入行程？")) return;
    await env.commit(data => {
      if (target === "new") data.trips.push(trip);
      const destination = data.trips.find(row => row.id === trip.id);
      if (!destination) throw new Error("所选行程已经不存在。");
      if (destination.items.some(row => row.importKey === item.importKey)) throw new Error("该安排已经存在。");
      destination.items.push(candidate);
      data.inbox = data.inbox.filter(row => row.id !== edit.id);
    });
    env.closeDialog(true);
    env.setZone("");
    env.route("trips", trip.id, finalId);
  }

  async function submit(env, form, edit, fields) {
    const type = form.dataset.inboxForm || edit?.kind;
    if (type === "text") {
      const rows = model.extractLocalText(manualText);
      manualText = "";
      await stash(env, rows);
    } else if (type === "ai") {
      await prepare(env);
    } else if (type === "inbox-review") {
      await saveReview(env, edit, fields);
    } else if (type === "ai-settings") {
      statusResult(await env.native("aiConfigure", { endpoint, model: fields.model, vision: form.elements.vision.checked,
        ...(fields.key ? { key: fields.key } : {}) }));
      form.elements.key.value = "";
      if (prepared) await cancel(env);
      env.closeDialog(true);
      env.render();
      env.message("已保存 OpenAI 设置。");
    } else return false;
    return true;
  }

  async function action(env, name, data) {
    if (name === "inbox-review") review(env, data.id);
    else if (name === "inbox-settings") await settings(env);
    else if (name === "inbox-ai-send") await extract(env);
    else if (name === "inbox-ai-cancel") await cancel(env);
    else if (name === "inbox-ai-save-result") await saveResult(env);
    else if (name === "inbox-ai-discard-result") {
      if (!savingResult && window.confirm("放弃这次尚未保存的草稿？")) {
        resultToSave = undefined;
        env.render();
      }
    }
    else if (name === "inbox-remove") {
      if (window.confirm("移除此草稿？")) {
        await env.commit(library => { library.inbox = library.inbox.filter(row => row.id !== data.id); });
        env.render();
      }
    } else if (name === "inbox-ticket") {
      const { attachment } = await env.native("attach");
      if (attachment) await stash(env, [{ title: attachment.name, kind: "note", source: "本机票据",
        importKey: "ticket:" + attachment.sha256, attachments: [attachment] }]);
    } else if (name === "inbox-ai-clear") {
      if (window.confirm("删除本应用保存的 OpenAI API Key？")) {
        statusResult(await env.native("aiClear"));
        if (prepared || operation) await cancel(env);
        env.closeDialog(true);
        env.render();
      }
    } else return false;
    return true;
  }

  window.GaoInbox = { page, action, change, input, submit, hasUnsavedResult: () => Boolean(resultToSave) };
})();
