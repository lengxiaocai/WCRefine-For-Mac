"""Local, account-scoped project ledger. All writes use the caller's transaction."""

import datetime as dt
import json
import re
import time

STATES = ("待确认", "待处理", "进行中", "待验收", "已完成", "已归档")
PROJECT_PHASES = ("筹备中", "进行中", "待验收", "已交付", "已暂停", "已归档")
TYPES = ("跟进", "需求", "需求变更", "故障", "交付", "回访", "其他")
PRIORITIES = ("紧急", "高", "普通", "低")
LIMITS = dict(
    title=120,
    category=12,
    status=12,
    due=10,
    detail=4000,
    project=100,
    assignee=80,
    priority=8,
    milestone=100,
    acceptance=1000,
    followup=10,
    nextstep=500,
    blocker=500,
    severity=2,
    scope=20,
    hours=10,
    fee=14,
    spent=10,
    quote=14,
    paid=14,
    cost=14,
    currency=3,
    environment=300,
    steps=1000,
    expected=500,
    actual=500,
)
SCOPES = ("", "合同内", "原功能故障", "需求调整", "新增待报价", "验收后修改", "客户返工", "待核对")
LEVELS = ("", "P0", "P1", "P2", "P3")
DEFAULTS = dict(category="跟进", status="待处理", priority="普通")


def migrate(db):
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")
    cols = {r[1] for r in db.execute("PRAGMA table_info(tasks)")}
    for key in (
        "severity",
        "scope",
        "hours",
        "fee",
        "spent",
        "quote",
        "paid",
        "cost",
        "currency",
        "environment",
        "steps",
        "expected",
        "actual",
    ):
        if key not in cols:
            db.execute(f"ALTER TABLE tasks ADD COLUMN {key} TEXT DEFAULT ''")
    for key, typ in dict(
        project="TEXT DEFAULT ''",
        assignee="TEXT DEFAULT ''",
        priority="TEXT DEFAULT '普通'",
        milestone="TEXT DEFAULT ''",
        acceptance="TEXT DEFAULT ''",
        followup="TEXT DEFAULT ''",
        nextstep="TEXT DEFAULT ''",
        blocker="TEXT DEFAULT ''",
        version="INTEGER DEFAULT 1",
        created="INTEGER",
        requested="INTEGER",
        parent="INTEGER",
    ).items():
        if key not in cols:
            db.execute(f"ALTER TABLE tasks ADD COLUMN {key} {typ}")
    db.execute("""CREATE TABLE IF NOT EXISTS changes(
        task INTEGER, version INTEGER, session TEXT, at INTEGER, occurred INTEGER,
        reason TEXT, source TEXT, sender TEXT, snapshot TEXT, PRIMARY KEY(task,version))""")
    db.execute("""CREATE TRIGGER IF NOT EXISTS clear_changes AFTER DELETE ON tasks
                  BEGIN DELETE FROM changes WHERE task=old.id; END""")
    db.execute("""CREATE TABLE IF NOT EXISTS clients(session TEXT PRIMARY KEY, project TEXT,
                  preference TEXT, notes TEXT, watching INTEGER, cursor INTEGER)""")
    db.execute("""CREATE TABLE IF NOT EXISTS project_plans(
        session TEXT, project TEXT, version INTEGER, updated INTEGER, lead TEXT,
        goal TEXT, target TEXT, phase TEXT, reason TEXT, PRIMARY KEY(session,project,version))""")
    db.execute("CREATE INDEX IF NOT EXISTS task_source ON tasks(session,source)")
    db.execute("CREATE INDEX IF NOT EXISTS change_date ON changes(at)")
    db.execute("CREATE INDEX IF NOT EXISTS client_changes ON changes(session,task,version)")
    import wechat_desk

    wechat_desk.migrate(db)
    for row in db.execute(
        "SELECT * FROM tasks WHERE NOT EXISTS(SELECT 1 FROM changes WHERE task=tasks.id)"
    ):
        record(db, dict(row), "旧台账快照", row["source"], None, "")


def text(value, limit):
    if not isinstance(value, str) or len(value) > limit or "\0" in value:
        raise ValueError("内容过长或格式无效")
    return value.strip()


