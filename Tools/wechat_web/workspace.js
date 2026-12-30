"use strict";
let compact = localStorage.getItem("compactThreads") === "1";
const narrow = matchMedia("(max-width: 1160px)");
const wide = matchMedia("(min-width: 1440px)");
function defaultDetails() {
  const saved = localStorage.getItem("detailOpen");
  return !narrow.matches && (saved === null ? wide.matches : saved === "1");
}
let detailOpen = defaultDetails();
let commandPosition = 0;
const quickButton = (action, title, symbol, other = "") =>
  btn(action, "", symbol, 'class="square" title="' + title + '" aria-label="' + title + '" ' + other);
function unreadBadge(n) {
  if (!n) return "";
  return (
    '<b class="unread" title="' +
    n +
    ' 条微信未读消息" aria-label="' +
    n +
    ' 条未读">' +
    (n > 99 ? "99+" : n) +
    "</b>"
  );
}
function drawNav() {
  const state = data.state;
  const counts = {
    chat: data.sessions.reduce((n, s) => n + (s.unread || 0), 0),
    ledger: data.tasks.filter(todo).length,
    projects: projectGroups().length,
    reply: data.drafts.filter((d) => d.status === "待审核").length,
    reports: data.reports.length,
    desk: state.deskAlerts || 0,
  };
  const caption =
    (counts.chat ? "(" + (counts.chat > 99 ? "99+" : counts.chat) + ") " : "") + "会话簿 · 微信会话管理";
  if (document.title !== caption) document.title = caption;
  const nav = $("nav"),
    current = nav.querySelector(":focus")?.dataset.id;
  setMarkup(nav, Object.entries(pages)
    .map(([id, label]) => {
      const count = counts[id];
      const indicator =
        id === "chat"
          ? unreadBadge(count)
          : count > 0 && ["ledger", "reply","desk"].includes(id)
            ? "<b>" + count + "</b>"
            : "";
      return btn(
        "nav",
        "<span>" + label + "</span>" + indicator,
        id,
        'aria-label="' +
          label +
          (id === "chat" && count ? "，" + count + " 条未读" : "") +
          '" data-tip="' +
          label +
          (id === "chat" ? " · 未读" : "") +
          " · " +
          count +
          '" data-id="' +
          id +
          '" ' +
          (id === page ? 'aria-current="page" class="active"' : ""),
      );
    })
    .join(""));
  if (current) nav.querySelector('[data-id="' + current + '"]')?.focus({ preventScroll: true });
  const status = $("#status");
  status.className = state.error || !state.pid ? "error" : "";
  status.title = state.warning || "最近扫描 " + short(state.checked);
  setMarkup(status, "<i></i><span>" + (state.error ? "异常" : state.pid ? "监听中" : "已停止") + "</span>");
  setMarkup($("#refresh"), icon("refresh"));
  setMarkup($("#commands"), icon("command"));
  setMarkup($("#closePalette"), icon("close", 16));
  setMarkup($("#magnifier"), icon("search", 16));
  setMarkup($("#commandIcon"), icon("search", 16));
}
function updateThread(row, fresh) {
  const person = row.querySelector(".person");
  const next = fresh.querySelector(".person");
  person.className = next.className;
  person.setAttribute("aria-pressed", next.getAttribute("aria-pressed"));
  // Keep the decoded avatar and the focused button even when the preview changes.
  const avatar = person.firstElementChild;
  if (!avatar.querySelector("img")) avatar.textContent = next.firstElementChild.textContent;
  person.lastElementChild.replaceWith(next.lastElementChild);
  const remove = row.querySelector("[data-do=deleteChat]");
  const replacement = fresh.querySelector("[data-do=deleteChat]");
  if (remove && !replacement) remove.remove();
  if (!remove && replacement) row.append(replacement);
}
// The row shows state as icons only. Each one keeps its wording for hover and screen readers.
const mark = (label, symbol, tone, count = "") =>
  '<span class="mark ' + tone + '" role="img" title="' + label + '" aria-label="' + label + '">' +
  icon(symbol, 14) + count + "</span>";
