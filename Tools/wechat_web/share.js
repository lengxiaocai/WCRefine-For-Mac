"use strict";

// Keep File objects in this dialog only. No attachment data goes to the draft or AI APIs.
function replyAttachments(session) {
  const modal = $("#modal"), form = $("#editor"), input = form.elements.answer;
  const submit = form.querySelector('[type="submit"]'), send = form.querySelector("[data-do=sendDraft]");
  const replyScope = data.state.replyScope;
  const box = document.createElement("div");
  box.className = "reply-files";
  box.innerHTML =
    '<input type="file" multiple hidden aria-label="选择附件">'+
    '<div class="row"><button type="button" class="pick-files">'+icon("clip",16)+'添加附件</button>'+
    '<small class="grow">文件、图片或视频，可拖入或粘贴</small></div>'+
    '<div class="file-queue scroll"></div>'+
    '<div class="file-review" hidden><small>仅分享附件，正文和引用保留在这里。请在微信中选择收件人并确认发送。</small>'+
    '<div class="between"><small></small><button type="button" class="main">发送到微信…</button></div></div>'+
    '<small role="status" hidden></small>';
  input.closest("label").after(box);
  const picker = box.querySelector("input"), add = box.querySelector(".pick-files");
  const queue = box.querySelector(".file-queue"), review = box.querySelector(".file-review");
  const share = review.querySelector("button"), note = box.querySelector("[role=status]");
  const direct = canUse(session, "forwardmedia") ? document.createElement("button") : null;
  if (direct) {
    review.querySelector("small").textContent = "直发到「"+session.name+"」，经自己的微信机器人中转，保留校验码和附件。正文单独发送。";
    share.classList.remove("main");
    share.textContent = "手动分享…";
    direct.className = "main";
    direct.type = "button";
    direct.textContent = "直发附件";
    share.after(direct);
  }
  const listeners = new AbortController(), options = {signal:listeners.signal};
  let files = [], busy = false, uncertain = false, sendingDirect = false;
  const total = items => items.reduce((sum, file) => sum + file.size, 0);
  function status(text, error = false) {
    note.hidden = !text;
    note.textContent = text;
    note.classList.toggle("danger", error);
  }
  function dispose(row) {
    const preview = row.querySelector("img,video");
    if (preview) URL.revokeObjectURL(preview.src);
    row.remove();
  }
  function clear() {
    Array.from(queue.children).forEach(dispose);
    files = [];
    uncertain = false;
  }
  function update() {
    const selected = files.length > 0;
    review.hidden = !selected;
    box.classList.toggle("has-files",selected);
    submit.disabled = submit.hidden = selected;
    if (send) send.disabled = send.hidden = selected;
    share.disabled = busy || uncertain;
    add.disabled = busy || uncertain || files.length >= 9;
    for (const button of queue.querySelectorAll("button")) button.disabled = busy;
    review.querySelector(".between small").textContent = files.length+" / 9 · "+bytesLabel(total(files));
    if (direct) {
      direct.disabled = busy || uncertain;
      direct.textContent = busy && sendingDirect ? "正在发送…" : "直发附件";
    } else share.textContent = busy ? "等待微信确认…" : "发送到微信…";
  }
  function append(file) {
    const row = document.createElement("div");
    row.className = "row";
    const video = /^video\/(mp4|webm|quicktime|x-m4v)$/.test(file.type);
    const photo = /^image\/(jpeg|png|gif|webp|avif|heic|bmp)$/.test(file.type);
    row.innerHTML = icon("reports",20)+'<span class="grow"><b class="cut"></b><small></small></span>'+
      '<button type="button" class="square" aria-label="移除附件">'+icon("close",16)+'</button>';
    if (video || photo) {
      const media = document.createElement(video ? "video" : "img");
      if (video) {
        media.preload = "metadata";
        media.controls = true;
        media.playsInline = true;
      } else media.alt = "";
      media.onerror = () => { URL.revokeObjectURL(media.src); media.remove(); };
      media.src = URL.createObjectURL(file);
      row.prepend(media);
    }
    row.querySelector("b").textContent = file.name;
    row.querySelector("b").title = file.name;
    row.querySelector("small").textContent = (video?"视频":photo?"图片":"文件")+" · "+bytesLabel(file.size);
    const remove = row.querySelector("button");
    remove.setAttribute("aria-label","移除附件 "+file.name);
    remove.onclick = () => {
      if (busy) return;
      files.splice(Array.from(queue.children).indexOf(row),1);
      dispose(row);
      if (!files.length) uncertain = false;
      if (!uncertain) status("");
      update();
      (queue.querySelector("button") || add).focus();
    };
    queue.append(row);
  }
  function choose(list) {
    if (!box.isConnected || !modal.open || busy || uncertain ||
        (!files.length && (submit.disabled || send?.disabled))) return;
    const added = Array.from(list);
    if (!added.length) return;
    if (files.length + added.length > 9 || total(files)+total(added) > 512*1024*1024)
      return status("一次最多 9 个附件，合计不超过 512 MB。本次选择未添加。",true);
    if (added.some(f=>!f.size || !f.name.trim() || /[\\/:\x00-\x1f\u202a-\u202e]/.test(f.name)))
      return status("本次选择含空文件或无效文件名，请重新选择。",true);
    files.push(...added);
    added.forEach(append);
    queue.scrollTop = queue.scrollHeight;
    status("");
    update();
    share.scrollIntoView({block:"nearest"});
  }
  add.onclick = () => picker.click();
  picker.onchange = () => { choose(picker.files); picker.value = ""; };
  form.addEventListener("paste", e=>{
    if (!e.clipboardData?.files.length) return;
    e.preventDefault();
    choose(e.clipboardData.files);
  },options);
  form.addEventListener("dragover", e=>{
    if (!e.dataTransfer.types.includes("Files")) return;
    e.preventDefault();
    box.classList.add("dragging");
  },options);
  form.addEventListener("dragleave", e=>{
    if (!form.contains(e.relatedTarget)) box.classList.remove("dragging");
  },options);
  form.addEventListener("drop", e=>{
    box.classList.remove("dragging");
    if (!e.dataTransfer.types.includes("Files")) return;
    e.preventDefault();
    choose(e.dataTransfer.files);
  },options);
  async function submitFiles(auto) {
    if (busy || uncertain || !files.length) return;
    sendingDirect = auto;
    busy = true;
    update();
    status(auto ? "正在校验账号并发送，请勿重复提交。关闭窗口不会中止发送。" : "正在打开微信分享，请核对当前账号和收件人。");
    try {
      const result = await api(auto ? "sendfiles" : "sharefiles", {
        replyScope, session:session.id, name:session.name,
        files:files.map(({name,size})=>({name,size})),
      },files);
      if (auto && result.recorded) {
        clear();
        status("已在「"+session.name+"」核对 "+result.count+" 条附件发送记录。文字未发送。");
      } else if (result.cancelled) status("已取消分享，附件已保留。");
      else if (result.shared) {
        clear();
        status("微信分享已完成，请在微信中核对结果。文字未发送。");
      } else throw Error();
    } catch (error) {
      uncertain = error.unknown !== false || !!error.partial;
      status(error.partial ? error.message : uncertain?"结果未知，请先核对微信，避免重复发送。移除全部附件后可重新选择。":error.message,true);
    } finally {
      busy = false;
      if (box.isConnected && modal.open) update();
    }
  }
  share.onclick = () => submitFiles(false);
  if (direct) direct.onclick = () => submitFiles(true);
  modal.addEventListener("close",()=>{
    listeners.abort();
    clear();
    box.remove();
  },{once:true});
}
