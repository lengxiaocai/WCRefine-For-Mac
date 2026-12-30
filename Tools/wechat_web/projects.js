"use strict";

const projectKey = (session, project) => JSON.stringify([session, project]);
const projectPhases = ["筹备中", "进行中", "待验收", "已交付", "已暂停", "已归档"];
const tracking = { key: "", session: "", scope: "全部项目", week: null };
const taskView = { key:"", milestone:null, status:"全部事项" };
const taskScopes = {
  全部事项: () => true,
  未完成: t => todo(t),
  有风险: t => taskRisk(t),
  到期跟进: t => needsFollowup(t),
  ...Object.fromEntries(taskStates.filter(s=>s!=="已归档").map(s=>[s,t=>t.status===s])),
};
const needsFollowup = t => todo(t) && t.followup && t.followup <= today();
const taskRisk = t => todo(t) && (t.blocker || overdue(t) || t.severity === "P0");
const dueDate = t => todo(t) && t.status !== "待确认" && t.due;
const projectRisk = p => p.late || p.tasks.some(taskRisk);
function compareTasks(a,b) {
  const rank=t=>!todo(t)?9:t.severity==="P0"?0:t.blocker?1:overdue(t)?2:needsFollowup(t)?3:
    dueDate(t)===today()?4:t.priority==="紧急"?5:t.status==="待验收"?6:t.status==="待确认"?7:8;
  const when=t=>[dueDate(t),t.followup].filter(Boolean).sort()[0] || "9999";
  return rank(a)-rank(b) || when(a).localeCompare(when(b)) || b.updated-a.updated;
}
function taskAttention(t) {
  return [t.severity==="P0" && "P0", t.blocker && "阻塞 · "+t.blocker,
    dueDate(t) && (overdue(t)?"已逾期 ":t.due===today()?"今天交付 ":"截止 ")+t.due,
    t.followup && t.followup+" 跟进"].filter(Boolean).join(" · ");
}
const projectScopes = {
  全部项目: () => true,
  风险项目: projectRisk,
  到期跟进: p => p.tasks.some(needsFollowup),
  待验收: p => p.plan?.phase === "待验收" || p.tasks.some(t => t.status === "待验收"),
};

function projectGroups() {
  const groups = new Map();
  function group({session, project}) {
    const key = projectKey(session, project);
    if (!groups.has(key)) groups.set(key, {key, session, project, tasks: []});
    return groups.get(key);
  }
  for (const t of data.tasks) group(t).tasks.push(t);
  for (const plan of data.plans) group(plan).plan = plan;
  for (const c of Object.values(data.clients)) if (c.project) group(c);
  return [...groups.values()];
}

function projectSummaryRow(p, day) {
  const active = p.tasks.filter(t => t.status !== "已归档" && t.status !== "待确认");
  p.done = active.filter(t => t.status === "已完成").length;
  p.total = active.length;
  p.review = p.tasks.filter(t => t.status === "待确认").length;
  p.updated = Math.max(p.tasks[0]?.updated || 0, p.plan?.updated || 0);
  p.target = p.plan?.target && !["已交付","已归档"].includes(p.plan.phase) ? p.plan.target : "";
  p.late = p.target && p.target < day;
  p.next = active.map(dueDate).filter(d => d && d >= day).sort()[0];
  return p;
}

function projectLink(p, subline) {
  return btn("openProject",'<span class="grow"><b class="cut">'+esc(p.project || "未分配项目")+
    '</b><small class="cut">'+esc(subline)+'</small></span>',"projects",
    'class="detailitem project-link" data-session="'+esc(p.session)+'" data-project="'+esc(p.project)+'"');
}

