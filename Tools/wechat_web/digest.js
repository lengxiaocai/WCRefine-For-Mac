"use strict";

// Build a public, text-only representation once. Never serialize the API response into an export.
function digestEntries(rows) {
  const names = new Map();
  const speakers = new Map();
  const entries = rows.map((m, index) => {
    const c = m.card || {};
    const system = [51, 10000, 10002].includes(m.kind) || ["拍一拍", "应用通知"].includes(c.label);
    const sender = system ? "" : m.sender;
    if (sender && !speakers.has(sender)) {
      const n = (names.get(m.who) || 0) + 1;
      names.set(m.who, n);
      speakers.set(sender, { name: m.who, n });
    }
    const own = (m.kind === 1 ? m.text : m.kind === 34 ? c.detail : c.title) || "";
    const link = c.url && safeLink(c.url);
    const category = system ? "" : m.kind === 3 ? "图片"
      : c.action === "file" ? "文件"
      : [43, 62].includes(m.kind) || ["视频号", "视频分享"].includes(c.label) ? "视频"
      : m.kind === 34 ? "语音"
      : link || c.label === "链接" ||
        own.match(/https?:\/\/[^\s<>"'，。！？、；（）]+/gi)?.some(safeLink) ? "链接" : "";
    const quote = c.quote?.text ? "↳ 引用 " + c.quote.who + " · " + c.quote.text : "";
    const body = m.kind === 3 ? "[图片]" : !m.card ? m.text :
      ["[" + c.label + "]", c.title, c.detail, c.source, duration(c.duration), bytesLabel(c.size),
        c.coordinates, link && c.url].filter(Boolean).join(" ");
    const forwarded = (c.items || []).map(i => [i.time, i.who, i.text].filter(Boolean).join(" · ")).join("\n");
    const text = [body, forwarded].filter(Boolean).join("\n");
    const at = moment(m.time);
    // Quoted or forwarded words must not increase the current speaker's score.
    const words = own.replace(/\s+/g, "");
    const readable = m.kind === 1 || m.kind === 34 || c.label === "引用";
    const score = (category === "文件" || category === "链接" ? 4 : 0) +
      (readable && words.length >= 8 ? Math.min(5, Math.ceil(words.length / 30)) +
        Number(/建议|方案|步骤|方法|计划|解决|结论|确定|完成/.test(own)) + Number(!!quote) : 0);
    return { index, ref: m.ref, sender, who: system ? "系统" : m.who, category, text, quote,
      timestamp: m.time, kind: m.kind,
      date: at.slice(0, 10), time: at.slice(11), score, key: normalizeSearch(own || body) + (c.url || "") };
  });
  for (const person of speakers.values()) {
    if (names.get(person.name) > 1) person.name += " (" + person.n + ")";
  }
  for (const e of entries) if (e.sender) e.who = speakers.get(e.sender).name;
  return { entries, speakers };
}

// Keep each original message and timestamp. Proximity alone does not establish a caption.
function digestPhotoGroups(entries) {
  const groups = [];
  let group = [];
  for (const e of entries) {
    if (!e.sender || ![1, 3].includes(e.kind)) {
      group = [];
      continue;
    }
    if (!group.length || group[0].sender !== e.sender || group[0].date !== e.date ||
        e.timestamp - group[0].timestamp > 120) {
      group = [];
      groups.push(group);
    }
    group.push(e);
  }
  return groups.filter(g => g.some(e => e.kind === 1) && g.some(e => e.kind === 3));
}

function digestHighlights(entries) {
  const groups = new Map();
  for (const e of entries) {
    if (!e.sender || !e.score) continue;
    if (!groups.has(e.sender)) groups.set(e.sender, new Map());
    groups.get(e.sender).set(e.key, e);
  }
  const ranked = Array.from(groups.values(), group => {
    const picks = [...group.values()].sort((a, b) => b.score - a.score || b.index - a.index).slice(0, 3);
    return { score: picks.reduce((sum, e) => sum + e.score, 0), picks: picks.sort((a, b) => a.index - b.index) };
  });
  return ranked.sort((a, b) => b.score - a.score).flatMap(g => g.picks);
}

async function digestImage(scope, ref, remaining) {
  const result = await api("image", { ...scope, ref, thumbnail: false });
  if (!/^image\/(png|jpeg|gif|webp|bmp)$/i.test(result.blob.type)) throw Error("不支持此图片格式");
  if (result.blob.size > remaining) throw Error("超出图片大小限制");
  return { blob: result.blob, label: result.thumbnail ? "缩略图" : "本机图片" };
}

// Only the standalone export permits data URLs. The console allows local blob URLs.
function embeddedImage(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result);
    reader.onerror = () => reject(Error("读取图片失败"));
    reader.readAsDataURL(blob);
  });
}