function pinMark(s) {
  if (s.nativePinned) return mark("微信置顶", "pin", "pin native");
  return s.prefs.pinned ? mark("本机置顶", "pin", "pin") : "";
}
function threadRow(s, pending) {
  const marks = (pending ? mark(pending + " 项待办", "task", "todo", pending) : "") +
    (s.prefs.enabled ? mark("自动拟稿已开启", "spark", "auto") : "") +
    unreadBadge(s.unread);
  const current = s.id === sid;
  return '<div class="threadRow">' +
    btn(
      "person",
      avatar(title(s), s.id) +
        '<span class="entry"><span class="identity"><b class="cut">' + esc(title(s)) + "</b>" +
        (group(s) ? mark("群聊", "users", "kind") : "") +
        '<span class="when">' + pinMark(s) + "<time>" + short(s.time) + "</time></span></span>" +
        '<span class="brief">' +
        (compact ? "" : '<span class="snippet cut">' +
          withFaces(s.preview || s.prefs.note || "暂无消息预览") + "</span>") +
        '<span class="marks">' + marks + "</span></span></span>",
      "",
      'data-id="' + esc(s.id) + '" class="person' + (current ? " active" : "") +
        '" aria-pressed="' + current + '"',
    ) +
    (canUse(s, "deletechat")
      ? ""
      : quickButton("deleteChat", "同步微信删除记录", "trash", 'data-session="' + esc(s.id) + '"')) +
    "</div>";
}
// One conversation is in the Tab order. Arrow keys move between the others.
function setThreadStop(row) {
  for (const button of document.querySelectorAll("#people .threadRow button"))
    button.tabIndex = button.parentElement === row ? 0 : -1;
}
function people() {
  const word = $("#filter").value.trim().toLowerCase();
  const pending = new Map();
  for (const t of data.tasks) if (todo(t)) pending.set(t.session, (pending.get(t.session) || 0) + 1);
  const list = data.sessions.filter(
    (s) =>
      (type === "全部" ||
        (type === "未读"
          ? s.unread > 0
          : type === "置顶"
            ? s.nativePinned || s.prefs.pinned
            : type === "拟稿"
              ? s.prefs.enabled
              : group(s) === (type === "群聊"))) &&
      [s.name, s.id, s.prefs.label, s.prefs.note].join(" ").toLowerCase().includes(word),
  );
  $("#list").classList.toggle("compact", compact);
  setMarkup($("#display"), icon(compact ? "roomy" : "dense", 15) + (compact ? "展开" : "紧凑"));
  $("#display").title = compact ? "显示最近消息预览" : "隐藏最近消息预览";
  $("#display").setAttribute("aria-pressed", String(compact));
  $("#count").textContent = list.length;
  setMarkup($("#types"), ["全部", "未读", "群聊", "私聊", "置顶", "拟稿"]
    .map((t) =>
      btn("type", t, "", 'aria-pressed="' + (t === type) + '" class="' + (t === type ? "active" : "") + '"'),
    )
    .join(""));
  const box = $("#people");
  const active = box.querySelector(":focus")?.dataset.id;
  const rows = list.map((s) => [s.id, threadRow(s, pending.get(s.id) || 0)]);
  if (!rows.length)
    rows.push([null, '<div class="empty"><p>没有匹配的会话</p>' +
      (word || type !== "全部" ? btn("showAll", "显示全部会话") : "") + "</div>"]);
  syncRows(box, rows, updateThread);
  if (active)
    Array.from(box.querySelectorAll(".person"))
      .find((b) => b.dataset.id === active)
      ?.focus({ preventScroll: true });
  setThreadStop((box.querySelector(":focus") || box.querySelector(".person.active") ||
    box.querySelector(".person"))?.parentElement);
  watchAvatars(box);
}
function chatToolbar() {
  function action(id, symbol, label, { short = label, hint = label, key, extra = "" } = {}) {
    const shortcut = key ? ' aria-keyshortcuts="' + key + '"' : "";
    const tip = hint + (key ? " · " + key : "");
    return btn(id, '<span>' + short + '</span>' + extra, symbol,
      'aria-label="' + label + '" data-hint="' + tip + '"' + shortcut);
  }
  return '<div class="bottom"><div class="toolbar" role="group" aria-label="会话操作">' +
    '<div class="toolGroup">' +
    action("compose", "reply", "回复", { hint: "撰写回复" }) +
    action("suggest", "spark", "生成回复", { hint: "根据聊天记录生成草稿" }) +
    '</div><div class="toolGroup">' +
    action("add", "task", "新增事项", { short: "事项", key: "N" }) +
    action("summary", "reports", "生成总结", { short: "总结", hint: "生成会话总结", key: "S" }) +
    action("prefs", "prefs", "回复设置", { short: "设置", key: "R", extra: '<i class="dot" hidden></i>' }) +
    action("details", "panel", "详情", { extra: '<b class="toolCount" hidden></b>' }) +
    "</div></div></div>";
}
function updateChatTools(s, count, expanded) {
  const settings = $(".toolbar [data-do=prefs]");
  if (!settings) return;
  const label = s.prefs.enabled ? "回复设置，自动拟稿已开启" : "回复设置";
  settings.querySelector(".dot").hidden = !s.prefs.enabled;
  settings.setAttribute("aria-label", label);
  settings.dataset.hint = label + " · R";
  const details = $(".toolbar [data-do=details]");
  const badge = details.querySelector(".toolCount");
  badge.hidden = !count;
  const value = count > 99 ? "99+" : String(count);
  if (badge.textContent !== value) badge.textContent = value;
  details.dataset.hint = (expanded ? "收起详情" : "查看详情") + (count ? " · " + count + " 个待办" : "");
  details.setAttribute("aria-label", details.dataset.hint);
}
function chat(readOnOpen = false) {
  const s = find(sid);
  if (!s) {
    $("#inspector").hidden = true;
    $("#chat").innerHTML = '<div class="empty">暂无会话</div>';
    return;
  }
  $("#chat").innerHTML =
    "<header>" +
    btn("back", "", "back", 'class="back square" aria-label="返回列表"') +
    avatar(title(s), s.id) +
    '<div class="grow"><h2 class="cut">' +
    esc(title(s)) +
    '</h2><small class="cut" title="' +
    esc(s.id) +
    '">' +
    (group(s) ? "群聊" : "私聊") +
    "<em>·</em>" +
    esc(s.id) +
    "</small></div>" +
    '<div class="headerActions">' +
    quickButton("portrait", "用户画像", "user") +
    quickButton("focusSearch", "搜索消息", "search", 'aria-expanded="' + !!(day || query) + '"') +
    quickButton("prefs", "会话设置", "prefs") +
    quickButton("details", "会话详情", "panel") +
    "</div></header>" +
    (chatOrigin?.session===sid && chatOrigin.account===data.state.replyScope ?
      btn("returnFromChat",'<span class="cut">返回'+pages[chatOrigin.page]+
        (chatOrigin.project?" · "+esc(chatOrigin.project):"")+'</span>',"back",'class="chat-origin"'):"")+
    '<div class="bar searchbar"' +
    (day || query ? "" : " hidden") +
    '><label class="find">' +
    icon("search", 16) +
    '<input id="search" type="search" placeholder="查找消息或发送者" aria-label="搜索消息" value="' +
    esc(query) +
    '"></label><select id="period" aria-label="时间范围">' +
    range(day) +
    "</select>" +
    btn("search", "搜索") +
    quickButton("clearSearch", "关闭搜索", "close") +
    "</div>" +
    '<div id="messages" class="scroll"><div class="empty">正在读取记录…</div></div>' +
    chatToolbar();
  watchAvatars($("#chat header"));
  renderInspector();
  loadChat(false, readOnOpen);
}
function renderInspector() {
  const s = find(sid),
    box = $("#inspector");
  box.hidden = !(page === "chat" && s && detailOpen);
  if (!s || page !== "chat") return;
  const tasks = data.tasks.filter((t) => t.session === sid && todo(t)).sort(compareTasks);
  for (const button of document.querySelectorAll("#chat [data-do=details]")) {
    button.setAttribute("aria-controls", "inspector");
    button.setAttribute("aria-expanded", String(!box.hidden));
  }
  updateChatTools(s, tasks.length, !box.hidden);
  if (box.hidden) return;
  const reports = data.reports.filter((t) => t.session === sid);
  const drafts = data.drafts.filter((d) => d.session === sid && d.status === "待审核");
  const section = (heading, items, action, symbol, placeholder, rows) =>
    '<div class="detailblock"><div class="between"><h3>' +
    heading +
    " <small>" +
    items.length +
    "</small></h3>" +
    quickButton(action, placeholder, symbol) +
    "</div>" +
    rows +
    "</div>";
  const item = (action, t, content, symbol) =>
    btn(
      action,
      '<span class="cut">' + esc(content) + "</span>",
      symbol,
      'class="detailitem" data-id="' + t.id + '"',
    );
  const includeRecords = box.dataset.session === sid && !!box.querySelector("[name=includeRecords]")?.checked;
  const scrollTop = box.dataset.session === sid ? box.querySelector(".scroll")?.scrollTop : 0;
  box.dataset.session = sid;
  const html =
    '<header class="between"><h2>会话详情</h2>' +
    quickButton("details", "关闭详情", "close") +
    '</header><div class="scroll">' +
    '<div class="detailblock"><div class="row">' +
    avatar(title(s), s.id) +
    '<div class="grow"><h3 class="cut">' +
    esc(title(s)) +
    '</h3><small class="cut">' +
    esc(s.id) +
    "</small></div>" +
    quickButton("copyID", "复制会话 ID", "copy") +
    "</div>" +
    '<div class="shortcuts">' + btn("client","客户档案","user") + btn("portrait","用户画像","spark") +
    btn("digest", "精华素材", "reports", 'title="聊天精华与素材" aria-label="聊天精华与素材"') + "</div>" +
    "<dl><dt>会话类型</dt><dd>" +
    (group(s) ? "群聊" : "私聊") +
    '</dd><dt>最近消息</dt><dd data-latest></dd><dt>自动拟稿</dt><dd>' +
    (s.prefs.enabled ? "已开启" : "已关闭") +
    "</dd><dt>置顶会话</dt><dd>" +
    (s.nativePinned ? "微信置顶" : s.prefs.pinned ? "本机置顶" : "未置顶") +
    "</dd></dl>" +
    '<div class="between"><h3>会话备注</h3>' +
    quickButton("prefs", "编辑备注", "edit") +
    "</div><p>" +
    esc(s.prefs.note || "暂无备注") +
    "</p></div>" +
    inspectorProjects(sid)+
    section(
      "待办事项",
      tasks,
      "add",
      "add",
      "新增事项",
      tasks.map(t=>btn("edit",'<span class="grow"><span class="cut">'+esc(t.title)+'</span>'+
        '<small class="cut '+(taskRisk(t)?"danger":"")+'">'+esc([t.project,taskAttention(t)||t.status].filter(Boolean).join(" · "))+
        '</small></span>',"ledger",'class="detailitem" data-id="'+t.id+'"')).join("") || "<p>暂无待办事项</p>",
    ) +
    section(
      "待审回复",
      drafts,
      "prefs",
      "prefs",
      "回复设置",
      drafts.map((t) => item("review", t, t.answer, "reply")).join("") || "<p>暂无待审核的草稿</p>",
    ) +
    section(
      "会话总结",
      reports,
      "summary",
      "add",
      "生成总结",
      reports
        .slice(0, 5)
        .map((t) => item("readSummary", t, stamp(t.created), "reports"))
        .join("") || "<p>暂无已保存的总结</p>",
    ) +
    '<div class="detailblock">' +
    (canUse(s, "deletechat")
      ? '<p class="deleteNote">立即删除本机微信中的聊天记录及会话簿设置、草稿和监听记录，无法恢复。</p>' +
        (Object.hasOwn(data.clients, sid) || data.plans.some(p=>p.session===sid) || data.tasks.some((t) => t.session === sid) || reports.length
          ? check("includeRecords", "同时删除客户档案、项目计划、事项台账、变更历史和已保存总结", includeRecords)
          : "") +
        btn("deleteNow", "彻底删除聊天", "trash", 'class="dangerLink" data-session="' + esc(s.id) + '"')
      : btn("deleteChat", "同步微信删除记录", "trash", 'class="dangerLink" data-session="' + esc(s.id) + '"')) +
    "</div></div>";
  const changed = setMarkup(box, html);
  const latest = box.querySelector("[data-latest]");
  const time = s.time ? stamp(s.time) : "暂无";
  if (latest.textContent !== time) latest.textContent = time;
  if (!changed) return;
  box.querySelector(".scroll").scrollTop = scrollTop || 0;
  watchAvatars(box);
}
for (const breakpoint of [narrow, wide])
  breakpoint.addEventListener("change", () => {
    detailOpen = defaultDetails();
    if (data) renderInspector();
  });
