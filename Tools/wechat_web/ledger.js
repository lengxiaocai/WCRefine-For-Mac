"use strict";
const taskStates = ["待确认", "待处理", "进行中", "待验收", "已完成", "已归档"];
const kinds = ["跟进", "需求", "需求变更", "故障", "交付", "回访", "其他"];
const labels = {title:"标题",category:"类别",status:"状态",due:"截止日期",detail:"跟进记录",
  project:"项目",assignee:"负责人",priority:"优先级",milestone:"里程碑",acceptance:"验收标准"};
const ledgerFilters = {project:"", session:"", category:"", late:false};
const client = id => Object.hasOwn(data.clients, id) ? data.clients[id] : {};
const customer = id => find(id) ? title(find(id)) : id;
const overdue = t => todo(t) && t.status !== "待确认" && t.due && t.due < today();
const moment = t => new Date(t * 1000).toLocaleString("sv-SE");
function ledgerHeader() {
  return '<div class="actions">' + btn("portfolio","项目总览","ledger") + btn("daily","今日简报","reports") +
    btn("extract","提取需求","spark") + btn("add","新增事项","add",'class="main"') + "</div>";
}
function ledgerBar() {
  const pick = (k, label, values) =>
    '<select data-ledger="'+ k +'" aria-label="'+ label +'"><option value="">全部'+label+'</option>' +
    values.map(v => '<option value="'+esc(v)+'"'+ selected(v,ledgerFilters[k]) +'>'+
      esc(k === "session" ? customer(v)+" · "+v : v)+'</option>').join("") + '</select>';
  const unique = k => [...new Set([...data.tasks.map(t=>t[k]),ledgerFilters[k]].filter(Boolean))].sort();
  return '<div class="ledger-tools">' + pick("project","项目", unique("project")) +
    pick("session","客户", unique("session")) + pick("category","类别",kinds) +
    check("overdue","仅逾期", ledgerFilters.late) + '<span id="progress"></span></div>';
}
function ledgerRows(items) {
  const scoped = items.filter(t => ["project","session","category"].every(k=> !ledgerFilters[k] || t[k]===ledgerFilters[k]));
  const active = scoped.filter(t => t.status!=="已归档");
  const done = active.filter(t=>t.status==="已完成").length;
  const late = active.filter(overdue).length;
  $("#progress").innerHTML = '<progress aria-label="完成进度" max="'+(active.length||1)+'" value="'+done+'"></progress>'+
    ' 已完成 '+done+' / '+active.length+' · 待确认 '+active.filter(t=>t.status==="待确认").length+
    ' · <b class="'+(late?"danger":"")+'">逾期 '+late+'</b>';
  return ledgerFilters.late ? scoped.filter(overdue) : scoped;
}
function ledgerMeta(t) {
  return '<div class="taskmeta"><b>#'+t.id+'</b> · '+esc(t.project || "未分配项目")+
    (t.milestone ? " / "+esc(t.milestone):"")+" · "+esc(t.assignee || "未指派")+
    ' · <b class="'+(["紧急","高"].includes(t.priority)?"danger":"")+'">'+esc(t.priority)+'</b>'+
    (t.requested ? " · 提出于 "+moment(t.requested) : t.created ? " · 登记于 "+moment(t.created) : "")+
    (t.parent ? " · 已合入 #"+t.parent : "")+"</div>"+
    (t.acceptance ? "<p>验收标准 · "+esc(t.acceptance)+"</p>" : "");
}
function ledgerActions(t, attr) {
  return btn("timeline","时间线 · "+t.version,"",attr) +
    (t.category==="需求变更" && t.status==="待确认" ? btn("mergeChange","合入需求","",attr) : "")+
    (find(t.session) && !t.parent ? btn("edit","编辑","",attr) : "");
}
function task(t = {}, message, change) {
  const id = t.session || (page==="ledger" && ledgerFilters.session) || sid;
  if (!id || !find(id)) return toast("请先选择有效会话");
  const lock = !!t.id || !!message;
  const project = t.project ?? ((page === "ledger" && ledgerFilters.project) || client(id).project || "");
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
    (t.id ? field("变更原因 / 本次进展","reason",change?.title,1000,2) : "")+
    (!message && !change ? '<label>实际提出或变更时间（可选）<input type="datetime-local" name="when"></label>' : ""),
    change?"确认合入":"保存事项",
    v=>{
      if(change && !Object.keys(labels).some(k=>v[k]?.trim()!==t[k]))
        throw Error("请先填写变更后的需求内容、交期或状态");
      return api(change?"applychange":"task",{...v,session:v.session || id,id:t.id,version:t.version,
      source:message?.ref || "",sender:message?.sender || "", occurred:message?.time || (v.when?Date.parse(v.when)/1000:null),
      change:change?.id,changeVersion:change?.version});
    });
  const f=$("#editor").elements;
  if(change) f.project.readOnly=true;
  if(!t.id) f.category.onchange=()=>{if(f.category.value==="需求变更") f.status.value="待确认";};
  if(!lock) f.session.onchange=()=>{f.project.value=client(f.session.value).project||"";};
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
  for(const e of events.reverse()){
    const row=document.createElement("article");
    row.className="revision";
    row.innerHTML='<b>V'+e.version+' · '+esc(e.reason)+'</b><br><small>'+
      (e.occurred ? '发生于 '+moment(e.occurred)+' · ' : '')+'记录于 '+moment(e.at)+
      (e.sender ? " · "+esc(e.sender) : "")+"</small>"+
      Object.entries(e.diff).map(([k,[a,b]])=>'<p><strong>'+esc(labels[k])+'</strong> '+
        (a!=null ? '<del>'+esc(a || "未填写")+'</del> → ' : "")+esc(b || "未填写")+"</p>").join("");
    if(e.source && find(t.session)){
      const button=document.createElement("button");
      button.textContent="查看本次原消息";
      button.onclick=()=>{mediaView.close();openChat(t.session,e.source);};
      row.append(button);
    }
    box.append(row);
  }
}
function clientForm(id) {
  const c=client(id);
  modal("客户档案",sessionSelect(id,true)+field("默认项目","project",c.project,100)+
    field("沟通偏好","preference",c.preference,500,2)+field("客户背景","notes",c.notes,2000,3)+
    check("watching","从现在起自动提取新消息中的需求和变更",c.watching)+
    '<p class="note">只处理此会话的新文字。候选事项保存在本机，确认前不改动原需求。</p>',
    "保存档案",v=>api("client",{...v,session:id,watching:!!v.watching}));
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
    ["项目进度",r.progress.map(v=>customer(v.session)+" · "+(v.project||"未分配项目")+" · 未完成 "+(v.total-v.done)+" · 已完成 "+v.done+" · 逾期 "+v.late)],
    ["到期及逾期",r.due.map(named)],["高优先级",r.important.map(named)],
    ["今日记录",r.changes.map(t=>stamp(t.at)+" · #"+t.task+" "+t.reason)],
    ["可能未回复",r.possiblyUnanswered.map(customer)],["待确认",r.review.map(named)]];
  box.textContent=sections.map(([label,items])=>label+" ("+items.length+")\n"+(items.join("\n")||"暂无")).join("\n\n")+
    "\n\n未回复按会话收发顺序估算，含群聊。"+(r.partial?"监听记录未覆盖全天。":"");
}
async function portfolio() {
  const {projects}=await api("portfolio");
  const box=panel("项目总览");
  if(!projects.length) box.textContent="还没有项目。新增事项时填写项目和版本，即可在这里跟进进度。";
  for(const p of projects) {
    const row=document.createElement("article");
    row.innerHTML='<h3>'+esc(p.project || "未分配项目")+'</h3><small>'+
      esc(customer(p.session)+" · "+p.session)+'</small><div class="project-progress">'+
      '<progress aria-label="项目完成度" value="'+p.done+'" max="'+p.total+'"></progress> '+
      p.done+" / "+p.total+" 已完成 · "+p.review+" 待确认 · "+p.late+" 逾期</div>"+
      Object.entries(p.milestones).map(([name,m])=>'<p>'+esc(name || "未指定里程碑")+
        " · "+m.done+"/"+m.total+(m.due ? " · 最晚交期 "+esc(m.due) : "")+"</p>").join("")+
      '<small>最近更新 '+moment(p.lastActivity)+(p.nextDue ? " · 最近交期 "+esc(p.nextDue) : "")+"</small>";
    if(p.project) {
      const button=document.createElement("button");
      button.textContent="查看事项";
      button.onclick=()=>{
        mediaView.close();
        Object.assign(ledgerFilters,{session:p.session,project:p.project,category:"",late:false});
        stage="全部"; filter=""; workspace();
      };
      row.append(button);
    }
    box.append(row);
  }
}