function digestText(heading, info, rows) {
  return [heading, info, ...rows.map((e, i) =>
    [e.batch !== rows[i - 1]?.batch ? "图文组 " + (e.batch + 1) : "",
      e.date + " " + e.time + " · " + e.who, e.text, e.quote].filter(Boolean).join("\n")
  )].join("\n\n");
}

async function exportDigest(scope, heading, info, rows, include, progress, active) {
  // Standalone HTML has no scripts, external resources, active links or message-derived markup.
  const parts = [`<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(heading)}</title><style>
body{margin:32px auto;max-width:720px;padding:0 16px;font:16px/1.6 system-ui;color:#222;overflow-wrap:anywhere}
h1{font-size:22px}h2{font-size:17px}article{padding:14px 0;border-top:1px solid #ddd}
p,blockquote{white-space:pre-wrap;margin:6px 0}small,blockquote{color:#555}
blockquote{border-left:3px solid #ddd;padding-left:10px}img{display:block;max-width:100%;max-height:640px}
</style><h1>${esc(heading)}</h1><p>${esc(info)}</p>`];
  let section = "", count = 0, remaining = 24 * 1024 * 1024, missing = 0;
  for (const e of rows) {
    if (!active()) return;
    const label = e.batch === undefined ? e.date : e.date + " · 图文组 " + (e.batch + 1);
    if (label !== section) {
      section = label;
      parts.push("<h2>" + esc(section) + "</h2>");
    }
    parts.push("<article><b>" + esc(e.who) + "</b> <small>" + esc(e.time) + "</small><p>" + esc(e.text) + "</p>");
    if (e.quote) parts.push("<blockquote>" + esc(e.quote) + "</blockquote>");
    if (include && e.category === "图片") {
      try {
        if (++count > 50 || !remaining) throw Error("超过导出上限");
        progress("正在读取第 " + count + " 张本机图片…");
        const image = await digestImage(scope, e.ref, remaining);
        const url = await embeddedImage(image.blob);
        remaining -= image.blob.size;
        parts.push('<img alt="' + image.label + '" src="' + url + '"><small>' + image.label + "</small>");
      } catch (err) {
        missing++;
        parts.push("<small>未嵌入 · " + esc(err.message) + "</small>");
      }
    }
    parts.push("</article>");
  }
  if (!active()) return;
  parts.push("</html>");
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob(parts, { type: "text/html;charset=utf-8" }));
  link.download = "会话整理-" + today() + ".html";
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  progress("已生成 " + rows.length + " 条记录" + (missing ? "，" + missing + " 张图片未嵌入" : ""));
}