let detailsTrigger;
function toggleDetails() {
  detailOpen = !detailOpen;
  const fromInspector = $("#inspector").contains(document.activeElement);
  if (detailOpen) detailsTrigger = document.activeElement.closest("#chat [data-do=details]");
  if (!narrow.matches) localStorage.setItem("detailOpen", detailOpen ? "1" : "0");
  renderInspector();
  if (detailOpen && innerWidth <= 1160) $("#inspector button")?.focus();
  if (fromInspector && !detailOpen && detailsTrigger?.isConnected) detailsTrigger.focus({ preventScroll: true });
}
function focusSearch(reset = false) {
  const bar = $(".searchbar");
  if (!bar) return;
  bar.hidden = reset;
  $("#chat header [data-do=focusSearch]").setAttribute("aria-expanded", String(!reset));
  if (reset) {
    query = "";
    day = 0;
    limit = 80;
    $("#search").value = "";
    $("#period").value = "0";
    loadChat();
  } else $("#search").focus();
}
function commandList() {
  const terms = searchTerms($("#commandInput").value);
  const actions = [
    ...Object.entries(pages).map(([id, label]) => ["nav", id, label, id, ""]),
    ["directory", "", "客户档案", "users", ""],
    ["newPlan", "", "新建项目", "projects", ""],
    ["compose", "", "回复消息", "reply", ""],
    ["add", "", "新增事项", "add", "N"],
    ["summary", "", "生成总结", "spark", "S"],
    ["digest", "", "聊天精华与素材 · 导出对话", "reports", ""],
    ["prefs", "", "会话设置", "prefs", "R"],
  ];
  const items = actions
    .filter((a) => matchesTerms(terms,[a[2]]))
    .map(([act, id, label, symbol, key]) =>
      btn(
        act,
        "<span>" + label + "</span>" + (key ? "<kbd>" + key + "</kbd>" : ""),
        symbol,
        'data-id="' + id + '"',
      ),
    );
  const sessions = data.sessions
    .filter((s) => matchesTerms(terms,[s.id,s.name,s.prefs.label,s.prefs.note]))
    .slice(0, 12);
  const options = sessions.map((s) =>
    btn(
      "person",
      avatar(title(s), s.id) + '<span class="cut">' + esc(title(s)) + "</span>",
      "",
      'data-id="' + esc(s.id) + '"',
    ),
  );
  const box = $("#commandItems");
  const projects = terms.length ? projectGroups().filter(p=>matchesTerms(terms,
    [p.project||"未分配项目",customer(p.session),p.plan?.lead,p.plan?.phase])).slice(0,6)
    .map(p=>projectLink(p,customer(p.session)+" · "+p.session)) : [];
  const tasks = terms.length ? data.tasks.filter(t=>matchesTerms(terms,
    [customer(t.session),t.project,...taskFields(t)],t.id)).sort(compareTasks).slice(0,8)
    .map(t=>btn("locateTask",'<span class="grow"><b class="cut">#'+t.id+" "+esc(t.title)+
      '</b><small class="cut">'+esc([customer(t.session),t.project||"未分配项目",t.status].join(" · "))+
      '</small></span>',"task",'class="detailitem" data-id="'+t.id+'"')) : [];
  box.innerHTML =
    (items.length ? "<small>操作</small>" + items.join("") : "") +
      (options.length ? "<small>会话</small>" + options.join("") : "") +
      (projects.length ? "<small>项目</small>" + projects.join("") : "") +
      (tasks.length ? "<small>事项</small>" + tasks.join("") : "") ||
    '<div class="empty">没有匹配项</div>';
  commandPosition = 0;
  box.querySelector("button")?.classList.add("active");
  box.scrollTop = 0;
  watchAvatars(box);
}
document.querySelector("#people").addEventListener("focusin", (e) => {
  const row = e.target.closest(".threadRow");
  if (row) setThreadStop(row);
});
document.querySelector("#people").addEventListener("keydown", (e) => {
  const row = e.target.closest(".threadRow");
  if (!row || e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
  const target = {
    ArrowUp: row.previousElementSibling,
    ArrowDown: row.nextElementSibling,
    Home: row.parentElement.firstElementChild,
    End: row.parentElement.lastElementChild,
  }[e.key];
  if (target === undefined) return;
  e.preventDefault();
  if (target) target.querySelector(".person").focus();
  else if (e.key === "ArrowUp") $("#filter").focus();
});
document.querySelector("#filter").addEventListener("keydown", (e) => {
  if (e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
  const rows = document.querySelectorAll("#people .person");
  if (e.key === "ArrowDown" && rows.length) {
    e.preventDefault();
    rows[0].focus();
  } else if (e.key === "Enter" && rows.length === 1) rows[0].click();
});
document.querySelector("#closePalette").onclick = () => $("#palette").close();
function palette() {
  $("#commandInput").value = "";
  $("#palette").showModal();
  commandList();
  $("#commandInput").focus();
}
document.addEventListener("keydown", (e) => {
  if (!data || e.isComposing) return;
  const key = e.key.toLowerCase();
  if ($("#palette").open) {
    const commands = document.querySelectorAll("#commandItems button");
    if (!commands.length || e.target !== $("#commandInput")) return;
    if (key === "enter") {
      e.preventDefault();
      commands[commandPosition].click();
    }
    if (key === "arrowup" || key === "arrowdown") {
      e.preventDefault();
      commands[commandPosition].classList.remove("active");
      commandPosition = (commandPosition + (key === "arrowup" ? -1 : 1) + commands.length) % commands.length;
      commands[commandPosition].classList.add("active");
      commands[commandPosition].scrollIntoView({ block: "nearest" });
    }
    return;
  }
  if (document.querySelector("dialog[open]")) return;
  const tool = e.target.closest(".toolbar button");
  if (key === "escape" && page === "chat") {
    if (detailOpen && narrow.matches) return toggleDetails();
    if ($(".searchbar:not([hidden])")) return focusSearch(true);
    const hinted = $(".toolbar button:focus-visible") || $(".toolbar button:hover");
    if (hinted && !hinted.classList.contains("hintDismissed")) {
      hinted.classList.add("hintDismissed");
      const reset = () => hinted.classList.remove("hintDismissed");
      hinted.addEventListener(hinted.matches(":focus-visible") ? "blur" : "pointerleave", reset, { once: true });
    }
    return;
  }
  if (tool && !e.metaKey && !e.ctrlKey && !e.altKey &&
      ["arrowleft", "arrowright", "home", "end"].includes(key)) {
    e.preventDefault();
    const buttons = Array.from(document.querySelectorAll(".toolbar button"));
    const next = buttons.indexOf(tool) + (key === "arrowright" ? 1 : -1);
    const index = key === "home" ? 0 : key === "end" ? buttons.length - 1 : (next + buttons.length) % buttons.length;
    buttons[index].focus();
    return;
  }
  if ((e.metaKey || e.ctrlKey) && key === "k") {
    e.preventDefault();
    palette();
    return;
  }
  if (
    e.metaKey ||
    e.ctrlKey ||
    e.altKey ||
    e.target.closest("input,select,textarea,[contenteditable]") ||
    page !== "chat"
  )
    return;
  if (key === "/") {
    e.preventDefault();
    if (narrow.matches && detailOpen) toggleDetails();
    $("main").classList.remove("detail");
    $("#filter").focus();
  } else if (key === "n") task();
  else if (key === "s") summary();
  else if (key === "r") prefs(sid);
});
