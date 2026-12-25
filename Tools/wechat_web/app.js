"use strict";
const $ = (s) => document.querySelector(s);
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
  chat: "M20 14a4 4 0 0 1-4 4H9l-6 4V7a4 4 0 0 1 4-4h9a4 4 0 0 1 4 4z M8 9h7M8 13h4",
  ledger: "M5 3h14v18H5zM9 3v18m3-12h4m-4 4h4",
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
const pages = { chat: "会话管理", ledger: "事项台账", reply: "回复审核", reports: "会话总结" };
let data,
  sid = "",
  page = "chat",
  type = "全部",
  day = 0,
  query = "",
  limit = 80,
  messages = [],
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
const find = (id) => data.sessions.find((s) => s.id === id);
const title = (s) => s?.prefs.label || s?.name || "未选择会话";
const group = (s) => s.id.endsWith("@chatroom");
const todo = (t) => ["待处理", "进行中"].includes(t.status);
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
async function api(action, params = {}) {
  const r = await fetch("/api/" + action, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: "Bearer " + (launchKey || localStorage.getItem("consoleKey")),
    },
    body: JSON.stringify(params),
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
    return { blob: await r.blob(), thumbnail: r.headers.get("X-Thumbnail") === "1" };
  const result = await r.json();
  if (r.status === 403) {
    launchKey = null;
    sessionStorage.removeItem("key");
    $("#chat").textContent = "请按 ⌘ + 空格，搜索「会话簿」并回车，打开已授权的管理台。";
    $("#list").hidden = $("#work").hidden = true;
    $("#chat").hidden = false;
    $("main").classList.add("detail");
    data = null;
    throw Error("请按 ⌘ + 空格，搜索「会话簿」并回车，打开已授权的管理台。");
  }
  if (!r.ok || result.error) throw Error(result.error);
  if (launchKey) {
    localStorage.setItem("consoleKey", launchKey);
    sessionStorage.removeItem("key");
    launchKey = null;
  }
  return result;
}
function drawNav() {
  const state = data.state;
  const counts = {
    chat: data.sessions.length,
    ledger: data.tasks.filter(todo).length,
    reply: data.drafts.filter((d) => d.status === "待审核").length,
    reports: data.reports.length,
  };
  $("nav").innerHTML = Object.entries(pages)
    .map(([id, label]) =>
      btn(
        "nav",
        label + "<b>" + counts[id] + "</b>",
        id,
        'data-id="' + id + '" class="' + (page === id ? "active" : "") + '"',
      ),
    )
    .join("");
  $("#status").className = state.error || !state.pid ? "error" : "";
  $("#status").innerHTML =
    (state.error ? "监听异常" : state.pid ? "监听中" : "监听已停止") +
    "<small>" +
    esc(state.warning || "最近扫描 " + short(state.checked)) +
    "</small>";
  $("#refresh").innerHTML = icon("refresh", 16) + "刷新会话";
}
function people() {
  const word = $("#filter").value.trim().toLowerCase();
  const list = data.sessions.filter(
    (s) =>
      (type === "全部" ||
        (type === "置顶"
          ? s.prefs.pinned
          : type === "拟稿"
            ? s.prefs.enabled
            : group(s) === (type === "群聊"))) &&
      [s.name, s.id, s.prefs.label, s.prefs.note].join(" ").toLowerCase().includes(word),
  );
  $("#count").textContent = list.length;
  $("#types").innerHTML = ["全部", "群聊", "私聊", "置顶", "拟稿"]
    .map((t) => btn("type", t, "", 'class="' + (t === type ? "active" : "") + '"'))
    .join("");
  $("#people").innerHTML =
    list
      .map((s) => {
        const n = data.tasks.filter((t) => t.session === s.id && todo(t)).length;
        return btn(
          "person",
          avatar(title(s), s.id) +
            '<span class="grow"><span class="between"><b class="cut">' +
            esc(title(s)) +
            "</b><time>" +
            short(s.time) +
            '</time></span><small class="cut">' +
            [
              s.prefs.pinned ? "置顶" : "",
              group(s) ? "群聊" : "私聊",
              s.prefs.enabled ? "自动拟稿" : "",
              n ? n + " 项待办" : "",
              esc(s.prefs.note || ""),
            ]
              .filter(Boolean)
              .join(" · ") +
            "</small></span>",
          "",
          'data-id="' + esc(s.id) + '" class="person ' + (s.id === sid ? "active" : "") + '"',
        );
      })
      .join("") || '<div class="empty">没有匹配的会话</div>';
  watchAvatars($("#people"));
}
function chat() {
  const s = find(sid);
  if (!s) {
    $("#chat").innerHTML = '<div class="empty">暂无会话</div>';
    return;
  }
  const n = data.tasks.filter((t) => t.session === s.id && todo(t)).length;
  $("#chat").innerHTML =
    "<header>" +
    btn("back", "", "back", 'class="back" aria-label="返回列表"') +
    avatar(title(s), s.id) +
    '<div class="grow"><h2 class="cut">' +
    esc(title(s)) +
    '</h2><small class="cut" title="' +
    esc(s.id) +
    '">' +
    esc(s.id) +
    "</small></div>" +
    btn("summary", "<span>生成总结</span>", "reports", 'aria-label="生成总结"') +
    btn("prefs", "<span>会话设置</span>", "prefs", 'aria-label="会话设置"') +
    "</header>" +
    '<div class="bar"><input id="search" type="search" placeholder="查找消息或发送者" aria-label="搜索消息" value="' +
    esc(query) +
    '"><select id="period" aria-label="时间范围">' +
    range(day) +
    "</select>" +
    btn("search", "搜索") +
    "</div>" +
    '<div id="messages" class="scroll"><div class="empty">正在读取记录…</div></div>' +
    '<div class="between bottom"><span class="cut">' +
    (s.prefs.enabled ? "<strong>自动拟稿已开启</strong>" : "自动拟稿已关闭") +
    " · " +
    n +
    " 项待办</span>" +
    btn("add", "新增事项", "add", 'class="main"') +
    "</div>";
  watchAvatars($("#chat header"));
  loadChat();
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
  button.disabled = true;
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
    button.dataset.do = "preview";
    button.title = "查看大图";
  } catch (e) {
    button.textContent = (e.name === "EncodingError" ? "浏览器不支持该图片" : e.message) + " · 点击重试";
    button.dataset.do = "retry";
    button.title = "重新读取图片";
  } finally {
    button.disabled = false;
  }
}
function observeImages(box) {
  imageObserver?.disconnect();
  const session = sid;
  imageObserver = new IntersectionObserver(
    (entries) => {
      for (const entry of entries)
        if (entry.isIntersecting && entry.target.isConnected) {
          imageObserver.unobserve(entry.target);
          if (entry.target.classList.contains("photo")) thumbnail(entry.target, session);
          else cover(entry.target, session);
        }
    },
    { root: box, rootMargin: "240px 0px" },
  );
  for (const el of box.querySelectorAll(".photo,.cover,.sticker")) imageObserver.observe(el);
}
const viewer = $("#viewer");
viewer.addEventListener("close", () => {
  pendingPreview++;
  if (previewUrl) URL.revokeObjectURL(previewUrl);
  previewUrl = null;
  viewer.replaceChildren();
});
viewer.addEventListener("click", (e) => {
  if (e.target.tagName === "IMG") e.target.classList.toggle("zoom");
  else viewer.close();
});
async function preview(button) {
  const revision = ++pendingPreview;
  const label = document.createElement("span");
  label.textContent = "正在读取大图…";
  const img = button.querySelector("img").cloneNode();
  viewer.replaceChildren(img, label);
  viewer.showModal();
  try {
    const result = await api("image", { session: sid, ref: button.dataset.ref, thumbnail: false });
    if (!viewer.open || pendingPreview !== revision) return;
    previewUrl = URL.createObjectURL(result.blob);
    const full = new Image();
    full.src = previewUrl;
    full.alt = "微信图片";
    await full.decode();
    if (!viewer.open || pendingPreview !== revision) return;
    img.replaceWith(full);
    label.textContent =
      (result.thumbnail ? "仅有缩略图" : "本地图片") +
      " · " +
      full.naturalWidth +
      " × " +
      full.naturalHeight +
      " · 点图缩放，点击空白关闭";
  } catch (e) {
    label.textContent = "大图不可用，当前为缩略图 · 点击空白关闭";
  }
}
async function loadChat(keep = false) {
  const requestedSeq = find(sid)?.seq;
  const v = ++version,
    box = $("#messages");
  if (!box) return;
  try {
    const result = await api("messages", { session: sid, query, days: day, limit });
    if (v !== version || page !== "chat") return;
    const prev = box.scrollHeight - box.scrollTop,
      bottom = prev - box.clientHeight < 80;
    messages = result.rows;
    let date = "";
    box.innerHTML =
      (result.more
        ? limit < 5000
          ? btn("more", "加载更早的消息", "", 'class="center"')
          : '<small class="center">已显示最近 5000 条匹配记录，请缩小查询范围</small>'
        : "") +
      (messages
        .map((m, i) => {
          const d = stamp(m.time).slice(0, 10);
          let h = d !== date ? '<div class="date">' + (d === today() ? "今天" : d) + "</div>" : "";
          date = d;
          return (
            h +
            '<article class="line ' +
            (m.mine ? "mine " : "") +
            (focusRef === m.ref ? "hit" : "") +
            '">' +
            avatar(m.who, m.sender) +
            '<div class="body"><div class="who" title="' +
            esc(m.sender) +
            '">' +
            esc(m.who) +
            "<time>" +
            stamp(m.time).slice(11) +
            "</time></div>" +
            renderMessage(m, i) +
            "</div>" +
            btn(
              "from",
              "",
              "add",
              'data-id="' + i + '" class="plus" title="记入台账" aria-label="记入台账"',
            ) +
            "</article>"
          );
        })
        .join("") || '<div class="empty">没有匹配的聊天记录</div>');
    observeImages(box);
    watchAvatars(box);
    const hit = $(".hit");
    if (focusRef) {
      if (hit) hit.scrollIntoView({ block: "center" });
      else toast("最近 5000 条记录中找不到原消息");
      focusRef = "";
    } else box.scrollTop = keep && (!bottom || limit > 80) ? box.scrollHeight - prev : box.scrollHeight;
    marked = requestedSeq;
  } catch (e) {
    box.textContent = e.message;
  }
}
function workspace() {
  const isLedger = page === "ledger",
    isReport = page === "reports";
  const stages = isLedger
    ? ["全部", "待处理", "进行中", "已完成", "已归档"]
    : ["全部", "待审核", "已处理", "已忽略"];
  if (!stage) stage = page === "reply" ? "待审核" : "全部";
  $("#work").innerHTML =
    '<header class="between"><h1>' +
    pages[page] +
    "</h1>" +
    (isLedger
      ? btn("add", "新增事项", "add", 'class="main"')
      : isReport
        ? btn("summary", "生成总结", "add", 'class="main"')
        : btn("prefs", "回复设置", "prefs")) +
    '</header><div class="bar"><input type="search" id="workSearch" aria-label="搜索记录" placeholder="搜索会话及内容" value="' +
    esc(filter) +
    '">' +
    (isReport
      ? ""
      : '<div class="tabs">' +
        stages.map((s) => btn("stage", s, "", 'class="' + (stage === s ? "active" : "") + '"')).join("") +
        "</div>") +
    '</div><div class="scroll" id="records"></div>';
  records();
}
function records() {
  const items = page === "ledger" ? data.tasks : page === "reply" ? data.drafts : data.reports;
  const body = items.filter(
    (t) =>
      (!t.status || stage === "全部" || t.status === stage) &&
      [title(find(t.session)), t.session, t.category, t.title, t.detail, t.content, t.answer, t.sender]
        .join(" ")
        .toLowerCase()
        .includes(filter.toLowerCase()),
  );
  $("#records").innerHTML =
    body
      .map((t) => {
        const attr = 'data-id="' + t.id + '"';
        const late = t.due && t.due < today() && todo(t);
        return (
          '<article class="record"><div class="grow"><div class="row">' +
          (t.status ? '<span class="badge">' + esc(t.status) + "</span>" : "") +
          '<b class="cut">' +
          esc(title(find(t.session))) +
          "</b><small>" +
          stamp(t.updated || t.created) +
          "</small></div>" +
          (t.title ? "<h3>" + esc(t.category) + " · " + esc(t.title) + "</h3>" : "") +
          "<p>" +
          esc(t.content || t.detail || t.answer || "") +
          "</p>" +
          (t.due
            ? '<span class="badge ' +
              (late ? "late" : "") +
              '">' +
              (late ? "已逾期 · " : "截止 ") +
              esc(t.due) +
              "</span>"
            : "") +
          (t.sender ? "<small>发送者 " + esc(t.sender) + "</small>" : "") +
          '</div><div class="actions">' +
          btn("goto", t.source ? "查看原消息" : "打开会话", "", attr) +
          (page === "ledger"
            ? btn("edit", "编辑", "", attr)
            : page === "reply"
              ? btn("review", "审核", "", attr)
              : btn("copy", "复制", "copy", attr)) +
          "</div></article>"
        );
      })
      .join("") ||
    '<div class="empty">' +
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
      "</div>";
}
function show(next) {
  page = next;
  stage = "";
  filter = "";
  drawNav();
  $("#work").hidden = page === "chat";
  $("#chat").hidden = $("#list").hidden = page !== "chat";
  if (page === "chat") {
    people();
    chat();
  } else workspace();
}
function openChat(id, ref = "") {
  if (sid !== id) clearImages();
  sid = id;
  query = "";
  day = 0;
  limit = ref ? 5000 : 80;
  focusRef = ref;
  marked = 0;
  $("main").classList.add("detail");
  show("chat");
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
    if (!sid) sid = data.sessions[0]?.id || "";
    if (!before) {
      show("chat");
      return;
    }
    drawNav();
    if (page === "chat") {
      people();
      if (force) chat();
      else if (find(sid)?.seq !== marked) {
        const box = $("#messages");
        if (
          box &&
          (query || box.scrollHeight - box.scrollTop - box.clientHeight > 90 || limit > 80 || focusRef)
        ) {
          if (!$("#jump"))
            $(".bottom")?.insertAdjacentHTML("afterbegin", btn("jump", "查看新消息", "", "id=jump"));
        } else if (box) await loadChat(true);
      }
    } else records();
  } catch (e) {
    $("#status").textContent = "连接失败";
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
  f.onsubmit = async (e) => {
    e.preventDefault();
    const b = f.querySelector("[type=submit]");
    b.disabled = true;
    try {
      const result = await callback(Object.fromEntries(new FormData(f)));
      if (result !== false) {
        d.close();
        await reload(true);
        toast("已保存");
      }
    } catch (err) {
      $("#failure").hidden = false;
      $("#failure").textContent = err.message;
    } finally {
      b.disabled = false;
    }
  };
  if (!d.open) d.showModal();
}
function prefs(id) {
  const p = find(id).prefs;
  modal(
    "会话设置",
    sessionSelect(id, page === "chat") +
      field("本机备注名", "label", p.label, 50) +
      field("会话备注", "note", p.note, 1000, 2) +
      check("pinned", "置顶会话", p.pinned) +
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
function task(t = {}, message) {
  const id = t.session || sid;
  modal(
    t.id ? "编辑事项" : "新增事项",
    sessionSelect(id, !!t.id || !!message) +
      field("事项标题", "title", t.title || message?.text.slice(0, 90), 120, 0, true) +
      '<div class="row"><label>类别<select name="category">' +
      options(["跟进", "需求", "故障", "回访", "其他"], t.category) +
      '</select></label><label>状态<select name="status">' +
      options(["待处理", "进行中", "已完成", "已归档"], t.status) +
      "</select></label></div>" +
      '<label>截止日期<input type="date" name="due" value="' +
      esc(t.due) +
      '"></label>' +
      field(
        "跟进记录",
        "detail",
        t.detail || (message ? stamp(message.time) + " " + message.who + "\n" + message.text : ""),
        4000,
        5,
      ),
    "保存事项",
    (v) => api("task", { ...v, session: v.session || id, id: t.id, source: message?.ref || "" }),
  );
}
function review(t) {
  modal(
    "审核回复",
    sessionSelect(t.session, true) +
      '<div class="note">编辑后复制到微信，由你确认发送。修改状态只更新本机记录。</div>' +
      field("回复内容", "answer", t.answer, 1000, 5, true) +
      '<label>审核状态<select name="status">' +
      options(["待审核", "已处理", "已忽略"], t.status) +
      "</select></label>",
    "保存状态",
    (v) => api("draft", { ...v, id: t.id, session: t.session }),
    btn("copyField", "复制回复", "copy"),
  );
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
      const text = rows.filter((r) => [1, 49].includes(r.kind) && r.text.trim().length >= 3);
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
  );
}
async function act(b) {
  const id = b.dataset.id,
    record = () =>
      (page === "ledger" ? data.tasks : page === "reply" ? data.drafts : data.reports).find(
        (t) => t.id === +id,
      );
  switch (b.dataset.do) {
    case "jump":
      limit = 80;
      query = "";
      day = 0;
      chat();
      break;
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
    case "retry":
      return thumbnail(b, sid);
    case "nav":
      show(id);
      if (id === "chat") $("main").classList.remove("detail");
      break;
    case "person":
      openChat(id);
      break;
    case "back":
      $("main").classList.remove("detail");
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
      task({}, messages[+id]);
      break;
    case "edit":
      task(record());
      break;
    case "review":
      review(record());
      break;
    case "goto":
      openChat(record().session, record().source);
      break;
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
  if (e.target.id === "workSearch") {
    filter = e.target.value;
    records();
  }
  if (e.target.id === "filter" && data) people();
});
document.addEventListener("change", (e) => {
  if (e.target.id === "period") $("[data-do=search]").click();
});
document.addEventListener("keydown", (e) => {
  if (e.target.id === "search" && e.key === "Enter" && !e.isComposing) $("[data-do=search]").click();
});
$("#refresh").onclick = () => reload(true);
function sleepUntilRetry(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
function paused() {
  return document.hidden || $("#modal").open || viewer.open || mediaView.open;
}
async function live() {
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
      $("#status").textContent = "重新连接中";
      $("#status").className = "error";
      await sleepUntilRetry(1200);
      if (!paused() && data) await reload();
    }
  }
}
for (const dialog of [mediaView, viewer, $("#modal")])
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