function inspectorProjects(session) {
  const day=today();
  const groups=projectGroups().filter(p=>p.session===session).map(p=>projectSummaryRow(p,day))
    .sort(compareProjects);
  const rows=groups.slice(0,3).map(p=>projectLink(p,[
    projectRisk(p)?"有风险":p.plan?.phase, p.total && p.done+"/"+p.total+" 完成",
    p.review && p.review+" 待确认", p.target?"目标 "+p.target:p.next && "交付 "+p.next
  ].filter(Boolean).join(" · ") || "暂无已确认事项")).join("");
  return '<div class="detailblock"><div class="between"><h3>项目跟踪 <small>'+groups.length+
    '</small></h3>'+quickButton("sessionPlan","新建本会话项目","add")+'</div>'+rows+
    (groups.length ? btn("sessionProjects","查看本会话项目","","class=project-all") :
      '<p>暂无项目，可点右上角加号建立计划。</p>')+'</div>';
}

const compareProjects=(a,b)=>Number(!!projectRisk(b))-Number(!!projectRisk(a)) || b.updated-a.updated;

function openProjects(session="", project="") {
  taskView.key="";
  Object.assign(tracking, {session, key:projectKey(session,project || ""), scope:"全部项目", week:null});
  show("projects");
}

const projectButton = (op,label,symbol="",attrs="") =>
  btn("projectAction", label, symbol, 'data-op="'+op+'" '+attrs);

function projectWorkspace() {
  $("#work").innerHTML =
    '<header class="between project-header"><h1>'+icon("projects")+'项目跟踪 <small id="projectCount"></small></h1><div class="actions">'+
    btn("directory","客户档案","users")+projectButton("week","交付周历","calendar")+btn("agenda","跟进日程","list")+
    projectButton("new","新建项目","add",'class="main"')+'</div></header>'+
    '<div class="bar"><label class="find">'+icon("search",16)+
    '<input id="projectSearch" type="search" aria-label="搜索项目" placeholder="搜索客户、项目、负责人或事项"></label>'+
    '<div class="tabs" id="projectStats"></div><div id="projectSession"></div></div>'+
    '<div class="scroll" id="projectScroll"><div id="projectContent"></div></div>';
  $("#projectSearch").oninput=renderProjects;
  $("#projectContent").onchange=e=>{
    if(e.target.id==="projectPicker") {
      tracking.key=e.target.value;
      renderProjects();
      $("#projectPicker")?.focus({preventScroll:true});
      $("#projectScroll").scrollTop=0;
      return;
    }
    if(e.target.id!=="projectTaskFilter") return;
    taskView.status=e.target.value;
    renderProjects();
    $("#projectTaskFilter")?.focus({preventScroll:true});
  };
  renderProjects();
}

function projectCard(p) {
  const risks=p.tasks.filter(taskRisk).length;
  const flag=p.late?"项目逾期":risks?risks+" 项风险":p.plan?.phase || (p.review?"待确认":"");
  return projectButton("select",
    '<div class="between"><b>'+esc(p.project || "未分配项目")+'</b>'+
    (flag?'<span class="badge '+(projectRisk(p)?"danger":"")+'">'+esc(flag)+'</span>':"")+
    '</div><small>'+esc(customer(p.session))+'</small>'+
    '<div class="project-progress">'+(p.total?'<progress aria-label="事项完成进度" value="'+p.done+
    '" max="'+p.total+'"></progress> '+p.done+' / '+p.total+' 已完成':"暂无已确认事项")+
    '</div><small>'+(p.next?"下次交付 "+esc(p.next):p.target?"项目目标 "+esc(p.target):"暂无后续交期")+
    (p.review?" · "+p.review+" 待确认":"")+'</small>',"",
    'class="project-card person '+(p.key===tracking.key?"active":"")+'" data-key="'+esc(p.key)+'" aria-pressed="'+(p.key===tracking.key)+'"');
}

function projectPicker(groups,current) {
  return '<div class="project-picker"><select id="projectPicker" aria-label="切换项目">'+
    groups.map(p=>'<option value="'+esc(p.key)+'"'+selected(p.key,current.key)+'>'+
      esc([p.project||"未分配项目",customer(p.session),projectRisk(p)&&"风险",p.session].filter(Boolean).join(" · "))+
      '</option>').join("")+'</select><small>'+(current.total?current.done+" / "+current.total+" 完成":"暂无进度")+
    '</small></div>';
}

