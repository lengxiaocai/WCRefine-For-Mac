"use strict";
const $ = (s) => document.querySelector(s);
// Compare generated markup, not live HTML: lazy media replace their own placeholders.
const rendered = new WeakMap();
function setMarkup(el, html) {
  if (rendered.get(el) === html) return false;
  el.innerHTML = html;
  rendered.set(el, html);
  return true;
}

// Each entry describes one direct child. Remove obsolete rows before moving
// survivors so a sliding message window doesn't detach every visible image.
const rowCache = new WeakMap();
function syncRows(box, entries, update) {
  const previous = rowCache.get(box);
  const next = new Map();
  if (!previous) {
    box.innerHTML = entries.map(([, html]) => html).join("");
    let node = box.firstElementChild;
    for (const [key, html] of entries) {
      next.set(key, { node, html });
      node = node.nextElementSibling;
    }
  } else {
    const keys = new Set(entries.map(([key]) => key));
    for (const [key, row] of previous) if (!keys.has(key)) row.node.remove();
    let cursor = box.firstElementChild;
    const template = document.createElement("template");
    for (const [key, html] of entries) {
      const old = previous.get(key);
      let node = old?.node;
      if (html !== old?.html) {
        template.innerHTML = html;
        const fresh = template.content.firstElementChild;
        if (node && update) update(node, fresh);
        else {
          if (node === cursor) cursor = node.nextElementSibling;
          node?.remove();
          node = fresh;
        }
      }
      if (node === cursor) cursor = node.nextElementSibling;
      else if (node.parentNode === box && box.moveBefore) box.moveBefore(node, cursor);
      else box.insertBefore(node, cursor);
      next.set(key, { node, html });
    }
  }
  rowCache.set(box, next);
}
let launchKey = location.hash.slice(1) || sessionStorage.getItem("key");
if (location.hash) {
  history.replaceState(null, "", "/");
}
const esc = (v) =>
  String(v ?? "").replace(
    /[&<>"']/g,
    (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c],
  );
const paths = {
  clip: "M21 11 12 20a6 6 0 0 1-8.5-8.5L13 2a4 4 0 0 1 5.7 5.7l-9 9a2 2 0 0 1-2.8-2.8l8-8",
  calendar: "M5 5h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2V7q0-2 2-2ZM8 3v4m8-4v4M3 10h18M8 14h3m2 0h3",
  projects: "M3 6q0-2 2-2h5l2 3h7q2 0 2 2v9q0 2-2 2H5q-2 0-2-2ZM7 13h10m-10 3h6",
  desk: "M4 14v-3a8 8 0 0 1 16 0v5a4 4 0 0 1-4 4h-3M4 11h4v6H5a1 1 0 0 1-1-1zm16 0h-4v6h3",
  trash: "M3 6h18M9 6V3h6v3M5 6l1 13a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2l1-13M10 10v7m4-7v7",
  users:
    "M15 20v-2a5 5 0 0 0-5-5H7a5 5 0 0 0-5 5v2M12 7a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0M16 4a3.5 3.5 0 0 1 0 7m1 3a5 5 0 0 1 5 5v1",
  user: "M16 7a4 4 0 1 1-8 0 4 4 0 0 1 8 0M4 21v-1a6 6 0 0 1 6-6h4a6 6 0 0 1 6 6v1",
  command: "M9 9V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3z",
  list: "M4 5h16M4 12h16M4 19h16",
  dense: "M4 5h16M4 9.7h16M4 14.3h16M4 19h16",
  roomy: "M4 4h16v6H4zM4 14h16v6H4z",
  search: "M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0M16 16l5 5",
  panel: "M6 3h12q3 0 3 3v12q0 3-3 3H6q-3 0-3-3V6q0-3 3-3M14 3v18M17.5 8v.2",
  spark: "M10 3Q9 12 2 13q7 1 8 9 1-8 8-9-7-1-8-10M18 2v6M15 5h6",
  pin: "M14 3l7 7-2 1-2-1-4 5v4l-8-8h4l5-4-1-2zM9 15l-6 6",
  edit: "M4 16L16 4q2-2 4 0t0 4L8 20l-5 1zM14 6l4 4",
  chat: "M20 14a4 4 0 0 1-4 4H9l-6 4V7a4 4 0 0 1 4-4h9a4 4 0 0 1 4 4z M8 9h7M8 13h4",
  ledger: "M5 3h14v18H5zM9 3v18m3-12h4m-4 4h4",
  task: "M20 12v5a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V7a3 3 0 0 1 3-3h7M9 10l3 3 9-9",
  reply: "M9 5l-6 6 6 6M4 11h9q7 0 8 8",
  reports: "M4 21V3h11l5 5v13z M14 3v6h6M8 12h7m-7 4h5",
  add: "M12 5v14M5 12h14",
  close: "M6 6l12 12M6 18L18 6",
  back: "M15 5l-7 7 7 7",
  refresh: "M20 11a8 8 0 1 0-2 6 M20 4v7h-7",
  prefs: "M3 7h4m4 0h10M3 17h10m4 0h4M7 5h4v4H7zm6 10h4v4h-4z",
  copy: "M8 8h12v13H8zM4 16V3h12v2",
};
const icon = (name, size = 18) =>
  '<svg aria-hidden="true" width="' +
  size +
  '" height="' +
  size +
  '" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7"><path d="' +
  paths[name] +
  '"/></svg>';
const pages = { chat: "会话管理", ledger: "事项台账", projects: "项目跟踪", reply: "回复审核", reports: "会话总结",desk:"客服中心" };
let data,
  sid = "",
  page = "chat",
  type = "全部",
  day = 0,
  query = "",
  limit = 80,
  messages = new Map(),
  version = 0,
  notice,
  updating = false;
let filter = "",
  stage = "",
  focusRef = "",
  marked = 0;
const stamp = (t) => new Date(t * 1000).toLocaleString("sv-SE").slice(0, 16);
const today = () => stamp(Date.now() / 1000).slice(0, 10);
const short = (t) => (!t ? "" : stamp(t).startsWith(today()) ? stamp(t).slice(11) : stamp(t).slice(5, 10));
const canUse = (s, action) => s?.native && data.state.nativeActions.includes(action);
const find = (id) => data.sessions.find((s) => s.id === id);
const title = (s) => s?.prefs.label || s?.name || "未选择会话";
const group = (s) => s.id.endsWith("@chatroom");
const todo = (t) => ["待确认", "待处理", "进行中", "待验收"].includes(t.status);
const selected = (x, y) => (x === y ? " selected" : "");
const avatar = (name, id) =>
  '<span class="avatar a' +
  ([...id].reduce((a, c) => a + c.codePointAt(0), 0) % 6) +
  '" data-avatar="' +
  esc(id) +
  '">' +
  esc([...name.trim()][0] || "微") +
  "</span>";
const faces = new Map(),
  loadingFaces = new Map(),
  faceObservers = new WeakMap();
async function requestFace(id) {
  const r = await api("avatar", { id });
  if (r.blob) return [URL.createObjectURL(r.blob)];
  if (!r.tiles) return [];
  const photos = [];
  // Leave browser connections available for live events and the active chat.
  for (let start = 0; start < r.tiles; start += 3) {
    const batch = Array.from({ length: Math.min(3, r.tiles - start) }, (_, i) =>
      api("avatar", { id, tile: start + i }).catch(() => null),
    );
    for (const part of await Promise.all(batch)) if (part?.blob) photos.push(URL.createObjectURL(part.blob));
  }
  return photos;
}
function forgetFace(id) {
  const entry = faces.get(id);
  if (entry) entry.urls.forEach((url) => URL.revokeObjectURL(url));
  faces.delete(id);
}
async function loadFace(el) {
  const id = el.dataset.avatar;
  if (!id || !el.isConnected) return;
  if (faces.has(id) && faces.get(id).expires <= Date.now()) forgetFace(id);
  if (!faces.has(id)) {
    if (!loadingFaces.has(id)) {
      const promise = requestFace(id)
        .then((urls) => {
          const ttl = urls.length === 1 ? 1800000 : urls.length ? 600000 : 30000;
          faces.set(id, { urls, expires: Date.now() + ttl });
          if (faces.size > 300) forgetFace(faces.keys().next().value);
        })
        .catch(() => {})
        .finally(() => loadingFaces.delete(id));
      loadingFaces.set(id, promise);
    }
    await loadingFaces.get(id);
  }
  const urls = faces.get(id)?.urls;
  if (!el.isConnected || !urls?.length) return;
  const pictures = await Promise.all(
    urls.map(async (url) => {
      const img = new Image();
      img.alt = "";
      img.src = url;
      try {
        await img.decode();
        return img;
      } catch {
        return null;
      }
    }),
  );
  const ready = pictures.filter(Boolean);
  if (!el.isConnected || !ready.length) return;
  if (ready.length === 1) {
    el.replaceChildren(ready[0]);
    return;
  }
  const grid = document.createElement("span");
  grid.className = "face-grid " + (ready.length <= 4 ? "two" : "three");
  grid.setAttribute("role", "img");
  grid.setAttribute("aria-label", "群成员组合头像");
  grid.title = "由本群成员头像组合";
  grid.append(...ready);
  el.replaceChildren(grid);
}
function watchAvatars(root) {
  if (!root) return;
  const key = root.id || "header";
  const old = faceObservers.get(root);
  if (old) old.disconnect();
  const obs = new IntersectionObserver(
    (entries) => {
      for (const x of entries)
        if (x.isIntersecting) {
          obs.unobserve(x.target);
          loadFace(x.target);
        }
    },
    { root: key === "header" ? null : root, rootMargin: "100px" },
  );
  faceObservers.set(root, obs);
  root.querySelectorAll("[data-avatar]").forEach((el) => {
    if (el.querySelector("img") && faces.get(el.dataset.avatar)?.expires > Date.now()) return;
    if (faces.get(el.dataset.avatar)?.expires > Date.now()) loadFace(el);
    else obs.observe(el);
  });
}
const btn = (action, label, symbol = "", attr = "") =>
  '<button type="button" data-do="' +
  action +
  '" ' +
  attr +
  ">" +
  (symbol ? icon(symbol) : "") +
  label +
  "</button>";
const options = (list, value) =>
  list.map((x) => "<option" + selected(x, value) + ">" + esc(x) + "</option>").join("");
const periods = { 0: "全部时间", 1: "近 24 小时", 7: "近 7 天", 30: "近 30 天" };
const range = (d) =>
  Object.keys(periods)
    .map((k) => '<option value="' + k + '"' + selected(+k, d) + ">" + periods[k] + "</option>")
    .join("");
function toast(text) {
  clearTimeout(notice);
  $("#toast").textContent = text;
  $("#toast").hidden = false;
  notice = setTimeout(() => ($("#toast").hidden = true), 3500);
}
async function api(action, params = {}, files = null) {
  const json=JSON.stringify(params);
  const header=files ? new TextEncoder().encode(json) : null;
  const r = await fetch("/api/" + action, {
    method: "POST",
    headers: {
      "Content-Type": files ? "application/octet-stream" : "application/json",
      ...(files ? {"X-Manifest-Length":String(header.length)} : {}),
      Authorization: "Bearer " + (launchKey || localStorage.getItem("consoleKey")),
    },
    body: files ? new Blob([header,...files]) : json,
  });
  if (action === "avatar" && r.ok && r.headers.get("Content-Type")?.startsWith("image/"))
    return { blob: await r.blob() };
  if (
    (action === "image" ||
      (action === "attachment" &&
        params.mode !== "document" &&
        !r.headers.get("Content-Type")?.startsWith("application/json"))) &&
    r.ok
  )
    return {
      blob: await r.blob(),
      thumbnail: r.headers.get("X-Thumbnail") === "1",
      preview: r.headers.get("X-Preview") || "",
    };
  const result = await r.json();
  if (r.status === 403) {
    launchKey = null;
    sessionStorage.removeItem("key");
    $("#chat").textContent = "请按 ⌘ + 空格，搜索「会话簿」并回车，打开已授权的管理台。";
    $("#list").hidden = $("#work").hidden = $("#inspector").hidden = true;
    $("#chat").hidden = false;
    $("main").classList.add("detail");
    data = null;
    throw Error("请按 ⌘ + 空格，搜索「会话簿」并回车，打开已授权的管理台。");
  }
  if (!r.ok || result.error) throw Object.assign(Error(result.error), { unknown: !!result.unknown, partial: !!result.partial });
  if (launchKey) {
    localStorage.setItem("consoleKey", launchKey);
    sessionStorage.removeItem("key");
    launchKey = null;
  }
  return result;
}
let imageObserver,
  previewUrl,
  pendingPreview = 0;
const thumbCache = new Map();
function clearImages() {
  imageObserver?.disconnect();
  for (const url of thumbCache.values()) URL.revokeObjectURL(url);
  thumbCache.clear();
}
async function thumbnail(button, session) {
  const ref = button.dataset.ref,
    key = JSON.stringify([session, ref]);
  button.textContent = "加载图片…";
  try {
    let url = thumbCache.get(key);
    if (!url) {
      const result = await api("image", { session, ref, thumbnail: true });
      if (!button.isConnected || session !== sid) return;
      url = URL.createObjectURL(result.blob);
      thumbCache.set(key, url);
      if (thumbCache.size > 60) {
        const oldest = thumbCache.keys().next().value;
        URL.revokeObjectURL(thumbCache.get(oldest));
        thumbCache.delete(oldest);
      }
    }
    const img = new Image();
    img.alt = "微信图片，点击查看大图";
    img.src = url;
    await img.decode();
    button.replaceChildren(img);
    button.title = "查看大图";
  } catch (e) {
    button.textContent = (e.name === "EncodingError" ? "浏览器不支持该图片" : e.message) + " · 点击重试";
    button.title = "重新读取图片";
  }
}
const startedMedia = new WeakSet();
function observeImages(box) {
  if (imageObserver?.root !== box) {
    imageObserver?.disconnect();
    const session = sid;
    imageObserver = new IntersectionObserver(
      (entries, observer) => {
        for (const entry of entries)
          if (entry.isIntersecting && entry.target.isConnected) {
            observer.unobserve(entry.target);
            if (startedMedia.has(entry.target)) continue;
            startedMedia.add(entry.target);
            if (entry.target.classList.contains("photo")) thumbnail(entry.target, session);
            else cover(entry.target, session);
          }
      },
      { root: box, rootMargin: "240px 0px" },
    );
  }
  for (const el of box.querySelectorAll(".photo,.cover,.sticker"))
    if (!startedMedia.has(el)) imageObserver.observe(el);
}
const viewer = $("#viewer");
function releasePreview() {
  pendingPreview++;
  if (previewUrl) URL.revokeObjectURL(previewUrl);
  previewUrl = null;
  viewer.replaceChildren();
}
viewer.addEventListener("close", () => {
  if (!viewer.open) releasePreview();
});
viewer.addEventListener("click", (e) => {
  if (e.target.tagName === "IMG") {
    e.target.classList.toggle("zoom");
  } else if (!e.target.closest("button")) viewer.close();
});
async function preview(button) {
  releasePreview();
  const revision = pendingPreview,
    session = sid,
    ref = button.dataset.ref;
  const active = () => viewer.open && pendingPreview === revision && session === sid;
  const label = document.createElement("span");
  label.setAttribute("role", "status");
  label.textContent = "正在读取大图…";
  const img = button.querySelector("img");
  if (img) {
    viewer.style.setProperty("--aspect", img.naturalWidth / img.naturalHeight);
    viewer.append(img.cloneNode());
  }
  viewer.append(label);
  if (!viewer.open) viewer.showModal();
  viewer.scrollTop = viewer.scrollLeft = 0;
  const retry = document.createElement("button");
  retry.type = "button";
  retry.textContent = "重新读取";
  retry.onclick = () => preview(button);
  const status = document.createTextNode("");
  let quality = 0, requested = false, target = 4, waiting = false;
  function showStatus(text, allowRetry = false) {
    status.textContent = text ? " · " + text : "";
    label.append(status);
    if (allowRetry) label.append(retry);
  }
  // Only an explicit preview can start one download. Poll the local cache
  // without resubmitting, and keep the best image if WeChat is offline.
  for (const delay of [0, 800, 1600, 3200, 5000, 8000, 12000]) {
    if (delay) await sleepUntilRetry(delay);
    if (!active()) return;
    let url;
    try {
      const result = await api("image", { session, ref, thumbnail: false });
      if (!active()) return;
      const nextQuality = result.thumbnail ? (result.preview.startsWith("bubble") ? 2 : 1)
        : result.preview === "original" ? 4 : 3;
      if (nextQuality > quality) {
        url = URL.createObjectURL(result.blob);
        const full = new Image();
        full.src = url;
        full.alt = "微信图片";
        await full.decode();
        if (!active()) return;
        viewer.style.setProperty("--aspect", full.naturalWidth / full.naturalHeight);
        const current = viewer.querySelector("img");
        if (current?.classList.contains("zoom")) full.className = "zoom";
        if (current) current.replaceWith(full);
        else viewer.prepend(full);
        if (previewUrl) URL.revokeObjectURL(previewUrl);
        quality = nextQuality;
        previewUrl = url;
        url = null;
        const kind = ["", "仅有缩略图", "缓存预览图", "普通大图", "原图"][quality];
        label.textContent = kind + " · " + full.naturalWidth + " × " + full.naturalHeight +
          " · 点图缩放，点击空白关闭";
        if (quality >= target) return;
        label.append(status);
        if (requested && !waiting) label.append(retry);
      }
    } catch (e) {
      if (!active()) return;
      if (!quality && !requested) {
        label.textContent = viewer.querySelector("img") ? "已放大缩略图" : e.message;
      }
    } finally {
      if (url) URL.revokeObjectURL(url);
    }
    if (requested) continue;
    requested = true;
    // The viewer pauses overview refreshes. Let the server probe the current
    // connection on each explicit click, including retries after a login.
    if (!data || !find(session)?.native) {
      if (quality === 3) return;
      showStatus("当前会话不支持下载，可在微信打开后重读", true);
      continue;
    }
    showStatus("正在请求原图…");
    try {
      const result = await api("loadimage", { session, ref });
      if (!active()) return;
      if (result.cached) {
        if (quality === 3) {
          status.remove();
          return;
        }
        showStatus("微信已有缓存，正在重新读取…");
      } else {
        target = result.original === false ? 3 : 4;
        showStatus(target === 3 ? "正在下载普通大图…" : "正在下载原图…");
      }
      waiting = true;
    } catch (e) {
      if (!active()) return;
      showStatus(e.message, true);
    }
  }
  if (active() && waiting) showStatus("暂未读到清晰图片，可能已过期或格式不支持", true);
}
async function markRead(snapshot) {
  const { id: session, seq, nativeUnread, cleared } = snapshot;
  const current = find(session);
  if (current && !current.muted && current.cleared === cleared) {
    current.unread = Math.max(0, current.nativeUnread - nativeUnread);
    drawNav();
    people();
  }
  try {
    const sync = canUse(snapshot, "read");
    const result = await api("read", { session, seq, nativeUnread, cleared, sync });
    if (result.warning) toast(result.warning);
    if (result.submitted) {
      setTimeout(async () => {
        await reload();
        if (!data) return;
        const latest = find(session);
        if (sid === session && latest?.cleared === cleared && latest.nativeUnread >= nativeUnread)
          toast("会话簿已读，尚未检测到微信清除未读数");
      }, 3000);
    }
  } catch (e) {
    toast("未能保存已读位置");
    await reload();
  }
}
function deferIncoming(box) {
  if (!query && !day && !focusRef && limit <= 80 && box.scrollHeight - box.scrollTop - box.clientHeight < 80)
    return false;
  if (!$("#jump"))
    $(".bottom")?.insertAdjacentHTML("afterbegin", btn("jump", "查看新消息", "", "id=jump"));
  return true;
}
const systemKinds = [51, 10000, 10002];
const groupSeconds = 300;
// Consecutive messages from one person share a heading. This is a class on the
// synced row, not generated markup, so a sliding window never rebuilds its images.
function groupLines(box) {
  let lead = null;
  for (const line of box.querySelectorAll(".line")) {
    const m = messages.get(line.dataset.ref);
    const joined = !!lead && !!m.sender && lead.sender === m.sender && lead.mine === m.mine &&
      !systemKinds.includes(m.kind) && !systemKinds.includes(lead.kind) &&
      m.time - lead.time < groupSeconds && !line.previousElementSibling?.matches(".date");
    line.classList.toggle("follow", joined);
    if (!joined) lead = m;
  }
}
async function loadChat(keep = false, readOnOpen = false, incoming = false) {
  const snapshot = find(sid);
  const requestedSeq = snapshot?.seq;
  const v = ++version,
    box = $("#messages");
  if (!box || !snapshot) return;
  try {
    const result = await api("messages", { session: sid, query, days: day, limit });
    if (v !== version || page !== "chat" || !box.isConnected) return;
    // The reader can scroll up while a live request is in flight.
    if (incoming && deferIncoming(box)) return;
    const prev = box.scrollHeight - box.scrollTop,
      bottom = prev - box.clientHeight < 80;
    messages = new Map(result.rows.map(m => [m.ref, m]));
    let date = "";
    const rows = [];
    if (result.more) rows.push(["more", limit < 5000
      ? btn("more", "加载更早的消息", "", 'class="center"')
      : '<small class="center">已显示最近 5000 条匹配记录，请缩小查询范围</small>']);
    for (const m of messages.values()) {
      const d = stamp(m.time).slice(0, 10);
      if (d !== date) rows.push(["day:" + d, '<div class="date">' + (d === today() ? "今天" : d) + "</div>"]);
      date = d;
      const ref = esc(m.ref);
      rows.push([m.ref,
        '<article class="line ' +
        (m.mine ? "mine " : "") +
        (focusRef === m.ref ? "hit" : "") +
        '" data-ref="' + ref + '">' +
        avatar(m.who, m.sender) +
        '<div class="body"><div class="who" title="' +
        esc(m.sender) +
        '">' +
        esc(m.who) +
        "<time>" +
        stamp(m.time).slice(11) +
        "</time></div>" +
        renderMessage(m, ref) +
        "</div>" +
        '<div class="messageActions">' +
        btn(
          "compose",
          "",
          "reply",
          'data-id="' + ref + '" class="plus" title="回复这条消息" aria-label="回复这条消息"',
        ) +
        btn(
          "from",
          "",
          "add",
          'data-id="' + ref + '" class="plus" title="记入台账" aria-label="记入台账"',
        ) +
        "</div></article>"
      ]);
    }
    if (!messages.size) rows.push(["empty", '<div class="empty">没有匹配的聊天记录</div>']);
    $("#jump")?.remove();
    syncRows(box, rows);
    groupLines(box);
    observeImages(box);
    watchAvatars(box);
    const hit = $(".hit");
    if (focusRef) {
      if (hit) hit.scrollIntoView({ block: "center" });
      else toast("最近 5000 条记录中找不到原消息");
      focusRef = "";
    } else box.scrollTop = keep && (!bottom || limit > 80) ? box.scrollHeight - prev : box.scrollHeight;
    marked = requestedSeq;
    if (readOnOpen && snapshot.nativeUnread && messages.size) markRead(snapshot);
  } catch (e) {
    if (v !== version || page !== "chat") return;
    if (keep && box.querySelector(".line")) toast(e.message);
    else {
      rowCache.delete(box);
      box.textContent = e.message;
    }
  }
}
function workspace() {
  if (page === "projects") return projectWorkspace();
  if (page==="desk") return openDesk();
  const isLedger = page === "ledger",
    isReport = page === "reports";
  const stages = isLedger
    ? ["全部", ...taskStates]
    : ["全部", "待审核", "已处理", "已忽略"];
  if (!stage) stage = page === "reply" ? "待审核" : "全部";
  $("#work").innerHTML =
    '<header class="between"><h1>' +
    icon(page) +
    pages[page] +
    ' <small id="recordCount"></small>' +
    "</h1>" +
    (isLedger
      ? ledgerHeader()
      : isReport
        ? btn("summary", "生成总结", "add", 'class="main"')
        : btn("prefs", "回复设置", "prefs")) +
    '</header><div class="bar"><label class="find">' +
    icon("search", 16) +
    '<input type="search" id="workSearch" aria-label="搜索记录" placeholder="搜索会话及内容" value="' +
    esc(filter) +
    '"></label>' +
    (isReport
      ? ""
      : '<div class="tabs">' +
        stages.map((s) => btn("stage", s, "", 'aria-pressed="' + (stage === s) + '" class="' + (stage === s ? "active" : "") + '"')).join("") +
        "</div>") +
    '</div>' + (isLedger ? '<div class="ledger-tools"></div>' : '') + '<div class="scroll" id="records"></div>';
  records();
}
function records() {
  if (page === "projects") return renderProjects();
  if (page==="desk") return refreshDesk();
  const items = page === "ledger" ? data.tasks : page === "reply" ? data.drafts : data.reports;
  const terms=searchTerms(filter);
  const matches = items.filter(
    (t) =>
      (!t.status || stage === "全部" || t.status === stage) &&
      matchesTerms(terms,[customer(t.session),t.session,t.project,...taskFields(t),t.content,t.answer,t.sender],
        page==="ledger"?t.id:undefined),
  );
  const body=page==="ledger"?ledgerRows(matches):matches;
  $("#recordCount").textContent = body.length;
  const rows = body.map((t) => {
    const attr = 'data-id="' + t.id + '"';
    const late = overdue(t);
    return [t.id,
      '<article class="record">' +
      avatar(title(find(t.session)), t.session) +
      '<div class="grow"><div class="row">' +
      (t.status ? '<span class="badge">' + esc(t.status) + "</span>" : "") +
      '<b class="cut">' +
      esc(title(find(t.session))) +
      "</b><small>" +
      stamp(t.updated || t.created) +
      "</small></div>" +
      (t.title ? "<h3>" + esc(t.category) + " · " + esc(t.title) + "</h3>" : "") +
      (page === "ledger" ? ledgerMeta(t) : "") +
      "<p>" +
      withFaces(t.content || t.detail || t.answer || "") +
      "</p>" +
      (t.due
        ? '<span class="badge ' +
          (late ? "late" : "") +
          '">' +
          (late ? "已逾期 · " : t.status === "待确认" ? "待核对交期 " : "截止 ") +
          esc(t.due) +
          "</span>"
        : "") +
      (t.sender ? "<small>发送者 " + esc(t.sender) + "</small>" : "") +
      '</div><div class="actions">' +
      (find(t.session)
        ? btn("goto", t.source ? "查看原消息" : "打开会话", "", attr)
        : "<small>会话已删除</small>") +
      (page === "ledger"
        ? ledgerActions(t, attr)
        : page === "reply"
          ? btn("review", "审核", "", attr)
          : btn("copy", "复制", "copy", attr)) +
      "</div></article>"
    ];
  });
  if (!rows.length) rows.push(["empty", '<div class="empty">' +
      icon(page, 36) +
      "<h3>暂无" +
      (stage === "全部" || page === "reports" ? "" : stage) +
      "记录</h3>" +
      (filter
        ? "试试其他关键词"
        : page === "reply"
          ? "在会话设置中配置关键词和回复内容，匹配的新消息将在这里生成草稿。"
          : page === "ledger"
            ? "可从聊天记录旁的加号创建事项，也可以直接新增。"
            : "选择会话和时间范围，生成并保存总结。") +
      "</div>"]);
  syncRows($("#records"), rows);
  watchAvatars($("#records"));
}
function show(next, readOnOpen = false) {
  if(next!=="chat") chatOrigin=null;
  if (narrow.matches) detailOpen = false;
  if (page !== next) Object.assign(ledgerFilters, emptyLedger);
  page = next;
  stage = "";
  filter = "";
  drawNav();
  $("#work").hidden = page === "chat";
  $("#chat").hidden = $("#list").hidden = page !== "chat";
  if (page === "chat") {
    people();
    chat(readOnOpen);
  } else {
    $("#inspector").hidden = true;
    workspace();
  }
}
let chatOrigin=null;
function openChat(id, ref = "", project) {
  chatOrigin=null;
  if(page==="projects") {
    const current=projectGroups().find(p=>p.session===id && p.key===tracking.key);
    if(current) chatOrigin={session:id,project:current.project,page,tracking:{...tracking},tasks:{...taskView},
      word:$("#projectSearch").value,top:$("#projectScroll").scrollTop};
  } else if(page==="ledger") {
    chatOrigin={session:id,project,page,stage,filter,filters:{...ledgerFilters},top:$("#records").scrollTop};
  }
  if(chatOrigin) chatOrigin.account=data.state.replyScope;
  if (sid !== id) clearImages();
  sid = id;
  query = "";
  day = 0;
  limit = ref ? 5000 : 80;
  focusRef = ref;
  marked = 0;
  $("main").classList.add("detail");
  show("chat", true);
}
function returnFromChat() {
  const saved=chatOrigin;
  chatOrigin=null;
  if(!saved || saved.session!==sid || saved.account!==data.state.replyScope) return;
  show(saved.page);
  if(saved.page==="projects") {
    Object.assign(tracking,saved.tracking);
    Object.assign(taskView,saved.tasks);
    $("#projectSearch").value=saved.word;
    renderProjects();
    $("#projectScroll").scrollTop=saved.top;
  } else {
    stage=saved.stage;
    filter=saved.filter;
    Object.assign(ledgerFilters,saved.filters);
    workspace();
    $("#records").scrollTop=saved.top;
  }
}
async function reload(force = false) {
  if (updating) {
    if (force) setTimeout(() => reload(true), 300);
    return;
  }
  updating = true;
  try {
    const before = data;
    if (force) {
      for (const [id, entry] of faces) if (!entry.urls.length || entry.urls.length > 1) forgetFace(id);
    }
    data = await api("overview", { refresh: force });
    if (deleting && !find(deleting)) {
      const synced = data.state.syncedDeletions.includes(deleting);
      deleting = "";
      updateDeletionBanner();
      toast(synced ? "微信已删除该聊天，会话簿已同步" : "会话已从列表移除，请核对微信删除记录");
    }
    if (!find(sid) && (sid || data.sessions.length)) {
      if (sid) {
        clearImages();
        messages.clear();
        version++;
        query = focusRef = "";
        day = marked = 0;
        limit = 80;
        $("main").classList.remove("detail");
      }
      sid = data.sessions[0]?.id || "";
      force = true;
    }
    if (!before) {
      const draft = !paused() && readOpenReply();
      const portrait = !paused() && resumePortrait();
      if (draft || portrait) sid = (draft || portrait).session;
      show("chat");
      if (draft) composeReply(null, draft);
      else if (portrait) openPortrait(portrait.session, portrait.member);
      return;
    }
    drawNav();
    if (document.hidden && !force) return;
    if (page === "chat") {
      people();
      if (!force) renderInspector();
      if (force) chat();
      else if (find(sid)?.seq !== marked) {
        const box = $("#messages");
        if (box && !deferIncoming(box)) await loadChat(true, false, true);
      }
    } else {
      records();
    }
  } catch (e) {
    setMarkup($("#status"), "连接失败");
    $("#status").className = "error";
    if (!data) $("#chat").textContent = e.message;
    else if (force) toast(e.message);
  } finally {
    updating = false;
  }
}
const field = (label, key, value = "", max = 120, lines = 0, req = false) =>
  "<label>" +
  label +
  (lines ? '<textarea rows="' + lines + '"' : '<input type="text" value="' + esc(value) + '"') +
  ' name="' +
  key +
  '" maxlength="' +
  max +
  '"' +
  (req ? " required" : "") +
  ">" +
  (lines ? esc(value) + "</textarea>" : "") +
  "</label>";
const check = (key, label, on) =>
  '<label class="row"><input name="' +
  key +
  '" type="checkbox" ' +
  (on ? "checked" : "") +
  ">" +
  label +
  "</label>";
function sessionSelect(id, locked = false) {
  return (
    '<label>关联会话<select name="session" ' +
    (locked ? "disabled" : "") +
    ">" +
    data.sessions
      .map(
        (s) =>
          '<option value="' +
          esc(s.id) +
          '"' +
          selected(s.id, id) +
          ">" +
          esc(title(s)) +
          " · " +
          esc(s.id) +
          "</option>",
      )
      .join("") +
    "</select></label>"
  );
}
function modal(heading, contents, save, callback, extra = "") {
  const f = $("#editor"),
    d = $("#modal");
  f.innerHTML =
    '<div class="between"><h2>' +
    heading +
    "</h2>" +
    btn("close", "", "close", 'aria-label="关闭" class="ghost"') +
    "</div>" +
    contents +
    '<div id="failure" role="alert" hidden></div><div class="actions">' +
    extra +
    btn("close", "取消") +
    '<button class="main" type="submit">' +
    save +
    "</button></div>";
  d.className = "";
  f.onsubmit = async (e) => {
    e.preventDefault();
    const b = f.querySelector("[type=submit]");
    if (b.disabled) return;
    b.disabled = true;
    try {
      const result = await callback(Object.fromEntries(new FormData(f)));
      if (result !== false) {
        d.close();
        await reload(true);
        toast("已保存");
      }
    } catch (err) {
      if (err.unknown) b.dataset.unknown = "true";
      if (!b.isConnected || !d.open) return toast(err.message);
      $("#failure").hidden = false;
      $("#failure").textContent = err.message;
    } finally {
      b.disabled = !!b.dataset.unknown;
    }
  };
  if (!d.open) d.showModal();
}
function prefs(id) {
  if (!find(id)) return toast("请先选择会话");
  const p = find(id).prefs;
  modal(
    "会话设置",
    sessionSelect(id, page === "chat") +
      field("本机备注名", "label", p.label, 50) +
      field("会话备注", "note", p.note, 1000, 2) +
      check("pinned", "在会话簿中置顶（排在微信置顶之后）", p.pinned) +
      "<h3>自动回复</h3>" +
      check("enabled", "收到匹配消息时自动拟稿", p.enabled) +
      '<div class="note">仅匹配开启后收到的文字消息。草稿进入「回复审核」，不会直接发到微信。</div>' +
      field("消息包含的关键词", "keyword", p.keyword, 100) +
      field("回复草稿模板", "answer", p.answer, 1000, 3),
    "保存设置",
    (v) => api("prefs", { ...v, session: id, pinned: !!v.pinned, enabled: !!v.enabled }),
  );
  const form = $("#editor"),
    toggle = () => {
      for (const key of ["keyword", "answer"]) form.elements[key].required = form.elements.enabled.checked;
    };
  toggle();
  form.elements.enabled.onchange = toggle;
  form.elements.session.onchange = (e) => prefs(e.target.value);
}
function review(t) {
  const s = find(t.session);
  const direct = canUse(s, "send");
  modal(
    "审核回复",
    sessionSelect(t.session, true) +
      (direct
        ? '<div class="note">发送后将标为已处理。单独保存状态不会发送。</div>'
        : '<div class="note">编辑后可复制到微信。修改状态只更新本机记录。</div>') +
      field("回复内容", "answer", t.answer, 1000, 5, true) +
      '<label>审核状态<select name="status">' +
      options(["待审核", "已处理", "已忽略"], t.status) +
      "</select></label>",
    "保存状态",
    (v) => api("draft", { ...v, id: t.id, session: t.session }),
    btn("copyField", "复制回复", "copy") +
      (direct ? btn("sendDraft", "发送", "reply", 'data-id="' + t.id + '"') : ""),
  );
  replyAttachments(s);
}
function summary() {
  modal(
    "生成会话总结",
    sessionSelect(sid) +
      '<label>统计范围<select name="days">' +
      range(day || 1) +
      "</select></label>" +
      '<div class="note">本机提取讨论主题、问题、行动信息和未完成事项，最多分析最近 5000 条。可编辑后保存。</div>',
    "生成总结",
    async (v) => {
      const result = await api("messages", { session: v.session, days: +v.days, limit: 5000 });
      if (!$("#modal").open || !$("#editor select[name=days]")) return false;
      const rows = result.rows;
      const text = rows.filter((r) => [1, 49].includes(r.kind) || (r.kind === 34 && r.card?.detail))
        .map((r) => r.kind === 34 ? { ...r, text: "[语音转写 · 待核对] " + r.card.detail } : r)
        .filter((r) => r.text.trim().length >= 3);
      const extract = (re) =>
        [
          ...new Set(
            text
              .filter((r) => re.test(r.text))
              .map((r) => r.who + " · " + r.text.replace(/\s+/g, " ").slice(0, 110)),
          ),
        ].slice(-6);
      const words = new Map();
      const segmenter = new Intl.Segmenter("zh", { granularity: "word" });
      for (const r of text)
        for (const part of segmenter.segment(r.text.slice(0, 350))) {
          const w = part.segment;
          if (
            part.isWordLike &&
            w.length >= 2 &&
            !/^(这个|那个|什么|就是|我们|你们|可以|还是|没有|怎么|一个|现在|已经|他们|自己|然后|时候|感觉|真的|知道|链接|消息|http|https|com|www|\d+)$/.test(
              w,
            )
          )
            words.set(w, (words.get(w) || 0) + 1);
        }
      const keys = [...words]
        .filter((x) => x[1] > 1)
        .sort((a, b) => b[1] - a[1])
        .slice(0, 7)
        .map((x) => x[0]);
      const topics = text
        .filter((r) => r.text.length >= 8)
        .map((r) => ({ r, n: keys.filter((k) => r.text.includes(k)).length }))
        .sort((a, b) => b.n - a.n)
        .slice(0, 4)
        .map(({ r }) => r.who + " · " + r.text.replace(/\s+/g, " ").slice(0, 110));
      const lines = [
        title(find(v.session)) + " · " + periods[v.days] + "（截至 " + stamp(Date.now() / 1000) + "）",
        (result.more ? "仅统计最近 " : "共 ") +
          rows.length +
          " 条消息，涉及 " +
          new Set(rows.map((r) => r.sender).filter(Boolean)).size +
          " 位发送者，我发出 " +
          rows.filter((r) => r.mine).length +
          " 条。",
      ];
      if (keys.length) lines.push("高频词 · " + keys.join("、"));
      const section = (name, items) => {
        if (items.length) lines.push("\n" + name, ...items.map((x) => "• " + x));
      };
      section("讨论摘录", topics);
      section("提出的问题", extract(/[?？]|怎么|能否|是否|请问|为什么/));
      section(
        "行动与反馈摘录",
        extract(/需要|希望|建议|打算|计划|安排|约定|确定|完成|报错|失败|闪退|修复|跟进|明天|下周/),
      );
      section(
        "当前未完成事项",
        data.tasks
          .filter((t) => t.session === v.session && todo(t))
          .map((t) => t.title + "（" + t.status + (t.due ? "，截止 " + t.due : "") + "）"),
      );
      modal(
        "核对总结",
        field("总结内容", "content", lines.join("\n").slice(0, 16000), 16000, 16, true),
        "保存总结",
        (value) => api("report", { ...value, session: v.session }),
        btn("copyField", "复制", "copy"),
      );
      return false;
    },
    btn("digest", "精华与素材"),
  );
}
let deleting = "",
  deleteTimer;
function updateDeletionBanner(warning = "") {
  clearTimeout(deleteTimer);
  const box = $("#deleteNotice");
  box.hidden = !deleting;
  box.replaceChildren();
  if (!deleting) return;
  const info = document.createElement("span");
  info.textContent =
    "「" + title(find(deleting)) + "」" + (warning || "正在等待微信端删除记录，最长 5 分钟。");
  box.append(info);
  box.insertAdjacentHTML("beforeend", btn("cancelDelete", "停止等待"));
  deleteTimer = setTimeout(() => {
    deleting = "";
    updateDeletionBanner();
    toast("未收到微信删除确认");
  }, 300000);
}
let deletingNow = false;
async function deleteNow(button) {
  const id = button.dataset.session;
  const s = find(id);
  if (!s || sid !== id || !canUse(s, "deletechat") || deletingNow) return;
  if (deleting) return toast("请等待上一次删除完成");
  deletingNow = button.disabled = true;
  try {
    const result = await api("deletechat", {
      session: id,
      name: s.name,
      seq: s.seq,
      confirmed: true,
      includeRecords: !!$("#inspector [name=includeRecords]")?.checked,
    });
    if (!result.submitted || !result.watching) return;
    deleting = id;
    updateDeletionBanner("已向微信提交删除，正在等待删除记录。停止等待不会撤销删除。");
    await reload();
  } finally {
    deletingNow = button.disabled = false;
  }
}
function confirmDelete(id) {
  const s = find(id);
  if (!s) return;
  if (deleting) return toast("请先完成上一次删除，或停止等待");
  const linked = Object.hasOwn(data.clients, id) || [...data.tasks, ...data.reports].some((t) => t.session === id);
  modal(
    "同步微信删除记录",
    '<div class="replyTarget">' +
      avatar(title(s), id) +
      '<div class="grow"><b class="cut">' +
      esc(s.name) +
      '</b><small class="cut">' +
      esc(id) +
      "</small></div></div>" +
      '<p class="deleteNote">当前会话未连接微信删除接口。开启同步只会等待 5 分钟，不会操作微信或删除微信聊天。</p>' +
      '<div class="note">仅在这段时间内检测到该聊天已从微信删除，才会清除会话簿中的设置、草稿和监听记录。此操作不可恢复。</div>' +
      (linked ? check("includeRecords", "同时删除客户档案、事项台账、变更历史和已保存总结", false) : ""),
    "等待微信删除记录",
    async (values) => {
      const result = await api("watchdelete", {
        session: id,
        name: s.name,
        confirmed: true,
        includeRecords: !!values.includeRecords,
      });
      deleting = id;
      updateDeletionBanner(result.warning);
      $("#modal").close();
      await reload();
      return false;
    },
  );
  $("#editor [type=submit]").classList.add("danger");
  $("#editor .actions [data-do=close]").focus();
  watchAvatars($("#editor"));
}
async function sendReply(s, text, replyRef = "", replyScope = data.state.replyScope) {
  if (!text) throw Error("请输入回复内容");
  if (new TextEncoder().encode(text).length > 4000) throw Error("回复过长，请缩短内容或取消引用");
  try {
    const result = await api("send", { session: s.id, name: s.name, text, replyRef, replyScope });
    if (result.submitted) return;
  } catch (error) {
    if (error.unknown !== undefined) throw error;
  }
  throw Object.assign(Error("发送结果未知，请先核对微信聊天记录，避免重复发送"), { unknown: true });
}
function replyText() {
  const f = $("#editor"),
    body = f.elements.answer.value.trim();
  if (!body) throw Error("请输入回复内容");
  return (f.elements.includeQuote?.checked ? f.dataset.quote + "\n" : "") + body;
}
// Keep the open composer in this tab's session storage until submission or dismissal.
const replyKey = "openReply";
function storeOpenReply(draft) {
  try {
    if (draft) sessionStorage.setItem(replyKey, JSON.stringify(draft));
    else sessionStorage.removeItem(replyKey);
  } catch {
    toast("浏览器无法暂存回复，请先复制内容");
  }
}
function readOpenReply() {
  try {
    const saved = JSON.parse(sessionStorage.getItem(replyKey));
    if (!saved) return null;
    const age = Date.now() - saved.at;
    if (
      data.state.replyScope && saved.scope === data.state.replyScope && find(saved.session) &&
      age >= 0 && age < 86400000 &&
      typeof saved.answer === "string" && saved.answer.trim() && saved.answer.length <= 4000 &&
      typeof saved.quote === "string" && typeof saved.ref === "string" &&
      typeof saved.pending === "boolean" && typeof saved.include === "boolean"
    ) return saved;
  } catch {
    // A damaged browser entry must not prevent loading the inbox.
  }
  storeOpenReply(null);
  return null;
}
function replySuggestions(input, request, start, pending) {
  const panel = $("#replyAssist");
  if (!panel) return;
  const local = $("#draftLocal"), notice = $("#draftStatus"), preview = $("#draftContext"),
    excerpt = $("#draftLines"), agents = $("#draftAgents"), picker = $("#draftAgent"),
    generate = $("#draftGenerate"), alternative = $("#draftAlternative"),
    candidate = $("#draftCandidate"), use = $("#draftUse"), undo = $("#draftUndo");
  let snapshot = "", previous = "", lastDraft = "", busy = false;
  const active = () => panel.isConnected && $("#modal").open && !pending() && sid === request.session;
  function fill(text) {
    previous = input.value;
    lastDraft = input.value = text;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    undo.hidden = !previous || previous === text;
    alternative.hidden = true;
  }
  use.onclick = () => {
    if (active()) fill(candidate.textContent);
  };
  undo.onclick = () => {
    if (!active()) return;
    input.value = previous;
    lastDraft = "";
    input.dispatchEvent(new Event("input", { bubbles: true }));
    undo.hidden = true;
  };
  input.addEventListener("input", () => {
    if (input.value !== lastDraft) undo.hidden = true;
  });
  picker.onchange = () => { generate.disabled = busy || !picker.value; };
  const lastAgentKey = "replyAgent." + request.replyScope;
  let contextSize = 0;
  function showContext(rows) {
    contextSize = rows.length;
    preview.hidden = !rows.length;
    preview.querySelector("summary").textContent = "查看对话上下文 · " + rows.length + " 条";
    excerpt.replaceChildren();
    let end = rows.length;
    function renderEarlier() {
      const start = Math.max(0, end - 60), fragment = document.createDocumentFragment();
      const oldHeight = excerpt.scrollHeight;
      for (const m of rows.slice(start, end)) {
        const line = document.createElement("div"), label = document.createElement("b");
        label.textContent = m.speaker + (m.voice ? "（语音转写）" : "") + "　" + m.time;
        if (m.speaker === "我") line.classList.add("ownTurn");
        line.append(label);
        if (m.quote) {
          const quote = document.createElement("small");
          quote.textContent = "引用「" + m.quote + "」";
          line.append(quote);
        }
        line.append(document.createTextNode(m.text));
        fragment.append(line);
      }
      end = start;
      excerpt.prepend(fragment);
      excerpt.scrollTop += excerpt.scrollHeight - oldHeight;
    }
    renderEarlier();
    excerpt.onscroll = () => { if (end && excerpt.scrollTop < 60) renderEarlier(); };
  }
  preview.ontoggle = () => {
    if (preview.open) excerpt.scrollTop = excerpt.scrollHeight;
  };
  async function draft(agent) {
    if (!active() || busy) return;
    busy = local.disabled = generate.disabled = picker.disabled = true;
    notice.textContent = agent ? "智能体正在拟稿…" : "正在读取当前会话…";
    alternative.hidden = true;
    if (!agent) preview.hidden = agents.hidden = true;
    try {
      const params = { ...request };
      if (agent) Object.assign(params, { agent, approved: true, snapshot });
      const result = await api("suggest", params);
      if (!active()) return;
      if (!agent) {
        snapshot = result.snapshot;
        showContext(result.context);
        let choice = picker.value;
        try { choice ||= sessionStorage.getItem(lastAgentKey); } catch { /* Optional preference. */ }
        picker.replaceChildren(new Option("选择智能体", ""));
        for (const [id, name] of Object.entries(result.agents)) picker.add(new Option(name, id));
        if (choice && Object.hasOwn(result.agents, choice)) picker.value = choice;
        agents.hidden = picker.options.length < 2;
        notice.textContent = ["本机规则草稿", result.who, result.kind, result.note].filter(Boolean).join(" · ");
      } else {
        try { sessionStorage.setItem(lastAgentKey, agent); } catch { /* Keep the result usable. */ }
        notice.textContent = result.agent + " 已结合 " + contextSize + " 条消息拟稿";
      }
      if (!input.value || input.value === lastDraft) fill(result.reply);
      else {
        candidate.textContent = result.reply;
        alternative.hidden = false;
      }
    } catch (error) {
      if (active()) notice.textContent = error.message || "生成失败，请稍后再试";
    } finally {
      busy = local.disabled = picker.disabled = false;
      generate.disabled = !picker.value;
    }
  }
  local.onclick = () => draft("");
  generate.onclick = () => { if (picker.value) draft(picker.value); };
  if (start) draft("");
}
function composeReply(message, saved = null, start = false) {
  const session = sid,
    s = find(session);
  if (!s) return toast("请先选择会话");
  const excerpt = message
    ? String(message.text || message.card?.title || "[" + (message.card?.label || "消息") + "]")
        .replace(/\s+/g, " ")
        .slice(0, 140)
    : "";
  const direct = canUse(s, "send");
  const quote = saved?.quote ?? (message ? "「" + message.who + "：" + excerpt + "」" : "");
  const ref = saved?.ref ?? message?.ref ?? "";
  const scope = data.state.replyScope;
  let pending = saved?.pending ?? false;
  function remember() {
    if (!input.isConnected || !$("#modal").open) return;
    const answer = input.value;
    const include = !!$("#editor [name=includeQuote]")?.checked;
    storeOpenReply(answer.trim() ? { scope, session, answer, quote, ref, include, pending, at: Date.now() } : null);
  }
  modal(
    "回复消息",
    '<div class="replyTarget">' +
      avatar(title(s), session) +
      '<div class="grow"><b class="cut">' +
      esc(title(s)) +
      '</b><small class="cut">' +
      esc((s.name !== title(s) ? s.name + " · " : "") + session) +
      "</small></div></div>" +
      (quote
        ? "<blockquote>" +
          withFaces(quote) +
          "</blockquote>" +
          check("includeQuote", "附上这段原文（纯文字）", saved?.include ?? true)
        : "") +
      (pending ? "" :
        '<section id="replyAssist" aria-label="回复建议">' +
        '<div class="draftRow"><button type="button" id="draftLocal">' +
        icon("spark", 16) + '本机生成回复</button><span>全部聊天记录</span></div>' +
        '<span id="draftStatus" role="status">将读取当前会话全部可用记录</span>' +
        '<details id="draftContext" hidden><summary></summary><div id="draftLines"></div></details>' +
        '<div id="draftAgents" hidden><div class="draftRow">' +
        '<select id="draftAgent" aria-label="选择智能体"></select>' +
        '<button type="button" id="draftGenerate" disabled>用 AI 生成回复</button></div>' +
        '<small>点击即授权所选智能体读取全部预览记录一次，可能联网并产生费用。</small></div>' +
        '<div id="draftAlternative" hidden><p id="draftCandidate"></p>' +
        '<button type="button" id="draftUse">用此建议替换正文</button></div>' +
        '<button type="button" id="draftUndo" hidden>恢复上一版</button></section>') +
      field("回复内容", "answer", saved?.answer ?? "", 4000, 5, true) +
      (direct
        ? '<div class="note">发送后将直接提交给微信，含引用最多 4000 个 UTF-8 字节。</div>'
        : '<div class="note">当前会话未连接发送接口。可复制后在微信粘贴发送。</div>'),
    direct ? "发送" : "复制回复",
    async () => {
      const text = replyText();
      if (direct) {
        // A reload while the request is in flight must not enable a duplicate send.
        pending = true;
        if (assist) assist.hidden = true;
        remember();
        input.readOnly = true;
        if (includeQuote) includeQuote.disabled = true;
        try {
          await sendReply(s, text, ref, scope);
        } catch (error) {
          pending = !!error.unknown;
          if (assist) assist.hidden = pending;
          input.readOnly = pending;
          if (includeQuote) includeQuote.disabled = pending;
          remember();
          throw error;
        }
      } else await navigator.clipboard.writeText(text);
      if (input.isConnected) {
        storeOpenReply(null);
        $("#modal").close();
      }
      toast(direct ? "已提交微信，请在微信核对发送结果" : "回复已复制，尚未发送");
      return false;
    },
    direct ? btn("copyReply", "复制回复", "copy") : "",
  );
  // Dock over the lower part of the chat so the messages above stay readable.
  $("#modal").classList.add("replying");
  $("#editor .actions").insertAdjacentHTML("afterbegin",
    '<small class="submit-hint"><kbd>⌘</kbd> <kbd>↵</kbd> ' + (direct ? "发送" : "复制") + "</small>");
  $("#editor [type=submit]").setAttribute("aria-keyshortcuts", "Meta+Enter Control+Enter");
  const input = $("#editor textarea");
  const assist = $("#replyAssist");
  const includeQuote = $("#editor [name=includeQuote]");
  input.addEventListener("input", remember);
  includeQuote?.addEventListener("change", remember);
  $("#modal").addEventListener("close", () => storeOpenReply(null), { once: true });
  if (saved) {
    $("#failure").hidden = false;
    $("#failure").textContent = pending
      ? "已恢复上次未确认发送的回复，请先核对微信聊天记录，避免重复发送"
      : "已恢复此标签页的未发回复，请核对收件人和内容";
    if (direct && pending) {
      input.readOnly = true;
      if (includeQuote) includeQuote.disabled = true;
      $("#editor [type=submit]").disabled = true;
    }
  }
  $("#editor").dataset.quote = quote;
  if (!pending) replyAttachments(s);
  replySuggestions(input, { session, ref, replyScope: scope }, start, () => pending);
  input.focus();
  watchAvatars($("#editor"));
}
async function act(b) {
  const id = b.dataset.id,
    record = () =>
      (["ledger","projects"].includes(page) ? data.tasks : page === "reply" ? data.drafts : data.reports).find(
        (t) => t.id === +id,
      );
  const fromPalette = b.closest("#palette");
  if (fromPalette) fromPalette.close();
  switch (b.dataset.do) {
    case "deskAction": return deskAction(b);
    case "deskEvidence": return deskEvidence(record());
    case "sendDraft": {
      const draft = data.drafts.find((d) => d.id === +id);
      const s = find(draft?.session);
      if (!canUse(s, "send") || b.disabled) return;
      const answer = $("#editor textarea").value.trim();
      const save = $("#editor [type=submit]");
      b.disabled = save.disabled = true;
      try {
        await sendReply(s, answer, draft.source);
      } catch (error) {
        save.disabled = false;
        b.disabled = !!error.unknown;
        if (b.isConnected) {
          $("#failure").hidden = false;
          $("#failure").textContent = error.message;
        } else toast(error.message);
        return;
      }
      if (b.isConnected) $("#modal").close();
      try {
        await api("draft", { session: s.id, id: draft.id, answer, status: "已处理" });
        toast("已提交微信，草稿已标为已处理");
      } catch {
        toast("已提交微信，未能更新草稿状态，请勿重复发送");
      }
      return reload();
    }
    case "copyReply":
      await navigator.clipboard.writeText(replyText());
      b.textContent = "已复制";
      return;
    case "deleteNow":
      return deleteNow(b);
    case "deleteChat":
      return confirmDelete(b.dataset.session);
    case "cancelDelete":
      if (deleting && find(deleting)) await api("canceldelete", { session: deleting });
      deleting = "";
      updateDeletionBanner();
      return;
    case "compose":
      return composeReply(id ? messages.get(id) : null);
    case "suggest":
      return composeReply(null, null, true);
    case "commands":
      return palette();
    case "details":
      return toggleDetails();
    case "display":
      compact = !compact;
      localStorage.setItem("compactThreads", compact ? "1" : "0");
      return people();
    case "focusSearch":
      return focusSearch();
    case "clearSearch":
      return focusSearch(true);
    case "copyID":
      await navigator.clipboard.writeText(sid);
      return toast("会话 ID 已复制");
    case "readSummary":
      panel("会话总结").textContent = data.reports.find((t) => t.id === +id).content;
      break;
    case "jump":
      limit = 80;
      query = "";
      day = 0;
      chat();
      break;
    case "transcribe":
    case "copyVoice":
    case "media":
    case "document":
    case "items":
    case "sticker":
    case "coords":
    case "download":
    case "closeMedia":
      return cardAction(b);
    case "preview":
      return preview(b);
    case "nav":
      if(id==="projects")return openProjects();
      show(id);
      if (id === "chat") $("main").classList.remove("detail");
      break;
    case "person":
      if (fromPalette) {
        type = "全部";
        $("#filter").value = "";
      }
      openChat(id);
      if (fromPalette) $("#people .active")?.scrollIntoView({ block: "nearest" });
      break;
    case "back":
      if (narrow.matches && detailOpen) toggleDetails();
      $("main").classList.remove("detail");
      $("#people .active")?.focus({ preventScroll: true });
      break;
    case "showAll":
      type = "全部";
      $("#filter").value = "";
      people();
      $("#filter").focus();
      break;
    case "type":
      type = b.textContent;
      people();
      break;
    case "stage":
      stage = b.textContent;
      workspace();
      break;
    case "prefs":
      prefs(sid);
      break;
    case "add":
      task();
      break;
    case "from":
      task({}, messages.get(id));
      break;
    case "timeline": return timeline(record());
    case "client": return clientForm(sid);
    case "portrait": return openPortrait(id || sid);
    case "directory": return clientDirectory();
    case "extract": return extract();
    case "mergeChange": return mergeChange(record());
    case "daily": return daily();
    case "agenda": return showAgenda(page==="projects"?{session:tracking.session}:ledgerFilters);
    case "portfolio": return openProjects(ledgerFilters.session, ledgerFilters.project);
    case "sessionProjects": return openProjects(sid, client(sid).project);
    case "sessionPlan": return editPlan(null,sid);
    case "newPlan": return editPlan();
    case "resetLedger":
      Object.assign(ledgerFilters,emptyLedger);
      show("ledger");
      $("#workSearch").focus();
      return;
    case "locateTask": {
      const t=data.tasks.find(t=>t.id===+id);
      if(!t) return toast("事项已变化，请重新搜索");
      show("ledger");
      Object.assign(ledgerFilters,{session:t.session,project:t.project||null,category:"",late:false});
      filter=$("#workSearch").value="#"+t.id;
      records();
      return;
    }
    case "openProject":
      if(mediaView.open) mediaView.close();
      return openProjects(b.dataset.session,b.dataset.project);
    case "returnFromChat": return returnFromChat();
    case "projectChat": {
      const current=projectGroups().find(p=>p.key===tracking.key);
      if(!current || !find(current.session)) return toast("会话不可用");
      type="全部";
      $("#filter").value="";
      openChat(current.session);
      $("#people .active")?.scrollIntoView({block:"nearest"});
      return;
    }
    case "projectAction": return projectAction(b);
    case "edit":
      task(data.tasks.find((t) => t.id === +id));
      break;
    case "review":
      review(data.drafts.find((t) => t.id === +id));
      break;
    case "goto":
      type = "全部";
      $("#filter").value = "";
      openChat(record().session, record().source, record().project);
      $("#people .active")?.scrollIntoView({ block: "nearest" });
      break;
    case "digest": {
      const session = b.closest("#editor")?.elements.session.value || sid;
      if (!find(session)) return toast("请先选择会话");
      if (b.closest("#editor")) {
        if ($("#editor [type=submit]").disabled) return;
        $("#modal").close();
      }
      return openDigest(session);
    }
    case "summary":
      summary();
      break;
    case "search":
      query = $("#search").value.trim().slice(0, 128);
      day = +$("#period").value;
      limit = 80;
      loadChat();
      break;
    case "more":
      limit = limit === 80 ? 300 : limit === 300 ? 1000 : 5000;
      loadChat(true);
      break;
    case "close":
      $("#modal").close();
      break;
    case "copy":
      await navigator.clipboard.writeText(record().content);
      toast("总结已复制");
      break;
    case "copyField":
      await navigator.clipboard.writeText($("#editor textarea").value);
      b.textContent = "已复制";
      break;
  }
}
document.addEventListener("click", (e) => {
  const b = e.target.closest("button[data-do]");
  if (b && data) act(b).catch((e) => toast(e.message));
});
document.addEventListener("input", (e) => {
  if (e.target.id === "commandInput" && data) commandList();
  if (e.target.id === "workSearch") {
    filter = e.target.value;
    records();
  }
  if (e.target.id === "filter" && data) people();
});
document.addEventListener("change", (e) => {
  if (e.target.dataset.ledger) {
    ledgerFilters[e.target.dataset.ledger] = e.target.selectedOptions[0]?.hasAttribute("data-empty") ? null : e.target.value;
    records();
  }
  if (e.target.name === "overdue") {
    ledgerFilters.late = e.target.checked;
    records();
  }
  if (e.target.id === "period") $("[data-do=search]").click();
});
document.addEventListener("keydown", (e) => {
  if (e.target.id === "search" && e.key === "Enter" && !e.isComposing) $("[data-do=search]").click();
});
$("#editor").addEventListener("keydown", (e) => {
  if (e.key !== "Enter" || !(e.metaKey || e.ctrlKey) || e.repeat || e.isComposing) return;
  if (!$("#modal").classList.contains("replying") || e.target !== $("#editor").elements.answer) return;
  e.preventDefault();
  const submit = $("#editor [type=submit]");
  if (!submit.disabled) $("#editor").requestSubmit(submit);
});
$("#refresh").onclick = () => reload(true);
function sleepUntilRetry(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
function paused() {
  return $("#palette").open || $("#modal").open || viewer.open || mediaView.open;
}
async function live() {
  try {
    const response = await fetch("/expressions.json");
    if (response.ok) expressions = await response.json();
  } catch {
    /* Bracketed labels remain readable if the local bundle is unavailable. */
  }
  await reload();
  while (true) {
    if (paused() || updating) {
      await sleepUntilRetry(250);
      continue;
    }
    try {
      if (!data) {
        await sleepUntilRetry(2500);
        if (!data && localStorage.getItem("consoleKey")) await reload();
        continue;
      }
      const changed = await api("changes", { cursor: data.cursor });
      if (!paused() && (changed.changed || $("#status").classList.contains("error"))) await reload();
    } catch (e) {
      setMarkup($("#status"), "重新连接中");
      $("#status").className = "error";
      await sleepUntilRetry(1200);
      if (!paused() && data) await reload();
    }
  }
}
for (const dialog of [mediaView, viewer, $("#modal"), $("#palette")])
  dialog.addEventListener("close", () => {
    if (data && !paused()) reload();
  });
document.addEventListener("visibilitychange", () => {
  if (data && !paused()) reload();
});
window.addEventListener("focus", () => {
  if (data && !paused()) reload();
});
live();