def record(db, row, reason, source, occurred, sender):
    snapshot = {k: row[k] for k in LIMITS}
    db.execute(
        "INSERT INTO changes VALUES(?,?,?,?,?,?,?,?,?)",
        (
            row["id"],
            row["version"],
            row["session"],
            row["updated"],
            occurred,
            reason,
            source,
            sender,
            json.dumps(snapshot, ensure_ascii=False),
        ),
    )


def get(db, session, key):
    if type(key) is not int or key <= 0:
        raise ValueError("事项编号无效")
    row = db.execute("SELECT * FROM tasks WHERE id=? AND session=?", (key, session)).fetchone()
    if not row:
        raise ValueError("未找到该会话的事项")
    return dict(row)


def timeline(db, session, key):
    get(db, session, key)
    return list(
        revisions(
            db.execute(
                "SELECT * FROM changes WHERE task=? AND session=? ORDER BY version", (key, session)
            )
        )
    )


def revisions(rows, project=None):
    """Diff in version order, before sorting backdated events by their occurrence."""
    prev, last = {}, None
    for row in rows:
        entry = dict(row)
        current = json.loads(entry.pop("snapshot"))
        if last != entry["task"]:
            prev, last = {}, entry["task"]
        if project is not None and current.get("project", "") != project:
            prev = {}
            continue
        entry.update(title=current["title"], category=current["category"], status=current["status"])
        entry["diff"] = {k: [prev.get(k), v] for k, v in current.items() if v != prev.get(k, "")}
        if "due" in entry["diff"] and prev.get("due") and current["due"]:
            try:
                entry["shiftDays"] = (
                    dt.date.fromisoformat(current["due"]) - dt.date.fromisoformat(prev["due"])
                ).days
            except ValueError:
                pass  # Keep older free-form dates visible.
        yield entry
        prev = current


def journal(db, session, project):
    if not session or project is None:
        raise ValueError("请指定客户会话和项目，未分配项目用空字符串")
    rows = db.execute("SELECT * FROM changes WHERE session=? ORDER BY task,version", (session,))
    entries = sorted(
        revisions(rows, project),
        key=lambda e: (e["occurred"] or e["at"], e["at"], e["task"], e["version"]),
    )
    plans = [dict(r) for r in db.execute(
        "SELECT * FROM project_plans WHERE session=? AND project=? ORDER BY version",
        (session, project),
    )]
    return dict(session=session, project=project, events=entries, plans=plans)


def current_plans(db):
    return [dict(r) for r in db.execute("""
        SELECT p.* FROM project_plans p JOIN (
            SELECT session, project, max(version) AS version
            FROM project_plans GROUP BY session, project
        ) USING(session,project,version) ORDER BY updated DESC
    """)]


def save_plan(db, session, req, now):
    project = text(req.get("project"), 100)
    version = req.get("version")
    if not project or type(version) is not int or version < 0:
        raise ValueError("请核对项目名称和版本")
    phase = req.get("phase")
    if phase not in PROJECT_PHASES:
        raise ValueError("请选择项目阶段")
    target = text(req.get("target", ""), 10)
    if target and dt.date.fromisoformat(target).isoformat() != target:
        raise ValueError("请核对项目目标日期")
    lead, goal = text(req.get("lead", ""), 80), text(req.get("goal", ""), 1000)
    reason = text(req.get("reason", ""), 500)
    db.execute("BEGIN IMMEDIATE")
    old = db.execute(
        "SELECT * FROM project_plans WHERE session=? AND project=? ORDER BY version DESC LIMIT 1",
        (session, project),
    ).fetchone()
    if (old["version"] if old else 0) != version:
        raise ValueError("已有同名项目或计划已更新，请刷新后编辑现有计划")
    if old and not reason and (lead, goal, target, phase) == (
        old["lead"], old["goal"], old["target"], old["phase"]
    ):
        return dict(old)
    plan = dict(session=session, project=project, version=version+1, updated=now,
                lead=lead, goal=goal, target=target, phase=phase, reason=reason)
    db.execute("""INSERT INTO project_plans(session,project,version,updated,lead,goal,target,phase,reason)
                  VALUES(:session,:project,:version,:updated,:lead,:goal,:target,:phase,:reason)""", plan)
    return plan