function projectMilestones(tasks) {
  const groups=new Map();
  for(const t of [...tasks].sort((a,b)=>a.id-b.id)) {
    if (["待确认","已归档"].includes(t.status)) continue;
    if (!groups.has(t.milestone)) groups.set(t.milestone,[]);
    groups.get(t.milestone).push(t);
  }
  return [...groups].map(([name,items])=>{
    const completed=items.filter(t=>t.status==="已完成").length;
    const dates=items.map(dueDate).filter(Boolean).sort();
    return projectButton("milestone",'<b>'+
      esc(name || "未指定里程碑")+'</b><small>'+completed+' / '+items.length+' 完成'+
      (dates.length?" · 最晚 "+esc(dates.at(-1)):"")+'</small>',"",
      'data-name="'+esc(name)+'" aria-pressed="'+(taskView.milestone===name)+'" class="'+
      (items.some(taskRisk)?"at-risk":completed===items.length?"finished":"")+'"');
  }).join("");
}

function projectDetail(p) {
  const canEdit=find(p.session), plan=p.plan;
  const items=p.tasks.filter(t=>t.status!=="已归档").sort(compareTasks);
  const next=items.find(todo), archived=p.tasks.length-items.length;
  if(taskView.key!==p.key) Object.assign(taskView,{key:p.key,milestone:null,status:"全部事项"});
  if(!items.some(t=>t.status!=="待确认" && t.milestone===taskView.milestone)) taskView.milestone=null;
  const byVersion=items.filter(t=>taskView.milestone===null || t.milestone===taskView.milestone);
  const shown=byVersion.filter(taskScopes[taskView.status]);
  const filtered=taskView.milestone!==null || taskView.status!=="全部事项";
  const milestones=projectMilestones(items);
  return '<div class="project-detail"><div class="between"><h2>'+esc(p.project || "未分配项目")+'</h2>'+
    '<div class="actions">'+(canEdit?quickButton("projectChat","打开会话","chat"):"")+projectButton("brief","进展简报","reports")+
    (canEdit && p.project?projectButton("edit",plan?"编辑计划":"补充计划","edit"):"")+'</div></div>'+
    '<small>'+esc(customer(p.session)+" · "+p.session)+(p.updated?" · 更新于 "+stamp(p.updated):"")+'</small>'+
    (plan?'<div class="project-plan"><b>'+esc(plan.phase)+'</b> · '+esc(plan.lead || "未指派负责人")+
      (plan.target?' · <span class="'+(p.late?"danger":"")+'">目标日期 '+esc(plan.target)+(p.late?" 已逾期":"")+'</span>':"")+
      (plan.goal?'<p>'+esc(plan.goal)+'</p>':"")+'</div>':"")+
    '<div class="project-actions">'+
    (canEdit?projectButton("add","新增事项","add",'class="main"'):"<small>会话不可用，保留记录只读</small>")+
    projectButton("records","查看事项")+projectButton("journal","项目时间线")+
    projectButton("agenda","本项目日程")+'</div>'+
    (next?'<div class="project-next between '+(taskRisk(next)?"at-risk":"")+'"><div class="grow"><b>优先处理 · #'+
      next.id+' '+esc(next.title)+'</b><p>'+esc([next.assignee||"未指派",taskAttention(next), next.nextstep]
        .filter(Boolean).join(" · "))+'</p></div>'+
      (canEdit?projectButton("task","跟进","",'data-id="'+next.id+'"'):"")+'</div>':"")+
    (milestones?'<h3>里程碑 <small>仅统计已确认事项 · 点击筛选</small></h3><div class="project-milestones">'+milestones+'</div>':"")+
    '<div class="between project-task-head"><h3>项目事项 <small>'+(filtered?shown.length+' / ':"")+items.length+' 在册 · '+archived+' 归档</small></h3>'+
    (items.length?'<div class="actions">'+(filtered?projectButton("resetTasks","重置"):"")+
      '<select id="projectTaskFilter" aria-label="筛选项目事项">'+Object.entries(taskScopes).map(([label,test])=>
        '<option value="'+label+'"'+selected(label,taskView.status)+'>'+label+' · '+byVersion.filter(test).length+'</option>').join("")+
        '</select></div>':"")+'</div>'+
    (shown.map(t=>{
      const meta=[t.assignee||"未指派",t.milestone, t.due && (t.status==="待确认"?"交期待核对 ":overdue(t)?"已逾期 ":"截止 ")+t.due,
        todo(t)&&t.followup&&t.followup+" 跟进",todo(t)&&t.blocker&&"阻塞 · "+t.blocker,t.severity].filter(Boolean);
      return '<div class="project-task"><div class="grow"><b class="'+(taskRisk(t)?"danger":"")+'">'+
        esc(t.status)+' · #'+t.id+' '+esc(t.title)+'</b><small>'+esc(meta.join(" · "))+'</small>'+
        (todo(t)&&t.nextstep?'<p>下一步 · '+esc(t.nextstep)+'</p>':"")+'</div>'+
        '<div class="actions">'+(t.source && canEdit?btn("deskEvidence","相关消息","",'data-id="'+t.id+'"'):"")+
        (canEdit && !t.parent?projectButton("task","更新进展","",'data-id="'+t.id+'"'):
          btn("timeline","时间线","",'data-id="'+t.id+'"'))+'</div></div>';
    }).join("") || '<p class="note">'+(filtered?"当前筛选下没有事项，可重置筛选。":"暂无在册事项。可新增第一条需求，或在事项台账里为已有事项指定项目。")+'</p>')+'</div>';
}

