"use strict";
// Message strings are untrusted. The browser renders text and never embeds a remote URL as media.
function bytesLabel(size) {
  if (!size) return "";
  if (size < 1024) return size + " B";
  return size < 1048576 ? (size / 1024).toFixed(1) + " KB" : (size / 1048576).toFixed(1) + " MB";
}
function duration(seconds) {
  if (!seconds) return "";
  if (seconds < 60) return seconds + " 秒";
  return Math.floor(seconds / 60) + ":" + String(Math.round(seconds % 60)).padStart(2, "0");
}
function safeLink(value) {
  try {
    const url = new URL(value);
    return ["http:", "https:"].includes(url.protocol) && !url.username && !url.password ? url : null;
  } catch {
    return null;
  }
}
let expressions = {};
function withFaces(text) {
  return String(text ?? "")
    .split(/(\[[^\[\]\r\n]{1,32}\])/g)
    .map((token) => {
      const id = expressions[token];
      if (!Number.isInteger(id)) return esc(token);
      return (
        '<span class="wx-face" title="' +
        esc(token) +
        '">' +
        esc(token) +
        '<img alt="" loading="lazy" draggable="false" src="/expressions/' +
        id +
        '.png"></span>'
      );
    })
    .join("");
}
function richText(text) {
  return text
    .split(/(https?:\/\/[^\s<>"'，。！？、；（）]+)/gi)
    .map((part) => {
      const url = safeLink(part);
      return url
        ? '<a rel="noopener noreferrer" target="_blank" href="' + esc(url.href) + '">' + esc(part) + "</a>"
        : withFaces(part);
    })
    .join("");
}
function renderMessage(m, ref) {
  if (m.kind === 3) return btn("preview", "正在加载…", "", 'class="photo" data-ref="' + esc(m.ref) + '"');
  const c = m.card;
  if (!c) return '<div class="bubble">' + richText(m.text) + "</div>";
  if ([10000, 10002].includes(m.kind) || c.label === "拍一拍")
    return '<div class="systemline">' + esc(c.title || c.label) + "</div>";
  if (c.label === "引用" && c.quote?.text) {
    return (
      '<div class="bubble">' +
      richText(c.title || "引用消息") +
      "<blockquote><b>" +
      esc(c.quote.who) +
      "</b>" +
      (c.quote.imageRef
        ? btn(
            "preview",
            "加载图片…",
            "",
            'class="photo quoted-photo" aria-label="查看引用图片" data-ref="' + esc(c.quote.imageRef) + '"',
          )
        : c.quote.videoRef
          ? btn(
              "media",
              "<span>视频封面</span>",
              "",
              'class="cover quoted-video" aria-label="查看引用视频" data-id="' + ref + '"',
            )
          : withFaces(c.quote.text)) +
      "</blockquote></div>"
    );
  }
  const link = safeLink(c.url);
  const meta = [c.source, duration(c.duration), bytesLabel(c.size)].filter(Boolean).join(" · ");
  const attrs = 'data-id="' + ref + '"';
  let cover = "",
    buttons = "";
  if (c.action === "video" || c.action === "voice") {
    if (c.action === "video")
      cover =
        '<button type="button" class="cover" data-do="media" ' + attrs + "><span>视频封面</span></button>";
    if (c.action === "voice") {
      buttons = btn("media", c.imported ? "播放导入音频" : "播放语音", "", attrs);
      buttons += c.detail ? btn("copyVoice", "复制文字", "copy", attrs) : btn("transcribe", "转文字", "", attrs);
    } else buttons = btn("media", "播放视频", "", attrs);
  } else if (c.action === "file") {
    buttons = btn("document", "预览", "", attrs) + btn("download", "另存为", "", attrs);
  } else if (c.action === "emoji") {
    return '<button type="button" class="sticker" data-do="sticker" ' + attrs + ">加载表情…</button>";
  } else if (c.items?.length) buttons = btn("items", "查看 " + c.items.length + " 条记录", "", attrs);
  if (c.coordinates) buttons += btn("coords", "复制坐标", "copy", attrs);
  if (link)
    buttons +=
      '<a target="_blank" rel="noopener noreferrer" href="' +
      esc(link.href) +
      '">打开 ' +
      esc(link.hostname) +
      " ↗</a>";
  let fallback =
    c.label === "小程序"
      ? "在微信中进入小程序"
      : c.label === "视频号"
        ? "请在微信中观看"
        : c.label === "红包"
          ? "请在微信中查看"
          : "请在微信中查看详情";
  const title = c.title || (!c.detail && !buttons && !cover ? fallback : "");
  return (
    '<section class="msgcard ' +
    (c.label === "转账" || c.label === "红包" ? "money" : "") +
    '">' +
    '<div class="between"><span class="badge">' +
    esc(c.label) +
    "</span><small>" +
    esc(meta) +
    "</small></div>" +
    cover +
    (title ? "<b>" + withFaces(title) + "</b>" : "") +
    (c.detail ? "<p>" + withFaces(c.detail) + "</p>" : "") +
    (c.coordinates ? "<small>" + esc(c.coordinates) + "</small>" : "") +
    (buttons ? '<div class="actions">' + buttons + "</div>" : "") +
    "</section>"
  );
}
function getAttachment(session, m, mode) {
  return api("attachment", { session, ref: m.ref, mode });
}
const mediaView = document.querySelector("#mediaView");
let mediaUrl = "",
  mediaSerial = 0;
mediaView.addEventListener("close", () => {
  mediaSerial++;
  mediaView.replaceChildren();
  if (mediaUrl) URL.revokeObjectURL(mediaUrl);
  mediaUrl = "";
});
function panel(heading) {
  const inner = document.createElement("div");
  inner.className = "media-body";
  mediaView.setAttribute("aria-label", heading);
  mediaView.innerHTML =
    '<div class="between"><h2>' +
    esc(heading) +
    "</h2>" +
    btn("closeMedia", "", "close", 'aria-label="关闭" class="ghost"') +
    "</div>";
  mediaView.append(inner);
  mediaView.showModal();
  return inner;
}
function messageForButton(button) {
  const m = messages.get(button.dataset.id);
  if (button.classList.contains("quoted-video") && m?.card?.quote?.videoRef) {
    return { ref: m.card.quote.videoRef, card: { label: "引用视频", action: "video" } };
  }
  return m;
}
const pendingCovers = new Map();
async function cover(button, session) {
  const m = messageForButton(button);
  if (!m || button.disabled || !button.isConnected || session !== sid) return;
  const poster = m.card.action === "video";
  const key = JSON.stringify([session, m.ref, m.card.action]);
  if (!poster) {
    button.disabled = true;
    button.textContent = "加载表情…";
  }
  try {
    let url = thumbCache.get(key);
    if (!url) {
      if (!pendingCovers.has(key)) {
        pendingCovers.set(
          key,
          getAttachment(session, m, poster ? "poster" : "sticker").finally(() => pendingCovers.delete(key)),
        );
      }
      const result = await pendingCovers.get(key);
      if (!button.isConnected || session !== sid) return;
      url = URL.createObjectURL(result.blob);
      thumbCache.set(key, url);
      if (thumbCache.size > 60) {
        const first = thumbCache.keys().next().value;
        URL.revokeObjectURL(thumbCache.get(first));
        thumbCache.delete(first);
      }
    }
    const img = new Image();
    img.alt = poster ? "视频封面" : "微信表情";
    img.src = url;
    await img.decode();
    button.replaceChildren(img);
    button.title = poster ? "播放视频" : "查看表情";
  } catch (e) {
    if (poster) {
      button.innerHTML = "<span>暂无封面 · 点击播放</span>";
      button.title = e.message;
      return;
    }
    const invalid = thumbCache.get(key);
    if (invalid) {
      URL.revokeObjectURL(invalid);
      thumbCache.delete(key);
    }
    button.textContent = "表情未加载 · 点击重试";
    button.title = e.message;
  } finally {
    if (!poster) button.disabled = false;
  }
}
function voiceImport(el, session, m) {
  if (m.card.imported) return;
  const info = document.createElement("p"), input = document.createElement("input");
  info.textContent = "可选择对应的本机音频，确认后保存到此会话簿。支持 SILK、WAV、MP3、M4A、AMR、OGG，最多 6 MB。";
  input.type = "file";
  input.accept = ".silk,.wav,.mp3,.m4a,.amr,.ogg";
  input.setAttribute("aria-label", "选择本机语音");
  const feedback = document.createElement("p");
  input.onchange = async () => {
    const file = input.files[0];
    if (!file) return;
    if (!file.size || file.size > 6 * 1024 * 1024) {
      feedback.textContent = "请选择 6 MB 以内的音频文件";
      return;
    }
    if (!confirm("将此音频保存到本机会话簿并关联这条语音？请确认文件与原消息一致。")) return;
    input.disabled = true;
    feedback.textContent = "正在本机转换音频…";
    try {
      const audio = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(reader.result.split(",")[1]);
        reader.onerror = () => reject(Error("无法读取文件"));
        reader.readAsDataURL(file);
      });
      const result = await api("importvoice", { session, ref: m.ref, time: m.time, audio });
      if (session === sid && page === "chat") await loadChat(true);
      if (el.isConnected) {
        mediaView.close();
        toast(result.resumed ? "音频已保存，关联工单已重新排队分析" : "音频已保存，可在消息上播放或转文字");
      }
    } catch (e) {
      input.disabled = false;
      feedback.textContent = e.message;
    }
  };
  el.append(info, input, feedback);
}
async function cardAction(b) {
  const action = b.dataset.do,
    session = sid,
    m = messageForButton(b);
  if (action === "closeMedia") {
    mediaView.close();
    return;
  }
  if (!m) return;
  const c = m.card;
  if (action === "copyVoice") {
    await navigator.clipboard.writeText(c.detail);
    return toast("转写文字已复制");
  }
  if (action === "transcribe") {
    const el = panel("语音转文字");
    el.textContent = "正在本机识别，语音不会上传…";
    try {
      const result = await api("transcribe", { session, ref: m.ref, time: m.time });
      if (el.isConnected) {
        const status = result.resumed ? " · 关联工单已重新排队分析" : "";
        el.textContent = result.engine + " 转写 · 请核对原音" + status + "\n\n" + result.text;
      }
      if (session === sid && page === "chat") await loadChat(true);
    } catch (e) {
      if (el.isConnected) {
        el.textContent = e.message;
        voiceImport(el, session, m);
      }
    }
    return;
  }
  if (action === "coords") {
    await navigator.clipboard.writeText(c.coordinates);
    toast("坐标已复制");
    return;
  }
  if (action === "items") {
    const el = panel(c.title || c.label);
    el.innerHTML =
      c.items
        .map(
          (item) =>
            "<article><small>" +
            esc(item.who) +
            " · " +
            esc(item.time) +
            "</small><p>" +
            withFaces(item.text) +
            "</p></article>",
        )
        .join("") + (c.items.length === 100 ? "<small>最多预览前 100 条</small>" : "");
    return;
  }
  if (action === "sticker") {
    const img = b.querySelector("img");
    if (img) {
      panel("微信表情").append(img.cloneNode());
      return;
    }
    await cover(b, session);
    return;
  }
  if (action === "download") {
    b.disabled = true;
    try {
      const result = await getAttachment(session, m, "download");
      const a = document.createElement("a");
      a.href = URL.createObjectURL(result.blob);
      a.download = c.title.replace(/[\\/\u0000-\u001f]/g, "_") || "微信文件";
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 30000);
    } finally {
      b.disabled = false;
    }
    return;
  }
  const el = panel(c.title || c.label),
    serial = ++mediaSerial;
  el.textContent = "正在读取本机附件…";
  try {
    const result = await getAttachment(session, m, action === "document" ? "document" : c.action);
    if (!mediaView.open || mediaSerial !== serial) return;
    if (action === "document") {
      el.textContent = result.text + (result.more ? "\n（预览内容已截断）" : "");
      return;
    }
    const player = document.createElement(c.action === "voice" ? "audio" : "video");
    player.controls = true;
    player.playsInline = true;
    player.preload = "metadata";
    mediaUrl = URL.createObjectURL(result.blob);
    player.src = mediaUrl;
    player.onerror = () => {
      el.textContent = "当前浏览器不支持这段媒体的编码，请在微信内播放。";
    };
    el.replaceChildren(player);
    player.play().catch(() => {});
  } catch (e) {
    if (el.isConnected) {
      el.textContent = e.message;
      if (c.action === "voice") voiceImport(el, session, m);
      const poster = b.querySelector("img");
      if (poster && c.action === "video") el.prepend(poster.cloneNode());
    }
  }
}