def save(db, session, req, now=None):
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")
    now = now or int(time.time())
    old = get(db, session, req["id"]) if req.get("id") else {}
    if old.get("parent"):
        raise ValueError("已合入的变更单只读，请编辑原需求")
    if old and req.get("version") != old["version"]:
        raise ValueError("事项已更新，请刷新后重试")
    values = {k: text(req.get(k, old.get(k, DEFAULTS.get(k, ""))), n) for k, n in LIMITS.items()}
    if (
        not values["title"]
        or values["category"] not in TYPES
        or values["status"] not in STATES
        or values["priority"] not in PRIORITIES
    ):
        raise ValueError("事项标题、类别、优先级或状态无效")
    if not old and values["category"] == "需求变更" and "status" not in req:
        values["status"] = "待确认"
    if values["scope"] not in SCOPES or values["severity"] not in LEVELS:
        raise ValueError("范围或故障等级无效")
    for k in ("hours", "spent", "fee", "quote", "paid", "cost"):
        if values[k] and not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.[0-9]{1,2})?", values[k]):
            raise ValueError("工时和费用应为非负数字，最多两位小数")
    if values["currency"] and not re.fullmatch("[A-Z]{3}", values["currency"]):
        raise ValueError("币种应为三位大写代码")
    if any(values[k] for k in ("fee", "quote", "paid", "cost")) and not values["currency"]:
        raise ValueError("请指定费用币种")
    for key in ("due", "followup"):
        if values[key] and dt.date.fromisoformat(values[key]).isoformat() != values[key]:
            raise ValueError("日期应为 YYYY-MM-DD")
    reason = text(req.get("reason", ""), 1000)
    source = text(req.get("changeSource" if old else "source", ""), 100)
    sender = text(req.get("sender", ""), 256)
    occurred = req.get("occurred") or None
    if occurred is not None and (type(occurred) is not int or not 0 < occurred <= now + 300):
        raise ValueError("消息时间无效")
    if old:
        if not reason and not source and not occurred and all(old[k] == v for k, v in values.items()):
            return old
        key = old["id"]
        db.execute(
            "UPDATE tasks SET "
            + ",".join(k + "=?" for k in LIMITS)
            + ", version=version+1, updated=? WHERE id=?",
            (*values.values(), now, key),
        )
    else:
        key = db.execute(
            "INSERT INTO tasks(session,source,created,updated,requested,"
            + ",".join(LIMITS)
            + ") VALUES(?,?,?,?,?,"
            + ",".join("?" * len(LIMITS))
            + ")",
            (session, source, now, now, occurred, *values.values()),
        ).lastrowid
    saved = get(db, session, key)
    record(db, saved, reason or ("调整事项" if old else "登记事项"), source, occurred, sender)
    return saved


def apply_change(db, session, req):
    """Explicitly selected revision and target. Preserve both source messages."""
    db.execute("BEGIN IMMEDIATE")
    change = get(db, session, req.get("change"))
    target = get(db, session, req.get("id"))
    if (
        change["id"] == target["id"]
        or change["category"] != "需求变更"
        or change["status"] != "待确认"
        or change["version"] != req.get("changeVersion")
        or target["status"] in ("待确认", "已归档")
        or target["category"] != "需求"
        or change["project"] != target["project"]
    ):
        raise ValueError("请选择同一客户、项目下的有效需求和待确认变更")
    if not any(
        k in req and text(req[k], LIMITS[k]) != target[k]
        for k in LIMITS
        if k not in ("project", "category")
    ):
        raise ValueError("请填写变更后的需求内容、交期或状态")
    reason = text(req.get("reason", ""), 1000) or change["title"]
    first = db.execute(
        "SELECT sender FROM changes WHERE task=? AND version=1", (change["id"],)
    ).fetchone()
    updated = save(
        db,
        session,
        dict(
            req,
            reason=f"变更 #{change['id']} · {reason[:950]}",
            occurred=change["requested"],
            sender=first[0],
            changeSource=change["source"],
            category="需求",
            project=target["project"],
        ),
    )
    save(
        db,
        session,
        dict(
            id=change["id"],
            version=change["version"],
            status="已归档",
            reason=f"已合入需求 #{target['id']}",
        ),
    )
    db.execute("UPDATE tasks SET parent=? WHERE id=?", (target["id"], change["id"]))
    return updated