function projectBrief(p) {
  const pending=p.tasks.filter(todo).sort(compareTasks);
  const lines=[
    (p.project || "未分配项目")+" · "+today()+" 进展简报",
    [p.plan?.phase,p.plan?.lead && "负责人 "+p.plan.lead,p.target && "目标 "+p.target+(p.late?"（已逾期）":"")].filter(Boolean).join(" · "),
    "已确认事项完成 "+p.done+"/"+p.total+"，待确认 "+p.review+"，风险事项 "+pending.filter(taskRisk).length,
  ].filter(Boolean);
  if(pending.length) lines.push("", "待推进");
  for(const t of pending) {
    lines.push("• "+[t.title,t.status,t.assignee,taskAttention(t),t.nextstep && "下一步 "+t.nextstep].filter(Boolean).join(" · "));
  }
  const box=panel("项目进展简报");
  box.innerHTML='<p></p><textarea aria-label="简报内容" rows="12"></textarea>'+
    '<small>按整个项目汇总，不受事项筛选影响。复制前请核对阻塞原因和内部安排。</small>'+
    '<div class="actions"><button type="button" class="main">复制简报</button></div>';
  box.querySelector("p").textContent=customer(p.session)+" · "+p.session;
  const text=box.querySelector("textarea"), copy=box.querySelector("button");
  text.value=lines.join("\n");
  text.oninput=()=>copy.textContent="复制简报";
  copy.onclick=async ()=>{
    try {
      await navigator.clipboard.writeText(text.value);
      copy.textContent="已复制";
    } catch {
      text.select();
      copy.textContent="请手动复制";
    }
  };
}

function calendarDay(offset) {
  const d=new Date();
  d.setHours(12,0,0,0);
  d.setDate(d.getDate()+offset);
  return d.toLocaleDateString("sv-SE");
}

