/* Local itinerary media preparation, adapted from GaoJiaYao's WebView importer. */
(function (root) {
  "use strict";

  const mib = 1024 * 1024;
  const textLimit = 60000;
  const fileTypes = {
    jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp",
    mp4: "video/mp4", webm: "video/webm", mov: "video/quicktime", m4v: "video/mp4",
    txt: "text/plain", md: "text/plain", vtt: "text/vtt", srt: "text/srt",
  };
  const images = new Set(["image/jpeg", "image/png", "image/webp"]);
  const videos = new Set(["video/mp4", "video/webm", "video/quicktime"]);
  const captions = new Set(["text/vtt", "text/srt", "application/x-subrip", "application/srt"]);
  const travelTypes = new Set([
    "Event", "Flight", "FlightReservation", "TrainTrip", "TrainReservation", "BusTrip", "BusReservation",
    "LodgingReservation", "Hotel", "LodgingBusiness", "Place", "TouristDestination", "TouristTrip", "Trip",
    "FoodEstablishment", "Restaurant", "RentalCarReservation", "TaxiReservation", "VideoObject",
  ]);
  const factKeys = new Set([
    "@type", "name", "description", "eventStatus", "reservationId", "reservationStatus", "reservationFor",
    "reservationNumber", "bookingTime", "ticketNumber", "identifier", "startDate", "endDate", "startTime",
    "endTime", "checkinTime", "checkoutTime", "checkinDate", "checkoutDate", "arrivalTime", "departureTime",
    "airline", "flightNumber", "trainNumber", "trainName", "busNumber", "busName", "departureAirport",
    "arrivalAirport", "iataCode", "departureStation", "arrivalStation", "departureBusStop", "arrivalBusStop",
    "departureTerminal", "arrivalTerminal", "provider", "organizer", "location", "locationName", "itinerary",
    "streetAddress", "addressLocality", "addressRegion", "addressCountry", "postalCode", "address", "geo",
    "latitude", "longitude", "contentUrl", "transcript", "subTrip",
  ]);

  function clean(value, limit = textLimit) {
    return String(value ?? "").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "").trim().slice(0, limit);
  }

  function interrupted(signal) {
    if (signal?.aborted) throw new DOMException("已取消导入。", "AbortError");
  }

  function webURL(value, base) {
    if (typeof value !== "string" || value.length > 4096 || /[\x00-\x20\x7f\\]/.test(value.trim())) {
      throw new Error("请输入完整的公开 HTTP 或 HTTPS 链接。");
    }
    let url;
    try { url = base ? new URL(value.trim(), base) : new URL(value.trim()); }
    catch { throw new Error("请输入完整的公开 HTTP 或 HTTPS 链接。"); }
    if (!["https:", "http:"].includes(url.protocol) || !url.hostname || url.username || url.password || url.port ||
        /(^|\.)(localhost|local|internal|home|test|invalid)$/.test(url.hostname.toLowerCase().replace(/\.$/, ""))) {
      throw new Error("请使用公开的标准 HTTP 或 HTTPS 链接。");
    }
    url.hash = "";
    return url;
  }

  function assetURL(value, base) {
    try { return value && webURL(value, base).href || ""; }
    catch { return ""; }
  }

  function bareText(value) {
    if (typeof value !== "string") return "";
    if (!/[<&]/.test(value)) return clean(value);
    const template = document.createElement("template");
    template.innerHTML = value;
    for (const element of template.content.querySelectorAll("script,style,noscript,template,iframe")) element.remove();
    return clean(template.content.textContent);
  }

  function projectFact(value, depth = 0) {
    if (typeof value === "string") return clean(value, 2200);
    if (typeof value === "number" && Number.isFinite(value)) return value;
    if (!value || typeof value !== "object" || depth > 4) return undefined;
    if (Array.isArray(value)) return value.slice(0, 15).map((item) => projectFact(item, depth + 1)).filter((item) => item !== undefined);
    return Object.fromEntries(Object.keys(value).filter((key) => factKeys.has(key)).slice(0, 36)
      .map((key) => [key, projectFact(value[key], depth + 1)]).filter(([, item]) => item !== undefined));
  }

  function structuredFacts(doc) {
    const matches = [];
    let movie;
    let remaining = 900;
    for (const script of [...doc.querySelectorAll("script[type='application/ld+json']")].slice(0, 30)) {
      const stack = [];
      try { stack.push(JSON.parse(script.textContent)); }
      catch { continue; }
      while (stack.length && matches.length < 30 && remaining-- > 0) {
        const item = stack.pop();
        if (!item || typeof item !== "object") continue;
        if (Array.isArray(item)) {
          for (const value of item.slice(0, 100).reverse()) stack.push(value);
          continue;
        }
        const types = [item["@type"]].flat().filter((type) => typeof type === "string").map((type) => type.split(/[\/#]/).at(-1));
        if (types.some((type) => travelTypes.has(type))) {
          matches.push(projectFact(item));
          if (!movie && types.includes("VideoObject")) movie = item;
        }
        for (const key of ["@graph", "mainEntity", "hasPart", "itemListElement", "item", "video", "subjectOf",
          "reservationFor", "location", "itinerary", "subTrip"]) if (Object.hasOwn(item, key)) stack.push(item[key]);
      }
    }
    return { matches, movie };
  }

  function inspectHTML(markup, fetchedURL) {
    if (typeof markup !== "string" || markup.length > 2 * mib) throw new Error("网页内容过大或无法读取。");
    const template = document.createElement("template");
    template.innerHTML = markup;
    const doc = template.content;
    const { matches, movie } = structuredFacts(doc);
    const track = doc.querySelector("video track[src][kind='captions'],video track[src][kind='subtitles'],video track[src]:not([kind])");
    const playable = doc.querySelector("video[src],video source[src]");
    const related = [
      { kind: "subtitle", url: assetURL(track?.getAttribute("src"), fetchedURL) },
      { kind: "video", url: assetURL(playable?.getAttribute("src") || movie?.contentUrl, fetchedURL) },
    ].filter((item) => item.url && item.url !== fetchedURL);
    const transcript = bareText(movie?.transcript);
    const title = clean(doc.querySelector("title")?.textContent, 400);
    for (const element of doc.querySelectorAll("script,style,noscript,iframe,template,svg,form,nav,footer,[hidden],[aria-hidden='true']")) element.remove();
    const main = doc.querySelector("main,article,[role='main']") || doc;
    for (const block of [...main.querySelectorAll("br,p,li,hr,tr,h1,h2,h3,h4,section")].slice(0, 2000)) {
      block.after(document.createTextNode("\n"));
    }
    const body = clean(main.textContent.replace(/[^\S\r\n]+/g, " ").replace(/\s*\n\s*/g, "\n"));
    const facts = matches.length ? "网页结构化资料\n" + matches.map((item) => JSON.stringify(item)).join("\n").slice(0, 15000) : "";
    return { text: clean([title, facts, transcript, body].filter(Boolean).join("\n\n")), related };
  }

  function captionText(value) {
    if (typeof value !== "string") return "";
    const lines = [];
    let ignoreBlock = false;
    for (const raw of value.split(/\r?\n/)) {
      const line = raw.trim();
      if (!line) { ignoreBlock = false; continue; }
      if (/^(NOTE(?:\s|$)|STYLE$|REGION$)/.test(line)) { ignoreBlock = true; continue; }
      if (ignoreBlock || /^WEBVTT|^\d+$|-->/.test(line)) continue;
      const content = bareText(line);
      if (content) lines.push(content);
      if (lines.length >= 4000) break;
    }
    return clean(lines.join("\n"));
  }

  function localFile(file, mime) {
    return file.type === mime ? file : new File([file], file.name, { type: mime });
  }

  function fileName(file) {
    return clean(file?.name, 180) || "选择的文件";
  }

  function onceMedia(target, event, signal, operation, failure) {
    interrupted(signal);
    return new Promise((resolve, reject) => {
      const finish = (error) => {
        clearTimeout(timer);
        target.removeEventListener(event, done);
        target.removeEventListener("error", failed);
        signal?.removeEventListener("abort", aborted);
        if (error) reject(error);
        else resolve();
      };
      const done = () => finish();
      const failed = () => finish(new Error(failure));
      const aborted = () => finish(new DOMException("已取消导入。", "AbortError"));
      const timer = setTimeout(() => finish(new Error("读取媒体超时，可改用截图或字幕。")), 6000);
      target.addEventListener(event, done, { once: true });
      target.addEventListener("error", failed, { once: true });
      signal?.addEventListener("abort", aborted, { once: true });
      try { operation(); } catch { failed(); }
    });
  }

  function drawJPEG(media, width, height, maximum) {
    if (!width || !height || width * height > 60_000_000) throw new Error("图片或视频画面尺寸超出支持范围。");
    const canvas = document.createElement("canvas");
    for (const limit of [maximum, 560, 360]) {
      const scale = Math.min(1, limit / Math.max(width, height));
      canvas.width = Math.max(1, Math.round(width * scale));
      canvas.height = Math.max(1, Math.round(height * scale));
      const context = canvas.getContext("2d");
      if (!context) throw new Error("无法在本机准备图像。");
      context.fillStyle = "#ffffff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.drawImage(media, 0, 0, canvas.width, canvas.height);
      const encoded = canvas.toDataURL("image/jpeg", 0.8);
      if (encoded.length <= 420000 && /^data:image\/jpeg;base64,\/9j\/[A-Za-z0-9+/]*={0,2}$/.test(encoded)) return encoded;
    }
    throw new Error("图片无法压缩到可发送的大小。");
  }

  async function stillImage(file, signal) {
    if (file.size < 1 || file.size > 20 * mib) throw new Error("请选择不超过 20 MiB 的本地图片。");
    const reader = new FileReader();
    try { await onceMedia(reader, "load", signal, () => reader.readAsDataURL(file), "无法读取本地图片。"); }
    finally { if (reader.readyState === FileReader.LOADING) reader.abort(); }
    const image = new Image();
    try {
      await onceMedia(image, "load", signal, () => { image.src = reader.result; }, "无法解码图片，请试试 JPG、PNG 或 WebP。");
      return drawJPEG(image, image.naturalWidth, image.naturalHeight, 960);
    } finally { image.removeAttribute("src"); }
  }

  async function videoFrames(file, signal) {
    if (file.size < 1 || file.size > 60 * mib) throw new Error("请选择不超过 60 MiB 的本地视频，或补充截图、字幕。");
    interrupted(signal);
    const url = URL.createObjectURL(file);
    const video = document.createElement("video");
    video.preload = "auto";
    video.muted = true;
    video.playsInline = true;
    const failure = "无法读取此视频编码，可改用 MP4、WebM、截图或字幕。";
    try {
      await onceMedia(video, "loadeddata", signal, () => { video.src = url; video.load(); }, failure);
      if (!video.videoWidth || !Number.isFinite(video.duration) || video.duration <= 0 || video.duration > 1200) {
        throw new Error("请选择不超过 20 分钟且可在本机解码的视频。");
      }
      const frames = [];
      for (const fraction of [0.08, 0.33, 0.62, 0.9]) {
        interrupted(signal);
        const time = video.duration * fraction;
        if (Math.abs(video.currentTime - time) > 0.02) {
          await onceMedia(video, "seeked", signal, () => { video.currentTime = time; }, failure);
        }
        const frame = drawJPEG(video, video.videoWidth, video.videoHeight, 640);
        if (!frames.includes(frame)) frames.push(frame);
      }
      if (!frames.length) throw new Error("未抽取到画面，可提供本地截图。");
      return frames;
    } finally {
      video.removeAttribute("src");
      video.load();
      URL.revokeObjectURL(url);
    }
  }

  function binaryFile(result) {
    if (typeof result.base64 !== "string" || result.base64.length > 42 * mib) throw new Error("公开媒体超过可读取的大小。");
    let binary;
    try { binary = atob(result.base64); }
    catch { throw new Error("公开媒体数据无法读取。"); }
    const body = new Uint8Array(binary.length);
    for (let index = 0; index < body.length; index++) body[index] = binary.charCodeAt(index);
    return new File([body], "公开媒体", { type: result.mime });
  }

  async function fileText(file, mime, signal) {
    if (file.size < 1 || file.size > 2 * mib) throw new Error("请选择不超过 2 MiB 的本地文字或字幕。");
    interrupted(signal);
    const content = new Uint8Array(await file.arrayBuffer());
    interrupted(signal);
    let result;
    if (content[0] === 255 && content[1] === 254) result = new TextDecoder("utf-16le").decode(content);
    else if (content[0] === 254 && content[1] === 255) result = new TextDecoder("utf-16be").decode(content);
    else {
      try { result = new TextDecoder("utf-8", { fatal: true }).decode(content); }
      catch { result = new TextDecoder("gb18030").decode(content); }
    }
    return captions.has(mime) ? captionText(result) : clean(result);
  }

  async function prepareFile(file, kind, options = {}) {
    if (!file || typeof file.name !== "string") throw new Error("请先选择本地文件。");
    const mime = fileTypes[file.name.split(".").at(-1).toLowerCase()] || file.type;
    const result = { source: fileName(file), text: "", images: [], warnings: [], related: [] };
    if (images.has(mime) && (!kind || kind === "image")) result.images = [await stillImage(localFile(file, mime), options.signal)];
    else if (videos.has(mime) && (!kind || kind === "video")) {
      result.images = await videoFrames(localFile(file, mime), options.signal);
      result.warnings.push("仅从视频抽取代表帧，可另外补充字幕。");
    } else if ((mime === "text/plain" || captions.has(mime)) && (!kind || kind === "text")) {
      result.text = await fileText(file, mime, options.signal);
    } else throw new Error("请选择该来源支持的 JPG、PNG、WebP、MP4、WebM、MOV、文本或字幕文件。");
    return result;
  }

  async function preparePublic(fetched, options = {}) {
    const source = webURL(fetched?.url).href;
    interrupted(options.signal);
    const result = { source, text: "", images: [], warnings: [], related: [] };
    if (images.has(fetched.mime)) result.images = [await stillImage(binaryFile(fetched), options.signal)];
    else if (videos.has(fetched.mime)) {
      result.images = await videoFrames(binaryFile(fetched), options.signal);
      result.warnings.push("仅从公开视频抽取代表帧，可另外补充字幕。");
    } else if (fetched.mime === "text/html" || fetched.mime === "application/xhtml+xml") {
      Object.assign(result, inspectHTML(fetched.text, source));
    } else if (fetched.mime === "text/plain") result.text = clean(fetched.text);
    else if (captions.has(fetched.mime)) result.text = captionText(fetched.text);
    else throw new Error("该链接没有返回可读取的公开网页、字幕、图片或视频。");
    return result;
  }

  const media = Object.freeze({ webURL, inspectHTML, captionText, prepareFile, preparePublic });
  if (typeof module === "object" && module.exports) module.exports = media;
  else root.GaoAIMedia = media;
})(globalThis);