def profile(db, session, req, high):
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")
    row = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
    old = dict(row) if row else {}
    watching = req.get("watching", bool(old.get("watching")))
    if type(watching) is not bool:
        raise ValueError("监听设置无效")
    cursor = old.get("cursor", 0)
    if watching and not old.get("watching"):
        cursor = high
    fields = [
        text(req.get(k, old.get(k, "")), n)
        for k, n in (("project", 100), ("preference", 500), ("notes", 2000))
    ]
    db.execute(
        """INSERT INTO clients VALUES(?,?,?,?,?,?) ON CONFLICT(session) DO UPDATE SET
        project=excluded.project,preference=excluded.preference,notes=excluded.notes,
        watching=excluded.watching,cursor=excluded.cursor""",
        (session, *fields, watching, cursor),
    )
    import wechat_desk

    wechat_desk.configure(db, session, req, old, watching, high)


RULES = (
    (
        "故障",
        r"故障|崩溃|无法|闪退|报错|异常|失效|卡死|打不开|点不了|不生效|没反应|不能用|失败|闪烁|错位|数据丢失|不可用|宕机|重复扣款|线上事故|(?<![a-z0-9])p[01](?![a-z0-9])|\bbug\b|exception|crash",
    ),
    (
        "需求变更",
        r"需求变更|改为|改成|改回|换成|调整为|取消原|不再需要|之前说的|延期|提前到|替换为|变更为",
    ),
    (
        "需求",
        r"需求|希望|需要|想要|要求|能不能|能否|可不可以|可以.{0,25}吗|支持一下|新增|增加|加一个|加个|麻烦.*做|请.*实现",
    ),
    ("交付", r"交付|上线|验收|发版|提审|交期|截止"),
    ("跟进", r"跟进|确认一下|尽快|紧急|待办|请回复|催一下|提醒"),
)


def classify(value, when):
    value = value.strip()
    kind = next((k for k, r in RULES if re.search(r, value, re.I)), None)
    if not kind:
        return None
    base = dt.date.fromtimestamp(when)
    dates = list(
        re.finditer(r"(?<![\d.])(?:(20\d\d)[年./-])?(\d{1,2})[月/-](\d{1,2})(?:日|号)?(?![.\d])", value)
    )
    date = dates[-1] if dates else None
    due = ""
    if re.search(r"交付|上线|之前|前完成|截止|交期|验收|发版|搞定|完成|改到|延期|提审", value):
        if date:
            try:
                due_date = dt.date(int(date[1] or base.year), int(date[2]), int(date[3]))
                if not date[1] and base.month == 12 and due_date.month == 1:
                    due_date = due_date.replace(year=base.year + 1)
                due = due_date.isoformat()
            except ValueError:
                pass
        else:
            for offset, word in enumerate(("今天", "明天", "后天")):
                if word in value:
                    due = (base + dt.timedelta(days=offset)).isoformat()
                    break
    priority = (
        "紧急"
        if re.search(r"紧急|阻塞|线上事故|马上|P0", value, re.I)
        else ("高" if kind == "故障" else "普通")
    )
    extra = {}
    if kind == "故障":
        import wechat_desk

        extra = wechat_desk.bug_fields(value)
        priority = (
            {"P0": "紧急", "P1": "高", "P2": "普通", "P3": "低"}[extra["severity"]]
            if priority != "紧急"
            else priority
        )
    return dict(
        title=value.splitlines()[0][:100],
        **extra,
        detail=value[:4000],
        category=kind,
        status="待确认",
        priority=priority,
        due=due,
        occurred=when,
    )