function projectWeek(groups) {
  const offset=tracking.week;
  const days=Array.from({length:7},(_,i)=>calendarDay(offset+i));
  const events=new Map(days.map(day=>[day,[]]));
  for (const p of groups) {
    const add=(day,kind,t)=>events.get(day)?.push(projectButton(t?"task":"select",
      '<b>'+kind+'</b>'+esc(p.project || "未分配项目")+'<small>'+esc(customer(p.session))+
      (t?" · "+esc(t.title):"")+'</small>',"", 'class="'+(!t?"target":kind==="跟进"?"follow":"due")+'" data-key="'+esc(p.key)+'"'+(t?' data-id="'+t.id+'"':"")));
    add(p.target,"项目目标");
    for(const t of p.tasks.filter(todo)){
      add(t.followup,"跟进",t);
      add(dueDate(t),"交付",t);
    }
  }
  return '<div class="between project-week-head"><h2>'+days[0]+' — '+days[6]+'</h2><div class="actions">'+
    projectButton("prev","前七天")+projectButton("today","今天")+projectButton("next","后七天")+'</div></div>'+
    '<div class="project-week">'+days.map(day=>'<div class="'+(day===today()?"today":"")+'"><h3>'+day.slice(5)+' 周'+
      "日一二三四五六"[new Date(day+"T12:00").getDay()]+'</h3>'+(events.get(day).join("")||'<small>暂无安排</small>')+'</div>').join("")+'</div>';
}

function renderProjects() {
  const terms=searchTerms($("#projectSearch").value), day=today();
  const groups=projectGroups().filter(p=>!tracking.session || p.session===tracking.session)
    .filter(p=>{
      if(!terms.length) return true;
      const fields=[p.project||"未分配项目",customer(p.session),p.session,p.plan?.lead,p.plan?.goal,p.plan?.phase,p.plan?.target];
      return matchesTerms(terms,fields) || p.tasks.some(t=>matchesTerms(terms,[...fields,...taskFields(t)],t.id));
    })
    .map(p=>projectSummaryRow(p,day))
    .sort(compareProjects);
  setMarkup($("#projectSession"),tracking.session ?
    projectButton("clear",esc(customer(tracking.session))+" · 显示全部会话","close"):"");
  setMarkup($("#projectStats"),Object.entries(projectScopes).map(([label,test])=>
    projectButton("scope",label+" "+groups.filter(test).length,"",
      'class="'+(tracking.scope===label?"active":"")+'" data-scope="'+label+'" aria-pressed="'+(tracking.scope===label)+'"')).join(""));
  const visible=groups.filter(projectScopes[tracking.scope]);
  $("#projectCount").textContent=visible.length;
  const current=visible.find(p=>p.key===tracking.key)||visible[0];
  const week=tracking.week!==null;
  const toggle=$("#work [data-op=week]");
  $("#work [data-do=agenda]").lastChild.textContent=tracking.session?"会话日程":"全部日程";
  toggle.lastChild.textContent=week?"项目总览":"交付周历";
  const content=$("#projectContent");
  if(!current) {
    const filtered=terms.length || tracking.scope!=="全部项目" || tracking.session;
    setMarkup(content,'<div class="empty">'+icon("projects",36)+'<h3>'+
      (filtered?"没有符合条件的项目":"从第一个客户项目开始")+'</h3><p>'+
      (filtered?"可清除筛选，或在当前会话下新建项目。":"选择关联会话，写下交付目标，再添加需求、故障和验收事项。")+
      '</p><div class="project-actions">'+(filtered?projectButton("clear","清除筛选"):
        projectButton("new","建立第一个项目","add",'class="main"'))+'</div></div>');
    return;
  }
  tracking.key=current.key;
  if(week) return setMarkup(content,projectWeek(visible));
  const list=$(".project-list");
  const top=list?.scrollTop||0, left=list?.scrollLeft||0;
  const changed=setMarkup(content,'<div class="project-split">'+projectPicker(visible,current)+'<div class="project-list">'+
    visible.map(projectCard).join("")+'</div>'+projectDetail(current)+'</div>');
  if(changed){
    $(".project-list").scrollTo(left,top);
    const active=$(".project-card.active");
    // Respect the list's scroll padding so the selected card keeps its focus ring.
    if(active.offsetWidth) active.scrollIntoView({block:"nearest",inline:"nearest",container:"nearest"});
  }
}

