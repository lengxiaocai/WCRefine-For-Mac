"use strict";
const deskTabs=["工作台","需求中心","Bug 中心","项目看板","排期与收支","AI 任务","统计报表","运行监控"];
let deskTab="工作台", deskRevision=0, deskData=null;
const deskButton=(label,op,value="",session="")=>btn("deskAction",esc(label),"",
  'data-op="'+op+'" data-value="'+esc(value)+'" data-session="'+esc(session)+'"');
const deskNote=text=>'<p class="note">'+esc(text)+'</p>';
const deskTime=ts=>ts?stamp(ts):"暂无";
function profileFields(c,id) {
  const modes=["仅记录","人工审核","深度处理"];
  if(!id.endsWith("@chatroom")) modes.push("智能客服");
  return '<details class="follow-plan"><summary>项目背景、合同与维护</summary>'+
    field("联系人与角色","contacts",c.contacts,500,2)+field("合同范围与历史承诺","contract",c.contract,1600,3)+
    field("当前版本","release",c.release,120)+field("运行环境（不要填写密钥）","environment",c.environment,500,2)+
    '<label>维护截止日期<input type="date" name="maintenance" value="'+esc(c.maintenance)+'"></label></details>'+
    check("watching","持续处理此会话的新消息",c.watching)+
    '<div class="row"><label>处理模式<select name="mode">'+options(modes,c.mode||"仅记录")+'</select></label>'+
    '<label>合并窗口（秒）<select name="window">'+options(["20","30","45","60"],String(c.window||30))+'</select></label></div>'+
    deskNote("仅记录会创建待确认事项。人工审核会另拟草稿。深度处理还会只读检查已绑定项目的 Git 记录。后三种模式请勿同时配对旧版自动回复。")+
    check("media","本机分析图片、视频抽帧、语音及文件，保存提取结果",c.media)+
    '<label>每日模型任务上限（0 为禁用，调用仍需单独授权）<input type="number" min="0" max="20" required name="model_limit" value="'+(c.model_limit??3)+'"></label>'+
    '<div class="faq-fields">'+field("精确匹配的问题","question",c.question,200)+field("核准的固定答复","answer",c.answer,800,3)+
    '<label>每天最多提交<input type="number" min="1" max="50" name="quota" value="'+(c.quota||10)+'"></label>'+
    check("authorizeFaq","授权该私聊自动发送上述固定答复，服务重启后继续有效",false)+
    deskNote("仅独立的新文字可自动答复，附带 [AI] 前缀。存在未关闭的 P0 或转人工事项、同一轮有附件时暂停。人工发言后暂停 15 分钟。停止持续处理即可撤销。")+'</div>';
}
function saveProfile(c,id,v) {
  if(v.watching && v.mode==="智能客服" && (!v.authorizeFaq || !v.question.trim() || !v.answer.trim()))
    throw Error("自动发送需要完整的固定问答和单独授权");
  return api("client",{...v,session:id,policyVersion:c.revision||0,window:+v.window,quota:+v.quota,
    model_limit:+v.model_limit,media:!!v.media,watching:!!v.watching,authorizeFaq:!!v.authorizeFaq});
}
function extraTicketFields(t) {
  return '<details class="follow-plan"><summary>合同范围、工时与费用</summary>'+
    '<label>范围判断<select name="scope">'+options(["","合同内","原功能故障","需求调整","新增待报价","验收后修改","客户返工","待核对"],t.scope)+'</select></label>'+
    '<div class="row">'+field("预估工时","hours",t.hours,10)+field("预估费用","fee",t.fee,14)+field("币种","currency",t.currency,3)+'</div>'+
    '<div class="row">'+field("实际工时","spent",t.spent,10)+field("实际成本","cost",t.cost,14)+'</div>'+
    '<div class="row">'+field("已报价金额","quote",t.quote,14)+field("累计实收","paid",t.paid,14)+'</div>'+
    '<small>各金额使用同一币种，只做内部登记，不会向客户发消息或收款。</small></details>'+
    '<details class="follow-plan"'+(t.category==="故障"?" open":"")+'><summary>Bug 等级与复现信息</summary>'+
    '<label>等级<select name="severity">'+options(["","P0","P1","P2","P3"],t.severity)+'</select></label>'+
    field("设备与版本","environment",t.environment,300)+field("复现步骤","steps",t.steps,1000,2)+
    field("预期结果","expected",t.expected,500,2)+field("实际结果","actual",t.actual,500,2)+'</details>';
}
function estimateLabel(t) {
  const items=[t.severity,t.scope,t.spent?"实际 "+t.spent+" 小时":"",t.hours?t.hours+" 小时":"",t.fee?"预估 "+t.currency+" "+t.fee:""].filter(Boolean);
  return items.length?'<small class="desk-meta">'+esc(items.join(" · "))+'</small>':"";
}
async function deskEvidence(t) {
  const {refs}=await api("evidence",{session:t.session,id:t.id});
  const body=panel("相关消息 · #"+t.id);
  if(!refs.length && t.source) refs.push({ref:t.source,stamp:t.requested,note:"登记来源"});
  for(const r of refs) {
    const row=document.createElement("article");
    row.textContent=deskTime(r.stamp)+" · "+(r.note||r.state)+" ";
    if(find(t.session)) {
      const b=document.createElement("button");
      b.textContent="查看原消息";
      b.onclick=()=>{mediaView.close();openChat(t.session,r.ref,t.project);};
      row.append(b);
    }
    body.append(row);
  }
}
function openDesk() {
  $("#work").innerHTML='<header class="between"><h1>'+icon("desk")+'客服中心</h1><div class="actions">'+
    btn("directory","客户档案","users")+deskButton("报表设置","schedule")+btn("nav","事项台账","ledger",'data-id="ledger"')+
    '</div></header><div class="tabs desk-tabs">'+deskTabs.map(t=>deskButton(t,"tab",t)).join("")+
    '</div><div class="scroll" id="deskBody"><small>正在读取本机队列…</small></div>';
  refreshDesk();
}
async function refreshDesk() {
  const seq=++deskRevision;
  try {
    const state=await api("desk");
    if(page!=="desk" || seq!==deskRevision)return;
    deskData=state;
    paintDesk();
  } catch (e) {
    if(page==="desk" && seq===deskRevision) toast(e.message);
  }
}
function deskCard(title,body,actions="",tone="") {
  return '<article class="desk-card '+tone+'"><h3>'+esc(title)+'</h3>'+body+
    (actions?'<div class="actions">'+actions+'</div>':"")+'</article>';
}
function deskTicket(t) {
  const name=customer(t.session)+" · "+(t.project||"未分配项目");
  return deskCard("#"+t.id+" "+t.title,'<small>'+esc(name)+" · "+esc(t.status)+" · "+esc(t.assignee||"未指派")+
    (t.due?" · "+esc(t.due):"")+'</small>'+estimateLabel(t)+
    (deskData.stats.stale.includes(t.id)?'<p class="danger">已超过 24 小时未见后续回复</p>':"")+
    (t.blocker?'<p class="danger">阻塞 · '+esc(t.blocker)+'</p>':"")+
    (t.nextstep?'<p>'+esc(t.nextstep)+'</p>':""),
    (find(t.session)&&!t.parent?deskButton("更新进展","ticket",t.id):"")+deskButton("时间线","trail",t.id)+
    (t.source?deskButton("相关消息","proof",t.id):"")+deskButton("客户记忆","memory",t.project,t.session),
    t.severity==="P0" || overdue(t)?"attention":"");
}
async function openMemory(session,project) {
  const m=await api("memory",{session,project});
  const c=deskData.profiles[session]||{};
  const body=panel(customer(session)+" · "+(project||"未分配项目")+" · 客户记忆");
  const lines=["共 "+m.total+" 项 · "+m.open+" 项未完成"];
  if ((c.project||"")===project) {
    for(const [key,label] of [["preference","偏好"],["notes","背景"],["contract","合同"],["release","版本"],["environment","环境"],["maintenance","维护截止"]])
      if(c[key])lines.push(label+" · "+c[key]);
  }
  if(m.environments.length)lines.push("工单中出现的环境 · "+m.environments.join(" / "));
  body.innerHTML=lines.map(line=>"<p>"+esc(line)+"</p>").join("")+"<small>最近 30 项记录，待确认内容需要核对</small>";
  for(const r of m.history) {
    const row=document.createElement("article"),go=document.createElement("button");
    row.textContent="#"+r.id+" "+r.title+" · "+r.status+" · "+deskTime(r.updated)+" · "+r.evidence+" 条消息 ";
    go.textContent="时间线";
    go.onclick=()=>{mediaView.close();timeline({...r,session});};
    row.append(go);
    body.append(row);
  }
}
function projectSummary(p) {
  const risk=[["critical","紧急故障"],["late","逾期"],["blocked","阻塞"],["overrun","超工时"],["unpriced","待报价"]]
    .filter(([key])=>p[key]).map(([key,label])=>label+" "+p[key]).join(" · ");
  const money=Object.entries(p.money).map(([code,w])=>'<section class="desk-cash"><b>'+esc(code)+'</b>'+
    [["estimate","预估"],["quote","报价"],["paid","已收"],["balance","报价减已收"],["cost","成本"],["net","实收减成本"]]
    .map(([key,label])=>"<span><small>"+label+"</small><br>"+esc(w[key])+"</span>").join("")+"</section>").join("");
  const deadlines=p.deadlines.slice(0,10).map(r=>'<div class="desk-due"><time class="'+(r.date<today()?"danger":"")+'">'+esc(r.date)+
    "</time><span>"+esc(r.owner||"未指派")+" · "+esc(r.title)+"</span>"+deskButton("#"+r.id,"trail",r.id)+"</div>").join("");
  const warnings=p.conflicts.slice(0,6).map(c=>'<p class="danger">'+esc(c.date+" · "+c.owner+" 同日到期 "+c.count+" 项 · 剩余估算 "+c.hours+" 小时")+"</p>").join("");
  return deskCard(customer(p.session)+" · "+(p.project||"未分配项目"),
    "<p>未完成 "+p.open+" 项 · 待确认 "+p.pending+" 项 · 实际 "+esc(p.spent)+" / 预估 "+esc(p.hours)+" 小时</p>"+
    (risk?'<p class="danger">'+risk+'</p>':"")+money+warnings+deadlines,
    deskButton("客户记忆","memory",p.project,p.session)+(find(p.session)?deskButton("客户档案","profile","",p.session):""),risk?"attention":"");
}
function statsView(s) {
  const fees=Object.entries(s.fees).map(([k,v])=>k+" "+v).join(" / ")||"暂无";
  return '<p>'+esc(Object.entries(s.categories).map(([k,n])=>k+" "+n).join(" · ")||"没有新增记录")+
    '</p><p>故障完成 '+s.closedBugs+" / "+s.bugs+' · 平均首次更新 '+(s.firstUpdateMinutes==null?"暂无":s.firstUpdateMinutes+" 分钟")+
    '</p><p>预估工时 '+esc(s.hours)+' · 预估费用 '+esc(fees)+'</p>'+
    '<p>'+ (s.activityByRevision?'本期实际工时净增 ':'实际工时 ')+esc(s.spent??"暂无")+'</p>'+
    Object.entries(s.finance||{}).map(([code,w])=>"<p>"+esc(code+(s.activityByRevision?" · 报价变动 ":" · 报价 ")+w.quote+(s.activityByRevision?" · 实收变动 ":" · 已收 ")+w.paid+(s.activityByRevision?" · 成本变动 ":" · 成本 ")+w.cost)+"</p>").join("")+
    (s.staleCount==null?"":"<p>期末超 24 小时未见回复的未完成工单 "+s.staleCount+" 项</p>")+
    '<p>估算首次回复 '+(s.firstReplyMinutes==null?"暂无":s.firstReplyMinutes+" 分钟")+" · 超 24 小时未见回复 "+(s.unanswered||0)+
    '</p><small>'+(s.activityByRevision?'首响从最初反馈计算，追问另查超时。群聊仅计已提交的指定回复或可归属的发言。收支按本期登记的累计值变动统计，包含旧工单。':'旧报表按新增工单汇总，首响按最后一条来源估算。')+'</small>';
}
function paintDesk() {
  if(!deskData || page!=="desk")return;
  const s=deskData, profiles=Object.values(s.profiles);
  const stale=new Set(s.stats.stale);
  const active=data.tasks.filter(todo);
  const alerts=active.filter(t=>stale.has(t.id)||t.blocker||t.severity==="P0"||overdue(t)||t.status==="待确认"||
     t.priority==="紧急"||t.followup&&t.followup<=today());
  const urgent=t=>t.severity==="P0"?0:stale.has(t.id)?1:overdue(t)?2:t.blocker?3:t.priority==="紧急"?4:5;
  const stats=[["处理中的客户",profiles.filter(c=>c.watching).length],["待确认",active.filter(t=>t.status==="待确认").length],
    ["未解决 Bug",active.filter(t=>t.category==="故障").length],["重试 / 待复核",(s.counts["重试"]||0)+(s.counts["待复核"]||0)]];
  const warnings=[];
  if(!data.state.pid||s.monitor.error||!s.heartbeat||s.now-s.heartbeat>90)warnings.push("监听或客服处理异常，请检查运行监控");
  if(!data.state.nativeActions.includes("send"))warnings.push("微信发送接口未连接");
  if(s.replies.some(r=>r.state==="提交结果未知"||r.state==="转人工"))warnings.push("存在需核对的自动答复，请查看运行监控");
  if(profiles.some(c=>c.watching&&(c.warning||c.audit?.problem)))warnings.push("有客户的消息记录需要复核");
  if(data.state.warning)warnings.push(data.state.warning);
  for(const b of document.querySelectorAll(".desk-tabs button")) b.classList.toggle("active",b.dataset.value===deskTab);
  const rows=[["metrics",'<div class="desk-metrics">'+stats.map(([k,n])=>'<section><small>'+k+'</small><b>'+n+'</b></section>').join("")+'</div>']];
  if(warnings.length) rows.push(["warning",deskNote(warnings.join(" · "))]);
  const start=rows.length;
  const add=(k,h)=>rows.push([k,h]);
  if(deskTab==="工作台") {
    if(!profiles.some(c=>c.watching)) add("start",deskCard("选择需要持续处理的客户",'<p>从客户档案选择会话，开启持续处理。默认只在本机记录，新事项等待确认。</p>',btn("directory","选择客户","users")));
    for(const c of profiles) if(c.maintenance && c.maintenance<=stamp(s.now+30*86400).slice(0,10))
      add("m"+c.session,deskCard(customer(c.session)+" · 维护到期 "+c.maintenance,"",deskButton("查看档案","profile","",c.session)));
    if(stale.size)add("stale",deskNote("近 30 天内超过 24 小时未观察到后续发言的未完成工单 "+stale.size+" 项，请核对是否需要回复。"));
    for(const t of alerts.sort((a,b)=>urgent(a)-urgent(b)||a.updated-b.updated)) add(t.id,deskTicket(t));
  } else if(deskTab==="需求中心"||deskTab==="Bug 中心") {
    const items=data.tasks.filter(t=>deskTab==="需求中心"?["需求","需求变更"].includes(t.category):t.category==="故障");
    for(const t of items.sort((a,b)=>Number(todo(b))-Number(todo(a))||urgent(a)-urgent(b))) add(t.id,deskTicket(t));
  } else if(deskTab==="项目看板") {
    for(const state of taskStates.slice(0,-1)){
      const items=data.tasks.filter(t=>t.status===state);
      add(state,'<section class="desk-column"><h3>'+state+' · '+items.length+'</h3>'+items.map(deskTicket).join("")+'</section>');
    }
  } else if(deskTab==="排期与收支") {
    add("hint",deskNote("按客户、项目和币种汇总累计金额。排期列出最近 10 个截止日，提示同一负责人同日多项到期或剩余估算超过 8 小时的情况。"));
    s.projects.forEach((p,i)=>add("p"+i,projectSummary(p)));
    if(!s.projects.length)add("none",deskNote("在工单里填写交期、负责人、实际工时和金额后，可在此查看汇总。"));
  } else if(deskTab==="运行监控") {
    add("health",deskCard("本机监听 · "+(data.state.pid?"运行中":"已停止"),'<p>后台检查 '+deskTime(s.heartbeat)+" · 最近扫描 "+deskTime(s.monitor.checked)+'</p><small>'+
      esc(Object.entries(s.counts).map(([k,n])=>k+" "+n).join(" · ")||"暂无消息记录")+'</small>'));
    for(const c of profiles) add("c"+c.session,deskCard(customer(c.session)+" · "+(c.watching?c.mode:"未启用"),
      '<p>待入队 '+c.backlog+" · 上次入队 "+deskTime(c.checked)+(c.hold>s.now?" · 人工接管至 "+deskTime(c.hold):"")+
      (c.watching?"</p><p>历史核对 "+(c.audit?.due===0?"排队中":deskTime(c.audit?.checked))+" · 累计补录 "+(c.audit?.recovered||0)+" 条":"")+
      '</p><p class="danger">'+esc([c.warning,c.audit?.problem].filter(Boolean).join(" · "))+'</p>',deskButton("档案","profile","",c.session)+
      (c.watching?deskButton(c.hold>s.now?"结束接管":"接管一小时","hold",c.hold>s.now?0:60,c.session):"")+
      (c.watching?deskButton("核对漏单","audit","",c.session):"")+deskButton("客户记忆","memory",c.project,c.session)+
      (c.warning?deskButton("已核对","ack","",c.session):"")));
    for(const r of s.replies) add("o"+r.seq,deskCard("固定答复 · "+r.state,'<small>'+esc(customer(r.session))+' · #'+r.task+" · "+deskTime(r.created)+" · 提交不代表送达</small>"));
    const seen=new Set();
    for(const r of [...s.issues,...s.inbox]) {
      if(seen.has(r.seq))continue;
      seen.add(r.seq);
      add("i"+r.seq,deskCard(customer(r.session)+" · "+r.state,'<small>'+deskTime(r.stamp)+" · "+esc(r.note)+" · 失败 "+r.attempts+' 次</small>',
        (r.state==="待复核"?deskButton("重新读取","retrycase",r.seq,r.session):"")+(r.task?deskButton("工单 #"+r.task,"trail",r.task):"")));
    }
  } else if(deskTab==="AI 任务") {
    add("usage",deskNote("今日已登记 "+s.usage.reduce((n,u)=>n+u.jobs,0)+" 个模型任务。默认每日 3 个，按授权任务计数。输入字节数不代表实际扣费。"));
    for(const u of s.usage)add("usage"+u.session,deskCard(customer(u.session),"<p>今日 "+u.jobs+" / "+(s.profiles[u.session]?.model_limit??3)+" 个 · 失败 "+u.failures+" 个 · 单次提示词累计 "+u.bytes+" 字节</p>"));
    for(const r of s.jobs) add(r.id,deskCard("#"+r.task+" · "+r.kind+" · "+r.state,'<small>'+esc(customer(r.session))+
      " · V"+r.version+" · "+deskTime(r.updated)+" · "+esc(r.provider||"本机")+'</small><p>'+esc(r.result)+'</p>',
      deskButton("时间线","trail",r.task)+(!r.provider&&["失败","需复核"].includes(r.state)?deskButton("重试","retryjob",r.id,r.session):"")));
  } else {
    add("stats",deskCard("近 30 天 · 新增 "+s.stats.opened+" 项",statsView(s.stats)+
      '<small>新增按建单时间统计，首次更新指第一次修改工单。定时报表'+(s.hour<0?"未启用":"每天 "+s.hour+" 时生成")+'</small>'));
    s.stats.workloads.forEach((w,i)=>add("work"+i,deskCard(customer(w.session)+" · "+(w.project||"未分配项目"),
       '<p>近 30 天 · '+w.count+" 项 · "+w.changes+" 次变更 · 预估 "+esc(w.hours)+" 小时</p>")));
    for(const r of s.reports)add(r.period+r.day,deskCard(r.period+" · "+r.summary.from+" 至 "+r.summary.through,statsView(r.summary)));
  }
  if(rows.length===start)add("empty",deskNote("当前没有需要处理的记录。"));
  const box=$("#deskBody");
  box.classList.toggle("board",deskTab==="项目看板");
  syncRows(box,rows);
}
async function deskAction(b) {
  const {op,value,session}=b.dataset;
  if(!deskData) return toast("正在读取客服数据，请稍后重试");
  const item=data.tasks.find(t=>t.id===+value);
  if(op==="tab"){deskTab=value; $("#deskBody").scrollTop=0; return paintDesk();}
  if(op==="memory")return openMemory(session,value);
  if(op==="ticket")return task(item);
  if(op==="trail")return timeline(item);
  if(op==="proof")return deskEvidence(item);
  if(op==="profile")return clientForm(session);
  if(op==="schedule") {
    modal("定时报表",'<label>本机生成时间<select name="hour"><option value="-1">关闭</option>'+
      Array.from({length:24},(_,i)=>'<option value="'+i+'"'+selected(i,deskData.hour)+'>'+i+':00</option>').join("")+
      '</select></label>'+deskNote("按本机时间统计上一日，周一和每月 1 日另生成上一周和上一月报表。保存在本机，不自动发送。"),
      "保存",v=>api("schedule",{hour:+v.hour}));
    return;
  }
  await api(op==="hold"?"takeover":op,{session,id:+value,seq:+value,minutes:+value});
  if(op==="audit")toast("已安排核对，只补录，不发送");
  await reload();
  await refreshDesk();
}
setInterval(()=>{if(page==="desk"&&!document.hidden&&!paused()&&!updating)refreshDesk();},30000);