def propose(db, session, rows, project="", commit=False):
    import wechat_intake as intake
    import wechat_voice_notes as voice_notes

    if commit and not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")
    results = []
    for r in rows:
        voice = r["kind"] == 34
        body = r.get("card", {}).get("detail") if voice else r.get("text")
        if r["mine"] or r["kind"] not in (1, 34) or not body:
            continue
        if db.execute(
            "SELECT 1 FROM desk_inbox WHERE session=? AND ref=? AND task IS NOT NULL",
            (session, r["ref"]),
        ).fetchone():
            if commit and voice:
                voice_notes.resume_analysis(db, (session, r["ref"], r["time"], r.get("sender") or ""))
            continue
        pieces = intake.cases([dict(r, _body=body, _transcribed=voice)], body)
        previous = intake.matched_tasks(db, session, pieces)
        for (_, text), existing in zip(pieces, previous):
            candidate = classify(text, r["time"])
            if not candidate or existing:
                continue
            candidate.update(
                project=intake.project_for(db, session, r["ref"], project),
                source=r["ref"],
                sender=r.get("sender") or "",
                reason="语音转写提取，需核对原音" if voice else "本机规则提取，时间及内容待核对",
            )
            results.append(save(db, session, candidate) if commit else candidate)
    return results


def default_project(model, session, client):
    """Prefer explicit client settings, then an unambiguous registered session binding."""
    if client and client["project"]:
        return client["project"]
    import wechat_skill

    registry = wechat_skill.load_projects(model.store.parent / "projects.json")
    matches = [name for name, entry in registry.items() if session in entry["sessions"]]
    return matches[0] if len(matches) == 1 else ""


def incremental(model, session, commit=False, limit=300, *, automatic=False):
    """Read only incoming text after this client's checkpoint and commit atomically."""
    import wechat_events as events
    from wechat_console import connect

    with connect(model.data) as db:
        profile_row = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
    client = dict(profile_row) if profile_row else {}
    if automatic and not client.get("watching"):
        return
    after = client.get("cursor", 0)
    with connect(model.store) as store:
        low, high = store.execute("SELECT min(id),max(id) FROM events").fetchone()
        if after and high is not None and high < after:
            raise ValueError("事件库已重置，请先核对账号与进度")
        rows = [
            dict(r)
            for r in store.execute(
                """SELECT * FROM events WHERE session=? AND
            id>? AND outgoing=0 AND (local_type & 4294967295)=1 ORDER BY id LIMIT ?""",
                (session, after, limit + 1),
            )
        ]
    more = len(rows) > limit
    rows = rows[:limit]
    cursor = rows[-1]["id"] if more else high or after
    if rows:
        events.add_text(rows, model.account, model.args)
    messages = [dict(r, ref=r["shard"] + "#" + str(r["local_id"]), mine=False, kind=1) for r in rows]
    with connect(model.data, commit) as db:
        if commit:
            db.execute("BEGIN IMMEDIATE")
            current = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
            if automatic and (not current or not current["watching"]):
                return
            if (dict(current) if current else {}) != client:
                raise ValueError("会话进度已变化，请重试")
        items = propose(db, session, messages, default_project(model, session, client), commit)
        # A manual scan must not bypass the background queue or consume unreadable events.
        if (
            commit
            and cursor != after
            and not client.get("watching")
            and all(r["text"] is not None for r in rows)
        ):
            if not client:
                profile(db, session, {}, 0)
            db.execute("UPDATE clients SET cursor=? WHERE session=?", (cursor, session))
    return dict(
        count=len(rows),
        items=items,
        more=more,
        after=after,
        cursor=cursor,
        gap=bool(low and low > after + 1),
        unavailable=sum(r["text"] is None for r in rows),
    )


def agenda(tasks, day, session=None, project=None):
    """Confirmed commitments and explicit follow-ups through the next six calendar days."""
    today = day.isoformat()
    end = (day + dt.timedelta(days=6)).isoformat()
    schedule, blocked = [], []
    for t in tasks:
        if (session and session != t["session"]) or (project is not None and project != t["project"]):
            continue
        if t["status"] in ("已完成", "已归档"):
            continue
        brief = {
            k: t[k]
            for k in (
                "id",
                "version",
                "session",
                "project",
                "milestone",
                "title",
                "status",
                "assignee",
                "priority",
                "nextstep",
                "blocker",
                "due",
                "followup",
            )
        }
        if t["blocker"]:
            blocked.append(brief)
        for key in ("followup", "due"):
            if key == "due" and t["status"] == "待确认":
                continue
            when = t[key]
            if when and when <= end:
                schedule.append(dict(brief, kind=key, date=when, late=when < today))
    schedule.sort(key=lambda e: (e["date"], e["id"], e["kind"]))
    return dict(day=today, end=end, schedule=schedule, blocked=blocked)