function editPlan(p, fromSession="", returnToDirectory=false) {
  const scoped=page==="projects" && tracking.session;
  const session=fromSession || p?.session || scoped || sid, plan=p?.plan;
  if(!find(session))return toast("请先选择有效会话");
  let saved=false;
  modal(plan?"编辑项目计划":"建立项目计划",sessionSelect(session,!!(fromSession || p || scoped))+
    field("项目名称","project",p?.project,100,0,true)+
    '<div class="row">'+field("项目负责人","lead",plan?.lead,80)+
    '<label>项目阶段<select name="phase">'+options(projectPhases,plan?.phase || "筹备中")+'</select></label></div>'+
    '<label>目标日期<input type="date" name="target" value="'+esc(plan?.target)+'"></label>'+
    field("交付目标","goal",plan?.goal,1000,3)+
    (plan?field("本次进展 / 调整原因","reason","",500,2):"")+
    '<small>项目按会话和名称关联已有事项。只保存本机计划，不改变客户默认项目或自动客服设置。</small>',
    "保存计划",async v=>{
      const result=await api("plan",{...v,session:v.session||session,version:plan?.version||0});
      saved=true;
      if(fromSession || page!=="projects") {
        // show() selects a card synchronously, before the modal refreshes the overview.
        data.plans.push(result.plan);
        openProjects(result.plan.session,result.plan.project);
      } else if(page==="projects"){
        tracking.key=projectKey(result.plan.session,result.plan.project);
        if(tracking.session)tracking.session=result.plan.session;
        tracking.scope="全部项目";
        tracking.week=null;
        $("#projectSearch").value="";
      }
    });
  $("#editor").elements.project.readOnly=!!p;
  if(fromSession) {
    if(returnToDirectory) $("#modal").addEventListener("close",()=>{
      if(!saved && data && !paused() && directoryReturn?.account===data.state.replyScope) clientDirectory();
    },{once:true});
    $("#editor").elements.project.focus();
  }
}

function projectAction(b) {
  const {op,key,scope,id}=b.dataset;
  const p=projectGroups().find(g=>g.key===(key || tracking.key));
  if(op==="new")return editPlan();
  if(op==="clear"){
    tracking.session="";
    tracking.scope="全部项目";
    $("#projectSearch").value="";
  }
  if(op==="scope")tracking.scope=scope;
  if(op==="week")tracking.week=tracking.week===null?0:null;
  if(op==="today")tracking.week=0;
  if(op==="prev")tracking.week-=7;
  if(op==="next")tracking.week+=7;
  if(p){
    if(op==="brief") return projectBrief(projectSummaryRow(p,today()));
    if(op==="milestone") taskView.milestone=taskView.milestone===b.dataset.name?null:b.dataset.name;
    if(op==="resetTasks") taskView.key="";
    if(op==="edit")return editPlan(p);
    if(op==="select"){tracking.key=p.key;tracking.week=null;}
    if(op==="add")return task({session:p.session,project:p.project,milestone:taskView.milestone||""});
    if(op==="journal")return projectJournal(p,b);
    const selection={session:p.session,project:p.project||null};
    if(op==="agenda")return showAgenda(selection);
    if(op==="records"){
      show("ledger");
      Object.assign(ledgerFilters,selection);
      records();
      return;
    }
    if(op==="task"){
      const t=p.tasks.find(t=>t.id===+id);
      if(!t)return toast("事项已变化，请刷新");
      if(!find(t.session)||t.parent)return timeline(t);
      task(t);
      $("#editor .follow-plan").open=true;
      return;
    }
  }
  renderProjects();
  if(op==="milestone") Array.from(document.querySelectorAll(".project-milestones button"))
    .find(el=>el.dataset.name===b.dataset.name)?.focus({preventScroll:true});
  if(op==="resetTasks") $("#projectTaskFilter")?.focus({preventScroll:true});
  if(op==="select"){
    const card=$(".project-card[aria-pressed=true]");
    (card?.offsetWidth?card:$("#projectPicker"))?.focus({preventScroll:true});
    $("#projectScroll").scrollTop=0;
  }
}
