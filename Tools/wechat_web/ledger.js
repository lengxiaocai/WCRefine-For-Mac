"use strict";
const taskStates = ["待确认", "待处理", "进行中", "待验收", "已完成", "已归档"];
const kinds = ["跟进", "需求", "需求变更", "故障", "交付", "回访", "其他"];
const labels = {lead:"项目负责人",goal:"交付目标",phase:"项目阶段",target:"目标日期",title:"标题",category:"类别",status:"状态",due:"截止日期",detail:"跟进记录",
  project:"项目",assignee:"负责人",priority:"优先级",milestone:"里程碑",acceptance:"验收标准",
  followup:"下次跟进",nextstep:"下一步",blocker:"阻塞原因",severity:"故障等级",scope:"范围",
  hours:"预估工时",fee:"预估费用",spent:"实际工时",paid:"累计实收",quote:"报价",cost:"实际成本",currency:"币种",environment:"环境",steps:"复现步骤",expected:"预期结果",actual:"实际结果"};
const emptyLedger = {project:"", session:"", category:"", late:false};
const ledgerFilters = {...emptyLedger};
const client = id => Object.hasOwn(data.clients, id) ? data.clients[id] : {};
const customer = id => find(id) ? title(find(id)) : id;
const normalizeSearch = value => value.normalize("NFKC").toLowerCase().trim();
const searchTerms = value => normalizeSearch(value).split(/\s+/).filter(Boolean);
function matchesTerms(terms, fields, id) {
  if (!terms.length) return true;
  const text = normalizeSearch(fields.join(" "));
  return terms.every(word => /^#\d+$/.test(word) && id!==undefined ? word === "#"+id : text.includes(word));
}
function taskFields(t) {
  return [t.category,t.title,t.status,t.milestone,t.priority,t.assignee,t.acceptance,t.detail,
    t.nextstep,t.blocker,t.severity,t.due,t.followup];
}
const overdue = t => todo(t) && t.status !== "待确认" && t.due && t.due < today();
const moment = t => new Date(t * 1000).toLocaleString("sv-SE");
function ledgerHeader() {
  return '<div class="actions">' + btn("directory","客户档案","users") + btn("portfolio","项目跟踪","projects") +
    btn("agenda","跟进日程","list") + btn("daily","今日简报","reports") +
    btn("extract","提取需求","spark") + btn("add","新增事项","add",'class="main"') + "</div>";
}
function ledgerBar() {
  const pick = (k, label, values) =>
    '<select data-ledger="'+ k +'" aria-label="'+ label +'"><option value="">全部'+label+'</option>' +
    (k==="project" ? '<option value="" data-empty'+selected(null,ledgerFilters.project)+'>未分配项目</option>' : '')+
    values.map(v => '<option value="'+esc(v)+'"'+ selected(v,ledgerFilters[k]) +'>'+
      esc(k === "session" ? customer(v)+" · "+v : v)+'</option>').join("") + '</select>';
  const unique = k => [...new Set([...data.tasks,...data.plans,...Object.values(data.clients)].map(t=>t[k])
    .concat(ledgerFilters[k]).filter(Boolean))].sort();
  return pick("project","项目", unique("project")) +
    pick("session","客户", unique("session")) + pick("category","类别",kinds) +
    check("overdue","仅逾期", ledgerFilters.late) +
    btn("resetLedger","重置筛选","","hidden") + '<span id="progress"></span>';
}
function ledgerRows(items) {
  const tools = $(".ledger-tools");
  if (!tools.contains(document.activeElement)) setMarkup(tools, ledgerBar());
  tools.querySelector("[data-do=resetLedger]").hidden = !filter && stage==="全部" &&
    Object.keys(emptyLedger).every(k=>ledgerFilters[k]===emptyLedger[k]);
  const scoped = items.filter(t => (!ledgerFilters.late || overdue(t)) &&
    ["project","session","category"].every(k=> ledgerFilters[k]==="" || t[k]===(ledgerFilters[k]??"")));
  const active = scoped.filter(t => !["已归档","待确认"].includes(t.status));
  const done = active.filter(t=>t.status==="已完成").length;
  const late = active.filter(overdue).length;
  setMarkup($("#progress"), '<progress aria-label="完成进度" max="'+(active.length||1)+'" value="'+done+'"></progress>'+
    ' 已完成 '+done+' / '+active.length+' · 待确认 '+scoped.filter(t=>t.status==="待确认").length+
    ' · 待跟进 '+scoped.filter(t=>todo(t) && t.followup && t.followup<=today()).length+
    ' · 阻塞 '+scoped.filter(t=>todo(t) && t.blocker).length+
    ' · <b class="'+(late?"danger":"")+'">逾期 '+late+'</b>');
  return scoped;
}
function ledgerMeta(t) {
  return '<div class="taskmeta"><b>#'+t.id+'</b> · '+
    btn("openProject",esc(t.project || "未分配项目"),"",
      'data-session="'+esc(t.session)+'" data-project="'+esc(t.project)+'" title="打开所属项目"')+
    (t.milestone ? " / "+esc(t.milestone):"")+" · "+esc(t.assignee || "未指派")+
    ' · <b class="'+(["紧急","高"].includes(t.priority)?"danger":"")+'">'+esc(t.priority)+'</b>'+
    (t.requested ? " · 提出于 "+moment(t.requested) : t.created ? " · 登记于 "+moment(t.created) : "")+
    (t.parent ? " · 已合入 #"+t.parent : "")+"</div>"+
    estimateLabel(t)+
    (t.acceptance ? "<p>验收标准 · "+esc(t.acceptance)+"</p>" : "")+
    (todo(t) && t.blocker ? '<p><strong class="danger">阻塞</strong> · '+esc(t.blocker)+'</p>' : "")+
    (todo(t) && (t.nextstep || t.followup) ? '<p><strong class="'+(t.followup && t.followup<=today()?"danger":"")+'">'+
      (t.followup ? esc(t.followup)+" 跟进" : "下一步")+'</strong>'+(t.nextstep ? ' · '+esc(t.nextstep) : '')+'</p>' : "");
}
function ledgerActions(t, attr) {
  return btn("timeline","时间线 · "+t.version,"",attr) +
    (t.source ? btn("deskEvidence","相关消息","",attr) : "")+
    (t.category==="需求变更" && t.status==="待确认" ? btn("mergeChange","合入需求","",attr) : "")+
    (find(t.session) && !t.parent ? btn("edit","编辑","",attr) : "");
}
function task(t = {}, message, change) {
  const id = t.session || (page==="ledger" && ledgerFilters.session) || sid;
  if (!id || !find(id)) return toast("请先选择有效会话");
  const lock = !!t.id || !!message || page==="projects" && !!t.session;
  const origin=page==="chat" && chatOrigin?.session===id && chatOrigin.account===data.state.replyScope ?
    chatOrigin.project : undefined;
  const project = t.project ?? origin ?? (page==="ledger" && ledgerFilters.project===null ? "" : (page === "ledger" && ledgerFilters.project) || client(id).project || "");
  const picker = (k,values,v)=>'<label>'+labels[k]+'<select name="'+k+'">'+options(values,v)+'</select></label>';
  modal(change ? "确认变更 · 需求 #"+t.id : t.id ? "编辑事项" : "新增事项",
    (change ? '<div class="note">客户变更 · '+esc(change.detail || change.title)+
        '<br>请在下方填入变更后的需求及交期。保存后保留原版，并归档变更单。</div>' : "") +
    sessionSelect(id,lock) + field("事项标题","title",t.title || message?.text.slice(0,90),120,0,true)+
    '<div class="row">'+field("项目","project",project,100)+field("里程碑 / 版本","milestone",t.milestone,100)+'</div>'+
    '<div class="row">'+picker("category",change ? ["需求"] : kinds,t.category || "需求")+
    picker("status",taskStates,t.status || "待处理")+picker("priority",["紧急","高","普通","低"],t.priority || "普通")+"</div>"+
    '<div class="row">'+field("负责人","assignee",t.assignee,80)+
    '<label>截止日期<input type="date" name="due" value="'+esc(t.due)+'"></label></div>'+
    field("需求描述 / 跟进记录","detail",t.detail ?? message?.text ?? "",4000,4)+
    field("验收标准","acceptance",t.acceptance,1000,2)+
    '<details class="follow-plan"'+(t.followup || t.nextstep || t.blocker ? ' open' : '')+'>'+
    '<summary>跟进计划与阻塞原因</summary>'+
    '<label>下次跟进日期<input type="date" name="followup" value="'+esc(t.followup)+'"></label>'+
    field("下一步","nextstep",t.nextstep,500,2)+field("阻塞原因（解决后清空）","blocker",t.blocker,500,2)+
    '<small>完成或归档后停止提醒。重新打开时请核对原计划。</small></details>'+
    extraTicketFields(t)+
    (t.id ? field("变更原因 / 本次进展","reason",change?.title,1000,2) : "")+
    (!message && !change ? '<label>实际提出或变更时间（可选）<input type="datetime-local" name="when"></label>' : ""),
    change?"确认合入":"保存事项",
    v=>{
      if ((v.fee||v.quote||v.paid||v.cost) && !/^[A-Z]{3}$/.test(v.currency)) throw Error("请输入三位大写币种代码，如 CNY");
      if(change && !Object.keys(labels).some(k=>v[k]?.trim()!==t[k]))
        throw Error("请先填写变更后的需求内容、交期或状态");
      if (v.when && !Number.isFinite(Date.parse(v.when))) throw Error("请核对变更时间");
      return api(change?"applychange":"task",{...v,session:v.session || id,id:t.id,version:t.version,
      source:message?.ref || "",sender:message?.sender || "", occurred:message?.time || (v.when?Date.parse(v.when)/1000:null),
      change:change?.id,changeVersion:change?.version});
    });
  const f=$("#editor").elements;
  if(change || (page==="projects" && lock && !t.id && project)) f.project.readOnly=true;
  function choices(input, name) {
    const list=document.createElement("datalist");
    list.id=name;
    input.setAttribute("list",name);
    input.after(list);
    return values=>list.replaceChildren(...Array.from(new Set(values.filter(Boolean)),v=>new Option(v,v)));
  }
  const projects=choices(f.project,"known-projects");
  const milestones=choices(f.milestone,"known-milestones");
  let groups;
  const versions=()=>milestones(groups.find(p=>p.project===f.project.value.trim())?.tasks.map(t=>t.milestone)||[]);
  function populate() {
    groups=projectGroups().filter(p=>p.session===f.session.value);
    projects(groups.map(p=>p.project));
    versions();
  }
  populate();
  f.project.oninput=versions;
  if(!t.id) f.category.onchange=()=>{if(f.category.value==="需求变更") f.status.value="待确认";};
  if(!lock) f.session.onchange=()=>{
    f.project.value=client(f.session.value).project||"";
    f.milestone.value="";
    populate();
  };
}
function mergeChange(c) {
  const possible=data.tasks.filter(t=>t.session===c.session && t.category==="需求" &&
    !["待确认","已归档"].includes(t.status) && c.project===t.project);
  if(!possible.length) return toast("请先登记同一客户、项目下的原需求并确认");
  const body=panel("选择要更新的原需求");
  body.innerHTML='<p>'+esc(c.detail||c.title)+'</p>';
  for(const t of possible){
    const button=document.createElement("button");
    button.textContent="#"+t.id+" "+t.project+" · "+t.title;
    button.onclick=()=>{mediaView.close();task(t,null,c);};
    body.append(button);
  }
}
async function timeline(t) {
  const {events}=await api("timeline",{session:t.session,id:t.id});
  const box=panel("#"+t.id+" · "+t.title);
  for(const e of events.reverse()) box.append(revisionRow(e));
}
function revisionRow(e) {
    const row=document.createElement("article");
    row.className="revision";
    row.innerHTML='<b>V'+e.version+' · '+esc(e.reason)+'</b>'+
      (e.shiftDays ? '<span class="shift">'+(e.shiftDays>0?"延期 ":"提前 ")+Math.abs(e.shiftDays)+' 天</span>' : "")+
      '<br><small>'+
      (e.occurred ? '发生于 '+moment(e.occurred)+' · ' : '')+'记录于 '+moment(e.at)+
      (e.sender ? " · "+esc(e.sender) : "")+"</small>"+
      Object.entries(e.diff).map(([k,[a,b]])=>'<p><strong>'+esc(labels[k])+'</strong> '+
        (a!=null ? '<del>'+esc(a || "未填写")+'</del> → ' : "")+esc(b || "未填写")+"</p>").join("");
    if(e.source && find(e.session)){
      const button=document.createElement("button");
      button.textContent="查看本次原消息";
      button.onclick=()=>{mediaView.close();openChat(e.session,e.source);};
      row.append(button);
    }
    return row;
}
// Keep only the return position for the next visit. Never persist a customer search.
let directoryReturn = null;
function clientDirectory() {
  const saved = directoryReturn?.account === data.state.replyScope ? directoryReturn : null;
  directoryReturn = null;
  const box = panel("客户档案");
  box.classList.add("client-directory");
  box.innerHTML = '<label class="find">'+icon("search",16)+
    '<input class="client-search" type="search" autocomplete="off" aria-label="搜索客户" placeholder="搜索名称、备注、微信 ID 或项目"></label>'+
    '<div class="tabs" role="group" aria-label="筛选客户"></div>'+
    '<div id="directoryRows" class="directory-list scroll"></div>'+
    '<div class="between directory-footer"><small class="directory-count" role="status"></small>'+
    '<div class="row"><button type="button" class="square previous" aria-label="上一页">'+icon("back",16)+'</button>'+
    '<span class="directory-page"></span><button type="button" class="square next" aria-label="下一页">'+icon("back",16)+'</button></div></div>';
  const input = box.querySelector("input"), list = box.querySelector(".directory-list");
  const previous = box.querySelector(".previous"), next = box.querySelector(".next");
  const projects = new Map();
  for (const p of projectGroups()) {
    if (!p.project) continue;
    if (!projects.has(p.session)) projects.set(p.session, []);
    projects.get(p.session).push(p.project);
  }
  const all = data.sessions.map(s => {
    const c = client(s.id), names = projects.get(s.id) || [];
    const text = normalizeSearch([title(s), s.name, s.id, s.prefs.note, ...names].join(" "));
    return {s, c, names, text};
  }).sort((a,b) => Number(!!b.c.session) - Number(!!a.c.session));
  const filters = {
    全部: () => true, 私聊: r => !group(r.s), 群聊: r => group(r.s),
    已建档: r => !!r.c.session, 有项目: r => r.names.length > 0,
  };
  let scope = saved?.scope || "全部", index = saved?.index || 0, matches = [], terms = [];
  const size = 30;
  input.value = saved?.word || "";
  for (const label of Object.keys(filters)) {
    const tab = document.createElement("button");
    tab.type = "button";
    tab.textContent = label;
    tab.onclick = () => {
      scope = label;
      search();
    };
    box.querySelector(".tabs").append(tab);
  }
  function search(restore = false) {
    terms = searchTerms(input.value);
    for (const tab of box.querySelectorAll(".tabs button")) {
      const active = tab.textContent === scope;
      tab.classList.toggle("active",active);
      tab.setAttribute("aria-pressed", String(active));
    }
    matches = all.filter(r => filters[scope](r) && terms.every(t => r.text.includes(t)));
    const anchor = restore ? matches.findIndex(r => r.s.id === saved.id) : -1;
    render(anchor >= 0 ? Math.floor(anchor / size) : restore ? index : 0, anchor);
  }
  function render(pageIndex, anchor = -1) {
    const pages = Math.ceil(matches.length / size);
    index = Math.max(0, Math.min(pageIndex, pages - 1));
    const start = index * size;
    previous.disabled = index === 0;
    next.disabled = index + 1 >= pages;
    previous.parentElement.hidden = pages <= 1;
    box.querySelector(".directory-page").textContent = (index + 1)+" / "+pages;
    box.querySelector(".directory-count").textContent = "共 "+matches.length+" 个会话"+
      (pages > 1 ? " · "+(start+1)+"–"+Math.min(start+size,matches.length) : "");
    list.replaceChildren();
    if (!matches.length) {
      list.innerHTML = '<div class="empty">'+icon("search",28)+'<h3>没有匹配的会话</h3>'+
        '<button type="button">清除筛选</button></div>';
      list.querySelector("button").onclick = () => {
        scope = "全部";
        input.value = "";
        search();
        input.focus();
      };
      return;
    }
    for (const {s,c,names} of matches.slice(start,start+size)) {
      const row = document.createElement("div");
      row.className = "directory-entry";
      let project = c.project || names[0], best = 0;
      for (const name of names) {
        const normalized = normalizeSearch(name);
        const score = terms.filter(t => normalized.includes(t)).length;
        if (score > best || (score === best && name === c.project)) {
          project = name;
          best = score;
        }
      }
      const summary = [group(s) ? "群聊" : "私聊", c.watching ? "持续处理" : c.session ? "已建档" : "", project].filter(Boolean).join(" · ");
      const action = c.session ? "编辑档案" : "建立档案";
      const projectLabel = names.length ? names.length+" 个项目" : "新建项目";
      row.innerHTML = '<button type="button" class="directory-profile" aria-label="'+esc(action+" · "+title(s)+" · "+s.id)+'">'+
        avatar(title(s),s.id)+'<span class="grow"><b class="cut" title="'+esc(title(s))+'">'+esc(title(s))+'</b>'+
        '<small class="cut" title="'+esc(s.id)+'">'+esc(s.id)+'</small>'+
        '<small class="cut" title="'+esc(summary)+'">'+esc(summary)+'</small></span>'+
        '<span class="directory-action">'+action+'</span></button>'+
        '<button type="button" class="directory-projects" aria-label="'+esc(projectLabel+" · "+title(s))+'">'+
        icon("projects",15)+projectLabel+'</button>';
      function leave(target) {
        directoryReturn = {account:data.state.replyScope, word:input.value, scope, index,
          id:s.id, target, offset:row.getBoundingClientRect().top-list.getBoundingClientRect().top};
        mediaView.close();
      }
      row.firstElementChild.onclick = () => {
        leave("profile");
        clientForm(s.id);
      };
      row.lastElementChild.onclick = () => {
        leave("projects");
        if (names.length) openProjects(s.id, project);
        else editPlan(null, s.id, true);
      };
      list.append(row);
    }
    list.scrollTop = 0;
    if (anchor >= 0) {
      const row = list.children[anchor-start];
      list.scrollTop = row.getBoundingClientRect().top-list.getBoundingClientRect().top-saved.offset;
      const target = saved.target === "projects" ? row.lastElementChild : row.firstElementChild;
      target.focus({preventScroll:true});
      target.scrollIntoView({block:"nearest",container:"nearest"});
    }
    watchAvatars(list);
  }
  function turn(delta) {
    render(index+delta);
    list.querySelector(".directory-profile")?.focus();
  }
  previous.onclick = () => turn(-1);
  next.onclick = () => turn(1);
  list.onkeydown = e => {
    const row = e.target.closest(".directory-entry");
    if (!row || e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
    if (e.key === "PageDown" && !next.disabled) turn(1);
    else if (e.key === "PageUp" && !previous.disabled) turn(-1);
    else if (e.key === "ArrowRight") row.lastElementChild.focus();
    else if (e.key === "ArrowLeft") row.firstElementChild.focus();
    else if (e.key === "ArrowUp" || e.key === "ArrowDown") {
      const up = e.key === "ArrowUp";
      const sibling = up ? row.previousElementSibling : row.nextElementSibling;
      if (sibling) sibling.children[e.target === row.firstElementChild ? 0 : 1].focus();
      else if (up) input.focus();
    } else return;
    e.preventDefault();
  };
  input.oninput = () => search();
  input.onkeydown = e => {
    if (e.isComposing || e.altKey || e.ctrlKey || e.metaKey) return;
    const first = list.querySelector(".directory-profile");
    if (first && e.key === "ArrowDown") {
      e.preventDefault();
      first.focus();
    }
    if (first && e.key === "Enter" && matches.length === 1) {
      e.preventDefault();
      first.click();
    }
  };
  search(!!saved);
  if (!list.contains(document.activeElement)) input.focus();
}
function clientForm(id) {
  if(!find(id)) return toast("请先选择有效会话");
  const c=client(id);
  modal("客户档案",sessionSelect(id,true)+btn("portrait","根据全部聊天记录生成用户画像","spark",'data-id="'+esc(id)+'"')+
    field("默认项目","project",c.project,100)+
    field("沟通偏好","preference",c.preference,500,2)+field("客户背景","notes",c.notes,2000,3)+
    profileFields(c,id),"保存档案",v=>saveProfile(c,id,v));
  const f=$("#editor");
  f.elements.mode.onchange=()=>{f.querySelector(".faq-fields").hidden=f.elements.mode.value!=="智能客服";};
  f.elements.mode.onchange();
}
function extract() {
  modal("提取需求",sessionSelect(ledgerFilters.session||sid)+
    '<label>消息范围<select name="days"><option value="1">近 24 小时</option><option value="7">近 7 天</option><option value="30">近 30 天</option></select></label>'+
    '<p class="note">本机规则识别收到的文字，按原消息去重，新增至待确认列表。自动推测的交期需核对。</p>',
    "提取到待确认",async v=>{
      const result=await api("extract",{session:v.session,days:+v.days});
      $("#modal").close();
      Object.assign(ledgerFilters,{session:v.session,project:"",category:"",late:false});
      stage="待确认"; filter="";
      await reload(true); workspace();
      toast("新增 "+result.count+" 条待确认事项");
      return false;
    });
}
async function daily() {
  const r=await api("daily");
  const box=panel(r.day+" · 今日简报");
  const named=t=>"#"+t.id+" "+customer(t.session)+" · "+t.title;
  const sections=[
    ["项目进度",r.progress.filter(v=>v.total || v.review).map(v=>customer(v.session)+" · "+(v.project||"未分配项目")+" · 未完成 "+(v.total-v.done)+" · 已完成 "+v.done+" · 待确认 "+v.review+" · 逾期 "+v.late)],
    ["到期及逾期",r.due.map(named)],["高优先级",r.important.map(named)],
    ["今日及逾期跟进",r.followups.map(t=>t.date+" · "+named(t)+(t.nextstep?" · "+t.nextstep:""))],
    ["阻塞事项",r.blocked.map(t=>named(t)+" · "+t.blocker)],
    ["今日记录",r.changes.map(t=>stamp(t.at)+" · #"+t.task+" "+t.reason)],
    ["可能未回复",r.possiblyUnanswered.map(customer)],["待确认",r.review.map(named)]];
  box.textContent=sections.map(([label,items])=>label+" ("+items.length+")\n"+(items.join("\n")||"暂无")).join("\n\n")+
    "\n\n未回复按会话收发顺序估算，含群聊。"+(r.partial?"监听记录未覆盖全天。":"");
}
async function projectJournal(p, trigger) {
  const report = await api("journal", {session:p.session, project:p.project});
  if (!trigger.isConnected || mediaView.open) return;
  const box = panel((p.project || "未分配项目")+" · 项目时间线");
  box.innerHTML = '<p>'+esc(customer(p.session))+' · '+esc(p.session)+'</p>'+
    '<small>按各版本当时所属项目汇总。缺少发生时间时按登记时间排列。</small>'+
    '<div class="journal-controls">'+
    '<select aria-label="时间线范围"><option>全部记录</option><option>交期变动</option><option>状态流转</option></select>'+
    '<button type="button" class="order">最新在前</button>'+
    '<button type="button" class="download">导出全部记录 JSON</button></div>'+
    '<small>导出含原消息引用和明文变更内容，请妥善保管。</small><div class="journal-events"></div>';
  const select = box.querySelector("select"), order = box.querySelector(".order");
  const list = box.querySelector(".journal-events");
  const plans = report.plans.map((plan,i) => {
    const previous=report.plans[i-1], diff={};
    for (const key of ["phase","lead","target","goal"]) {
      if (plan[key] !== (previous?.[key] || "")) diff[key]=[previous?.[key],plan[key]];
    }
    return {...plan,at:plan.updated,diff,status:plan.phase,reason:plan.reason || (i?"更新计划":"建立项目")};
  });
  const history = [...report.events,...plans].sort((a,b)=>(a.occurred||a.at)-(b.occurred||b.at));
  let newest = true;
  function render() {
    list.replaceChildren();
    const events = history.filter(e => {
      if (!e.task && select.selectedIndex) return e.version>1 && e.diff[select.selectedIndex===1?"target":"phase"];
      if (select.selectedIndex === 1) return e.version>1 && e.diff.due && e.diff.due[0]!=null;
      if (select.selectedIndex === 2) return e.version>1 && e.diff.status && e.diff.status[0]!=null;
      return true;
    });
    if (!events.length) list.textContent="当前范围暂无记录";
    let date = "";
    for (const e of newest ? events.reverse() : events) {
      const day = moment(e.occurred || e.at).slice(0,10);
      if (date !== day) {
        const heading = document.createElement("h3");
        heading.textContent = date = day;
        list.append(heading);
      }
      const details = document.createElement("details");
      const summary = document.createElement("summary");
      summary.textContent = stamp(e.occurred || e.at).slice(11)+" · "+(e.task ? "#"+e.task+" "+e.title : "项目计划")+
        " · "+e.status+" · "+e.reason+(e.shiftDays ? " · "+(e.shiftDays>0?"延期":"提前")+Math.abs(e.shiftDays)+" 天" : "");
      details.append(summary);
      details.ontoggle = () => {
        if (details.open && !details.querySelector("article")) details.append(revisionRow(e));
      };
      list.append(details);
    }
  }
  select.onchange = render;
  order.onclick = () => {
    newest = !newest;
    order.textContent = newest ? "最新在前" : "最早在前";
    render();
  };
  box.querySelector(".download").onclick = () => {
    const link = document.createElement("a");
    link.href = URL.createObjectURL(new Blob([JSON.stringify(report,null,2)],{type:"application/json"}));
    link.download = "项目时间线-"+today()+".json";
    link.click();
    setTimeout(()=>URL.revokeObjectURL(link.href),30000);
  };
  render();
}

async function showAgenda({session,project}=ledgerFilters) {
  const plan = await api("agenda", {session, project:project||"", unassigned:project===null});
  const box = panel("跟进日程 · "+plan.day+" 至 "+plan.end);
  box.innerHTML = '<p>'+esc(session ? customer(session)+" · "+session : "全部客户")+" / "+esc(project===null?"未分配项目":project || "全部项目")+
    '</p><small>每项只列一次，阻塞优先，其余按最近日期分组。待确认的交期不计入日程。</small>';
  const targets=data.plans.filter(p=>(!session || p.session===session) &&
    (project==="" || project===undefined || p.project===(project??"")) &&
    p.target && p.target<=plan.end && !["已交付","已归档"].includes(p.phase))
    .sort((a,b)=>a.target.localeCompare(b.target));
  if(targets.length) {
    box.insertAdjacentHTML("beforeend",'<h3 class="agenda-heading">项目目标 · '+targets.length+'</h3>');
    for(const p of targets) {
      const row=document.createElement("article");
      row.className="agenda-item";
      row.innerHTML='<strong class="'+(p.target<plan.day?"danger":"")+'">'+esc(p.target)+
        (p.target<plan.day?" 已逾期":"")+'</strong> · '+esc(p.project)+
        '<br><small>'+esc([customer(p.session),p.phase,p.lead||"未指派"].join(" · "))+'</small><br>'+
        btn("openProject","查看项目","",'data-session="'+esc(p.session)+'" data-project="'+esc(p.project)+'"');
      box.append(row);
    }
  }
  const pending=new Map(plan.blocked.map(t=>[t.id,{...t,dates:[]}]));
  for(const event of plan.schedule) {
    if(!pending.has(event.id)) pending.set(event.id,{...event,dates:[]});
    pending.get(event.id).dates.push(event.date+(event.late?" 已逾期":"")+
      (event.kind==="due"?" 交付截止":" 跟进"));
  }
  const groups=new Map(["阻塞事项","已逾期","今天","接下来 6 天"].map(label=>[label,[]]));
  for(const t of pending.values()) {
    groups.get(t.blocker?"阻塞事项":t.late?"已逾期":t.date===plan.day?"今天":"接下来 6 天").push(t);
  }
  for (const [label, entries] of groups) {
    if (!entries.length) continue;
    const heading = document.createElement("h3");
    heading.className = "agenda-heading";
    heading.textContent = label+" · "+entries.length;
    box.append(heading);
    for (const t of entries) {
      const row = document.createElement("article");
      row.className = "agenda-item";
      row.innerHTML = '<strong class="'+(t.late || t.blocker ? "danger" : "")+'">#'+t.id+" "+esc(t.title)+'</strong>'+
        (t.dates.length?'<br>'+esc(t.dates.join(" · ")):"")+
        '<br><small>'+esc([customer(t.session),t.project,t.milestone,t.assignee || "未指派",t.status].filter(Boolean).join(" · "))+'</small>'+
        (t.blocker ? '<p>阻塞原因 · '+esc(t.blocker)+'</p>' : "")+
        (t.nextstep ? '<p>下一步 · '+esc(t.nextstep)+'</p>' : "");
      const item=data.tasks.find(r=>r.id===t.id && r.session===t.session);
      if (item && item.version===t.version && find(t.session)) {
        const edit=document.createElement("button");
        edit.textContent="更新进展";
        edit.onclick=()=>{
          mediaView.close();
          task(item);
          $("#editor details").open=true;
          $("#editor [name=reason]").focus();
        };
        row.append(edit);
      }
      box.append(row);
    }
  }
  if (!targets.length && !pending.size) {
    box.insertAdjacentHTML("beforeend",'<p class="note">暂无待跟进、到期或阻塞事项。编辑事项时可设置下次跟进日期。</p>');
  }
}

function portraitSummary(p) {
  const lines = ["【用户画像 · " + p.name + "】", p.summary];
  for (const fact of p.facts) {
    const row = fact.sources[0];
    lines.push(fact.label + "（" + stamp(row.time) + (row.voice ? "，语音转写待核对" : "") + "）" + row.text);
  }
  if (p.recent.length) lines.push("最近提及 · " + p.recent[0].text);
  if (p.tips.length) lines.push("沟通建议 · " + p.tips.join(""));
  return lines.join("\n");
}

function resumePortrait() {
  try {
    const raw = sessionStorage.getItem("openPortrait");
    sessionStorage.removeItem("openPortrait");
    if (!raw) return null;
    const saved = JSON.parse(raw);
    if (saved.scope === data.state.replyScope && find(saved.session) &&
        typeof saved.member === "string" && Date.now() - saved.at >= 0 && Date.now() - saved.at < 86400000)
      return saved;
  } catch { /* Storage can be disabled. */ }
  return null;
}

function openPortrait(session, selectedMember = "") {
  const s = find(session);
  if (!s) return toast("请先选择会话");
  const box = panel("用户画像 · " + title(s)), replyScope = data.state.replyScope;
  box.classList.add("portrait");
  mediaView.addEventListener("close", () => {
    try { sessionStorage.removeItem("openPortrait"); } catch { /* Optional state. */ }
  }, {once:true});
  const source = r =>
    '<div class="portrait-source"><small>' + stamp(r.time) +
    (r.voice ? " · 语音转写待核对" : "") + (r.topic ? " · " + esc(r.topic) : "") +
    '</small><p>' + esc(r.text) + '</p></div>';
  const meter = (label, count, total) =>
    '<div class="portrait-meter"><span>' + esc(label) + '</span><progress value="' + count +
    '" max="' + total + '"></progress><b>' + count + ' 条</b></div>';
  async function load(member = "") {
    box.textContent = "正在本机分析全部聊天记录…";
    box.setAttribute("aria-busy", "true");
    try {
      const p = await api("portrait", {session, member, replyScope});
      if (!box.isConnected || !mediaView.open || data?.state.replyScope !== replyScope) return;
      try {
        sessionStorage.setItem("openPortrait", JSON.stringify({
          session, scope: replyScope, member: p.selected, at: Date.now()
        }));
      } catch { /* Neither the profile nor the original messages are persisted here. */ }
      const metrics = [[p.messages,"个人发言"],[p.days,"活跃天数"],[p.readable,"可分析正文"],[p.questions,"含提问"]];
      box.innerHTML =
        (p.group ? '<label>群成员<select class="portrait-person" aria-label="选择群成员"></select></label>' : "") +
        '<div class="portrait-title"><b>' + esc(p.name) + '</b><small>' +
        stamp(p.first).slice(0,10) + ' 至 ' + stamp(p.last).slice(0,10) + '</small></div>' +
        '<div class="portrait-stats">' + metrics.map(([count, label]) =>
          '<div><b>' + count + '</b><small>' + label + '</small></div>').join("") + '</div>' +
        '<p class="portrait-summary">' + esc(p.summary) + '</p>' +
        '<small>本机会话共 ' + p.scanned + ' 条记录，仅分析此人的发言。含 ' + p.voices +
        ' 条语音转写，已排除 ' + p.withheld + ' 条可能含敏感信息的正文。</small>' +
        '<div class="row portrait-actions"><button type="button" class="portrait-copy">复制摘要</button>' +
        '<button type="button" class="portrait-append">追加到客户背景</button>' +
        '<button type="button" class="portrait-reload">重新分析</button></div>' +
        (p.facts.length ? '<h3>对方提到的信息</h3>' + p.facts.map(f =>
          '<details class="portrait-fact" open><summary>' + esc(f.label) + '</summary>' +
          f.sources.map(source).join("") + '</details>').join("") : "") +
        (p.topics.length ? '<h3>关注话题</h3><small>按匹配消息数统计，一条可涉及多个话题。展开核对原话节选。</small>' +
          p.topics.map(t => '<details><summary>' + meter(t.label,t.count,p.readable) + '</summary>' +
            t.sources.map(source).join("") + '</details>').join("") : "") +
        (p.tips.length ? '<h3>沟通建议 · 待核对</h3><ul>' +
          p.tips.map(t => '<li>' + esc(t) + '</li>').join("") + '</ul>' : "") +
        (p.recent.length ? '<h3>近期提及</h3>' + p.recent.map(source).join("") : "") +
        '<h3>沟通方式</h3><p>' + Object.entries(p.formats).map(([label,n]) =>
          esc(label) + " " + n + " 条").join(" · ") + '</p>' +
        '<h3>发言时段 · 本机时间</h3>' +
        Object.entries(p.hours).map(([label,n]) => meter(label,n,p.messages)).join("");
      if (p.group) {
        const picker = box.querySelector(".portrait-person");
        for (const m of p.members) {
          picker.add(new Option(m.name + " · " + m.count + " 条 · " + m.id, m.id));
        }
        picker.value = p.selected;
        picker.onchange = () => load(picker.value);
      }
      box.querySelector(".portrait-reload").onclick = () => load(p.selected);
      const copy = box.querySelector(".portrait-copy");
      copy.onclick = async () => {
        try {
          await navigator.clipboard.writeText(portraitSummary(p));
          copy.textContent = "已复制";
        } catch { copy.textContent = "复制失败"; }
      };
      const append = box.querySelector(".portrait-append");
      if (p.group) append.textContent = "追加到群档案草稿";
      append.onclick = () => {
        const form = $("#editor");
        if ($("#modal").open && (form.elements.session?.value !== session || !form.elements.notes)) return;
        if (!$("#modal").open) clientForm(session);
        const input = form.elements.notes;
        const block = portraitSummary(p);
        const updated = [input.value,block].filter(Boolean).join("\n\n");
        if (input.value.includes(block)) { append.textContent = "档案已有此摘要"; return; }
        if (updated.length > input.maxLength) { append.textContent = "超出长度，请复制后精简"; return; }
        input.value = updated;
        mediaView.close();
        input.focus();
        toast("已追加至客户背景，请核对后再保存");
      };
      box.scrollTop = 0;
    } catch (error) {
      if (box.isConnected) box.textContent = error.message || "暂时无法生成画像";
    } finally {
      box.removeAttribute("aria-busy");
    }
  }
  return load(selectedMember);
}
