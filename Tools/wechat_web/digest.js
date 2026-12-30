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
  const url = await new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result);
    reader.onerror = () => reject(Error("读取图片失败"));
    reader.readAsDataURL(result.blob);
  });
  return { url, bytes: result.blob.size, label: result.thumbnail ? "缩略图" : "本机图片" };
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
    '<div class="digest-list" tabindex="0" aria-label="整理结果"></div>';
  const get = s => box.querySelector(s);
  const days = get(".span"), end = get("[type=date]"), search = get("[type=search]");
  const speaker = get(".speaker"), category = get(".category"), list = get(".digest-list");
  const info = get(".digest-info");
  const modes = [...box.querySelectorAll("[data-view]")];
  const filters = [speaker, category, search, ...modes];
  const pageSize = 60;
  let view = 0, revision = 0, entries = [], rows = [], rangeLabel = "", pageIndex = 0, limited = false;
  const grouped = () => view === 1 && category.value === "图文";
  const active = () => box.isConnected && mediaView.open && data?.state.replyScope === scope.replyScope;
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
    pageIndex = hit === undefined ? 0 : Math.floor(hit / pageSize);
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
      try {
        const image = await digestImage(scope, e.ref, 24 * 1024 * 1024);
        const img = new Image();
        img.src = image.url;
        img.alt = image.label;
        await img.decode();
        button.replaceWith(img);
      } catch (err) {
        button.textContent = err.message + " · 重试";
        button.disabled = false;
      }
    }
  };
  load();
}