function openDigest(session) {
  const name = title(find(session));
  const scope = { session, replyScope: data.state.replyScope };
  const box = panel("聊天整理 · " + name);
  box.classList.add("digest");
  box.innerHTML =
    '<div class="digest-range"><div class="tabs" role="group" aria-label="整理方式">' +
    ["发言精华", "素材", "时间线"].map((label, i) =>
      '<button type="button" data-view="' + i + '">' + label + '</button>').join("") +
    '</div><div class="row"><select aria-label="统计天数" class="span">' +
    '<option value="1">当天</option><option value="7" selected>近 7 天</option><option value="30">近 30 天</option></select>' +
    '<label>截至 <input type="date" min="1970-01-01" max="' + today() + '" value="' + today() + '"></label></div></div>' +
    '<div class="digest-filters"><label class="find">' + icon("search", 16) +
    '<input type="search" placeholder="搜索正文、引用或链接" maxlength="128" aria-label="搜索整理结果"></label>' +
    '<select class="speaker" aria-label="发言人"></select>' +
    '<select class="category" aria-label="素材类型" hidden>' + options(["全部素材","图文","图片","链接","文件","视频","语音"]) +
    '</select></div><small class="digest-info" role="status"></small>' +
    '<div class="digest-list" tabindex="0" aria-label="整理结果"></div>' +
    '<div class="digest-actions"><label><input type="checkbox"> 导出时嵌入本机图片</label>' +
    '<div class="row"><button class="copy">' + icon("copy", 15) + '复制文本</button>' +
    '<button class="main">导出网页</button></div></div>' +
    '<small class="digest-note" role="status"></small>';
  const get = s => box.querySelector(s);
  const days = get(".span"), end = get("[type=date]"), search = get("[type=search]");
  const speaker = get(".speaker"), category = get(".category"), list = get(".digest-list");
  const copy = get(".copy"), save = get(".main"), include = get("[type=checkbox]");
  const info = get(".digest-info"), note = get(".digest-note");
  const modes = [...box.querySelectorAll("[data-view]")];
  const filters = [speaker, category, search, ...modes];
  const pageSize = 60;
  let view = 0, revision = 0, entries = [], rows = [], rangeLabel = "", pageIndex = 0, limited = false;
  const grouped = () => view === 1 && category.value === "图文";
  const active = () => box.isConnected && mediaView.open && data?.state.replyScope === scope.replyScope;
  const heading = () => name + " · " + (view === 1 ? category.value : modes[view].textContent);
  const progress = text => { note.textContent = text; };
  function hint() {
    progress(include.checked && !include.disabled ? "最多尝试前 50 张，合计 24 MiB。缺图会标注，导出文件为明文。" :
      "复制和导出包含全部筛选结果。附件仅列信息，请妥善保管明文。");
  }
  function paint(hit) {
    let last = "";
    list.innerHTML = rows.slice(pageIndex * pageSize, (pageIndex + 1) * pageSize).map(e => {
      const group = grouped() ? e.batch : view === 0 ? e.sender : e.date;
      const label = grouped() ? e.date + " · " + e.who : view === 0 ? e.who : e.date;
      const header = group === last ? "" : '<h3>' + esc(label) + '</h3>';
      last = group;
      return header + '<article data-index="' + e.index + '"><div class="between"><div>' +
        (view === 0 || grouped() ? "" : '<b>' + esc(e.who) + '</b> ') +
        '<time>' + (view === 0 ? esc(e.date) + " " : "") + esc(e.time) + '</time></div>' +
        (view !== 2 ? '<button class="context ghost">上下文</button>' : "") + '</div>' +
        (e.category === "图片" ? '<button class="local-image">查看本机图片</button>' :
          '<p>' + richText(e.text) + '</p>') +
        (e.quote ? '<blockquote>' + withFaces(e.quote) + '</blockquote>' : "") + '</article>';
    }).join("");
    if (!rows.length) list.textContent = !entries.length ? "这段时间没有本机消息，请更换日期。" :
      view === 0 ? "没有符合条件的精华，可切换到时间线查看原文。" : "没有匹配结果，请调整筛选条件。";
    if (rows.length > pageSize) list.insertAdjacentHTML("beforeend",
      '<div class="digest-pages"><button data-step="-1"' + (!pageIndex ? " disabled" : "") + '>上一页</button>' +
      (pageIndex + 1) + " / " + Math.ceil(rows.length / pageSize) + '<button data-step="1"' +
      ((pageIndex + 1) * pageSize >= rows.length ? " disabled" : "") + '>下一页</button></div>');
    list.scrollTop = 0;
    if (hit !== undefined) {
      const row = list.querySelector('[data-index="' + hit + '"]');
      row.tabIndex = -1;
      row.focus({ preventScroll: true });
      row.scrollIntoView({ block: "center" });
    }
  }
  function render(hit) {
    modes.forEach((b, i) => {
      b.classList.toggle("active", view === i);
      b.setAttribute("aria-pressed", String(view === i));
    });
    category.hidden = view !== 1;
    const terms = searchTerms(search.value);
    const matches = e => (!speaker.value || e.sender === speaker.value) &&
      matchesTerms(terms, [e.who, e.text, e.quote]);
    if (grouped()) {
      rows = digestPhotoGroups(entries).filter(g => g.some(matches))
        .flatMap((g, batch) => g.map(e => ({ ...e, batch })));
    } else {
      rows = entries.filter(e => matches(e) &&
        (view !== 1 || (e.category && (!category.selectedIndex || e.category === category.value))));
    }
    if (!view) rows = digestHighlights(rows);
    info.textContent = rangeLabel + " · " + (limited ? "仅最近 " : "") + entries.length +
      " 条中选出 " + rows.length + " 条" + (view === 0 ? " · 按长文、分享和建议等排序，每人最多 3 条" :
        grouped() ? " · 同一人两分钟内连续发送的图文，搜索保留整组" : "");
    save.disabled = copy.disabled = !rows.length;
    include.disabled = !rows.some(e => e.category === "图片");
    pageIndex = hit === undefined ? 0 : Math.floor(hit / pageSize);
    hint();
    paint(hit);
  }
  async function load() {
    const current = ++revision;
    const previous = speaker.value, previousName = speaker.selectedOptions[0]?.text;
    entries = rows = [];
    render();
    filters.forEach(b => b.disabled = true);
    list.replaceChildren();
    info.textContent = "正在读取本机消息…";
    if (!end.value || !end.validity.valid) {
      info.textContent = "请选择有效的截止日期。";
      return;
    }
    try {
      const result = await api("digest", { ...scope, days: +days.value, end: end.value });
      if (!active() || current !== revision) return;
      const model = digestEntries(result.rows);
      entries = model.entries;
      limited = result.more;
      rangeLabel = result.start === result.end ? result.end : result.start + " 至 " + result.end;
      speaker.replaceChildren(new Option("全部发言人", ""));
      for (const [id, person] of model.speakers) speaker.add(new Option(person.name, id));
      if (previous && !model.speakers.has(previous)) speaker.add(new Option(previousName, previous));
      speaker.value = previous;
      filters.forEach(b => b.disabled = false);
      render();
    } catch (err) {
      if (!box.isConnected || current !== revision) return;
      info.textContent = err.message;
      list.innerHTML = '<button class="retry">重新读取</button>';
    }
  }
  days.onchange = end.onchange = load;
  modes.forEach((b, i) => b.onclick = () => { view = i; render(); });
  speaker.onchange = category.onchange = search.oninput = () => render();
  include.onchange = hint;
  list.onclick = async event => {
    const button = event.target.closest("button");
    if (!button) return;
    if (button.classList.contains("retry")) return load();
    if (button.dataset.step) {
      pageIndex += Number(button.dataset.step);
      paint();
      list.focus();
      return;
    }
    const e = entries[+button.closest("article").dataset.index];
    if (button.classList.contains("context")) {
      view = 2;
      search.value = speaker.value = "";
      render(e.index);
    } else if (button.classList.contains("local-image")) {
      button.disabled = true;
      button.textContent = "正在读取…";
      let url;
      try {
        const image = await digestImage(scope, e.ref, 24 * 1024 * 1024);
        if (!button.isConnected) return;
        const img = new Image();
        url = URL.createObjectURL(image.blob);
        img.src = url;
        img.alt = image.label;
        await img.decode();
        button.replaceWith(img);
      } catch (err) {
        button.textContent = (err.name === "EncodingError" ? "本机图片损坏或格式不受支持" : err.message) + " · 重试";
        button.disabled = false;
      } finally {
        if (url) URL.revokeObjectURL(url);
      }
    }
  };
  copy.onclick = async () => {
    try {
      await navigator.clipboard.writeText(digestText(heading(), info.textContent, rows));
      progress("已复制筛选结果");
    } catch { progress("无法复制，请检查剪贴板权限或导出网页。"); }
  };
  save.onclick = async () => {
    const enabled = [...box.querySelectorAll("button:enabled,input:enabled,select:enabled")];
    const embed = include.checked && !include.disabled;
    enabled.forEach(b => b.disabled = true);
    try {
      await exportDigest(scope, heading(), info.textContent, rows, embed, progress, active);
    } catch { progress("导出失败，请缩短日期范围后重试。"); }
    finally { enabled.forEach(b => b.disabled = false); }
  };
  load();
}