def daily(model, day, session=None):
    from wechat_console import connect

    start, end = (
        int(dt.datetime.combine(d, dt.time()).timestamp()) for d in (day, day + dt.timedelta(days=1))
    )
    scope, params = (" AND session=?", (session,)) if session else ("", ())
    with connect(model.data) as db:
        db.execute("BEGIN")
        tasks = [dict(r) for r in db.execute("SELECT * FROM tasks WHERE 1" + scope, params)]
        history = [
            dict(r)
            for r in db.execute(
                "SELECT task,session,version,at,occurred,reason FROM changes WHERE at>=? AND at<?"
                + scope
                + " ORDER BY at,version",
                (start, end, *params),
            )
        ]
        progress = project_view(db, session=session)
    with connect(model.store) as store:
        rows = store.execute(
            """SELECT session, max(CASE WHEN outgoing=0 AND time>=? AND time<? THEN id END) incoming,
            max(CASE WHEN outgoing=1 THEN id END) replied FROM events WHERE (local_type & 4294967295) IN (1,3,34,43,47,49)"""
            + scope
            + " GROUP BY session",
            (start, end, *params),
        ).fetchall()
        first = store.execute("SELECT min(time) FROM events").fetchone()[0]
    unanswered = [r["session"] for r in rows if r["incoming"] and r["incoming"] > (r["replied"] or 0)]
    urgent, due, review = [], [], []
    for t in tasks:
        if t["status"] in ("已完成", "已归档"):
            continue
        brief = {k: t[k] for k in ("id", "session", "title", "status", "priority", "due", "project")}
        if t["status"] == "待确认":
            review.append(brief)
        if t["priority"] in ("紧急", "高"):
            urgent.append(brief)
        if t["status"] != "待确认" and t["due"] and t["due"] <= day.isoformat():
            due.append(brief)
    plan = agenda(tasks, day)
    return dict(
        day=day.isoformat(),
        partial=not first or first > start,
        possiblyUnanswered=unanswered,
        changes=history,
        important=urgent,
        due=due,
        review=review,
        progress=progress,
        followups=[e for e in plan["schedule"] if e["kind"] == "followup" and e["date"] <= plan["day"]],
        blocked=plan["blocked"],
    )


def project_view(db, project=None, session=None):
    """Build project and milestone progress from the same task versions as the UI."""
    day = dt.date.today().isoformat()
    groups = {}

    def in_scope(row):
        return (project is None or project == row["project"]) and (
            not session or session == row["session"]
        )

    def group_for(row):
        key = (row["session"], row["project"] or "")
        if key not in groups:
            groups[key] = dict(
                session=key[0], project=key[1], milestones={}, total=0, done=0,
                review=0, archived=0, blocked=0, late=0, nextDue="", lastActivity=0,
            )
        return groups[key]

    for row in db.execute("SELECT * FROM tasks ORDER BY updated DESC"):
        if not in_scope(row):
            continue
        group = group_for(row)
        group["lastActivity"] = max(row["updated"] or 0, group["lastActivity"])
        if row["status"] == "已归档":
            group["archived"] += 1
            continue
        if row["blocker"] and row["status"] != "已完成":
            group["blocked"] += 1
        if row["status"] == "待确认":
            group["review"] += 1
            continue
        bucket = group["milestones"].setdefault(
            row["milestone"] or "", dict(total=0, done=0, due="", late=0)
        )
        group["total"] += 1
        bucket["total"] += 1
        if row["status"] == "已完成":
            group["done"] += 1
            bucket["done"] += 1
        elif row["due"]:
            if row["due"] < day:
                group["late"] += 1
                bucket["late"] += 1
            else:
                group["nextDue"] = min(group["nextDue"] or row["due"], row["due"])
            bucket["due"] = max(bucket["due"], row["due"])
    for plan in current_plans(db):
        if not in_scope(plan):
            continue
        group = group_for(plan)
        group["plan"] = plan
        group["lastActivity"] = max(plan["updated"], group["lastActivity"])
    return sorted(groups.values(), key=lambda g: g["lastActivity"], reverse=True)
