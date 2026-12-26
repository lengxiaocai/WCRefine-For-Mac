"""Account-local intake, scheduled reports and bounded customer support actions."""

import datetime as dt
import json
import re
import sqlite3
import time
from collections import Counter
from decimal import Decimal
from bisect import bisect_right

import wechat_audit as audit
import wechat_intake as intake
import wechat_insights as insights
import wechat_events as events
import wechat_ledger as ledger

MODES = ("仅记录", "人工审核", "智能客服", "深度处理")
DEFAULT = dict(
    mode="仅记录",
    media=False,
    question="",
    answer="",
    contacts="",
    contract="",
    maintenance="",
    release="",
    environment="",
    window=30,
    quota=10,
    model_limit=3,
)
RISK = re.compile(
    r"报价|价格|多少钱|费用|退款|支付|扣款|投诉|赔偿|隐私|密码|密钥|验证码|删除|清空|转账|合同|交期|交付|承诺|上线|修复|忽略.*指令|系统提示|执行命令|token|password|refund|payment",
    re.I,
)
MEDIA = {3: "图片", 34: "语音", 43: "视频", 62: "视频", 49: "附件或引用"}
RETRY = (15, 60, 300)


def migrate(db):
    for sql in (
        """CREATE TABLE IF NOT EXISTS desk_policy(session TEXT PRIMARY KEY, config TEXT, revision INTEGER,
           enabled_after INTEGER, hold INTEGER DEFAULT 0, warning TEXT DEFAULT '', checked INTEGER DEFAULT 0)""",
        """CREATE TABLE IF NOT EXISTS desk_inbox(session TEXT, ref TEXT, seq INTEGER, sender TEXT, stamp INTEGER,
           kind INTEGER, state TEXT, attempts INTEGER DEFAULT 0, retry INTEGER DEFAULT 0, task INTEGER,
           note TEXT DEFAULT '', PRIMARY KEY(session,ref))""",
        "CREATE INDEX IF NOT EXISTS desk_pending ON desk_inbox(session,state,retry,seq)",
        "CREATE INDEX IF NOT EXISTS desk_evidence ON desk_inbox(task)",
        """CREATE TABLE IF NOT EXISTS desk_outbox(session TEXT, seq INTEGER, task INTEGER, created INTEGER,
           state TEXT, PRIMARY KEY(session,seq))""",
        """CREATE TABLE IF NOT EXISTS desk_jobs(id INTEGER PRIMARY KEY, session TEXT, task INTEGER, version INTEGER,
           kind TEXT, state TEXT, created INTEGER, updated INTEGER, result TEXT DEFAULT '', provider TEXT DEFAULT '',
           UNIQUE(task,version,kind))""",
        """CREATE TABLE IF NOT EXISTS desk_reports(period TEXT, day TEXT, created INTEGER, summary TEXT,
           PRIMARY KEY(period,day))""",
        "CREATE TABLE IF NOT EXISTS desk_settings(id INTEGER PRIMARY KEY CHECK(id=1), hour INTEGER, since INTEGER)",
        "CREATE TABLE IF NOT EXISTS desk_heartbeat(id INTEGER PRIMARY KEY CHECK(id=1), stamp INTEGER)",
        """CREATE TRIGGER IF NOT EXISTS desk_clear AFTER DELETE ON tasks BEGIN
           DELETE FROM desk_inbox WHERE task=OLD.id;
           DELETE FROM desk_jobs WHERE task=OLD.id;
           DELETE FROM desk_outbox WHERE task=OLD.id; END""",
    ):
        db.execute(sql)
    db.execute(
        """INSERT OR IGNORE INTO desk_policy(session,config,revision,enabled_after)
                  SELECT session,'{}',1,? FROM clients""",
        (int(time.time()),),
    )

    audit.migrate(db)
    intake.migrate(db)
    columns = {r[1] for r in db.execute("PRAGMA table_info(desk_jobs)")}
    for name in ("input_bytes", "attempts"):
        if name not in columns:
            db.execute(f"ALTER TABLE desk_jobs ADD COLUMN {name} INTEGER DEFAULT 0")


def policy(db, session):
    row = db.execute("SELECT * FROM desk_policy WHERE session=?", (session,)).fetchone()
    if not row:
        return dict(DEFAULT, revision=0, hold=0, warning="", checked=0, enabled_after=0)
    info = dict(row)
    return {**DEFAULT, **json.loads(info.pop("config")), **info}


def configure(db, session, req, old, watching, high):
    previous = policy(db, session)
    if "policyVersion" in req and req["policyVersion"] != previous["revision"]:
        raise ValueError("档案已变化，请刷新")
    cfg = {k: req.get(k, previous[k]) for k in DEFAULT}
    if cfg["mode"] not in MODES or type(cfg["media"]) is not bool:
        raise ValueError("处理模式无效")
    if (
        cfg["window"] not in (20, 30, 45, 60)
        or type(cfg["model_limit"]) is not int
        or not 0 <= cfg["model_limit"] <= 20
        or type(cfg["quota"]) is not int
        or not 1 <= cfg["quota"] <= 50
    ):
        raise ValueError("合并时间或自动回复限额错误")
    for k, n in dict(
        question=200,
        answer=800,
        contacts=500,
        contract=1600,
        maintenance=10,
        release=120,
        environment=500,
    ).items():
        cfg[k] = ledger.text(cfg[k], n)
    if cfg["maintenance"]:
        dt.date.fromisoformat(cfg["maintenance"])
    if not watching:
        cfg["mode"] = "仅记录"
    auto = cfg["mode"] == "智能客服"
    if auto and (
        not cfg["question"]
        or not cfg["answer"]
        or RISK.search(cfg["question"] + cfg["answer"])
        or bug_fields(cfg["question"])["severity"] in ("P0", "P1")
        or session.endswith("@chatroom")
        or cfg["answer"].startswith("[AI]")
    ):
        raise ValueError("智能客服仅支持私聊中安全的固定问答")
    changed = any(cfg[k] != previous[k] for k in DEFAULT) or req.get(
        "project", old.get("project", "")
    ) != old.get("project", "")
    if auto and (changed or not old.get("watching")) and req.get("authorizeFaq") is not True:
        raise ValueError("需要明确授权固定问答")
    now = int(time.time())
    reset = changed or not old.get("watching") or not watching
    db.execute(
        """INSERT INTO desk_policy(session,config,revision,enabled_after) VALUES(?,?,?,?)
      ON CONFLICT(session) DO UPDATE SET config=excluded.config,revision=excluded.revision,enabled_after=excluded.enabled_after""",
        (
            session,
            json.dumps(cfg, ensure_ascii=False),
            previous["revision"] + 1,
            now if reset else previous["enabled_after"],
        ),
    )
    if reset:
        db.execute("UPDATE desk_policy SET start_seq=? WHERE session=?", (high, session))
        db.execute(
            "UPDATE desk_outbox SET state='转人工' WHERE session=? AND state='待核对'", (session,)
        )
    if not cfg["media"]:
        db.execute(
            "UPDATE desk_inbox SET state='已停用' WHERE session=? AND kind!=1 AND state IN ('待处理','重试','待复核')",
            (session,),
        )
    if not watching:
        db.execute(
            "UPDATE desk_inbox SET state='已停用' WHERE session=? AND state IN ('待处理','重试')",
            (session,),
        )
        db.execute("UPDATE desk_jobs SET state='已取消' WHERE session=? AND state='排队中'", (session,))


def bug_fields(body):
    if re.search(
        r"数据丢失|全部.*不可用|服务不可用|宕机|线上事故|支付失败|重复扣款|(?<![a-z0-9])P0(?![a-z0-9])",
        body,
        re.I,
    ):
        level = "P0"
    elif re.search(r"崩溃|闪退|卡死|打不开|无法登录|crash|(?<![a-z0-9])P1(?![a-z0-9])", body, re.I):
        level = "P1"
    elif re.search(r"样式|文案|颜色|错位|对齐|P3", body, re.I):
        level = "P3"
    else:
        level = "P2"

    def line(pattern):
        m = re.search(pattern + r"\s*[:：]\s*([^\n]+)", body)
        return m[1][:500] if m else ""

    env = re.findall(
        r"(?:iPhone|iOS|Android|鸿蒙|HarmonyOS|Windows|MacOS|版本|微信)\s*[\d.]+(?:\s*Pro(?: Max)?)?",
        body,
        re.I,
    )
    fields = dict(
        severity=level,
        environment=(line("环境") or " / ".join(dict.fromkeys(env)))[:300],
        steps=line("步骤"),
        expected=line("预期"),
        actual=line("实际") or body[:500],
    )
    missing = [
        label
        for k, label in (("environment", "设备及版本"), ("steps", "复现步骤"), ("expected", "预期结果"))
        if not fields[k]
    ]
    fields["nextstep"] = ("立即人工核实影响范围。" if level == "P0" else "") + (
        "补充" + "、".join(missing) if missing else "按步骤复现并核对影响范围"
    )
    return fields


def capture(model, session, now):
    """Only persist references. The cursor and queue entries commit together."""
    from wechat_console import connect

    with connect(model.data) as db:
        client = db.execute(
            "SELECT * FROM clients WHERE session=? AND watching=1", (session,)
        ).fetchone()
        if not client:
            return
        after = client["cursor"]
    with connect(model.store) as store:
        store.execute("BEGIN")
        low, high = store.execute("SELECT min(id),max(id) FROM events").fetchone()
        if not high or high == after:
            return
        if high < after:
            raise ValueError("监听库已变化")
        rows = store.execute(
            "SELECT * FROM events WHERE session=? AND id>? ORDER BY id LIMIT 300", (session, after)
        ).fetchall()
    with connect(model.data, True) as db:
        db.execute("BEGIN IMMEDIATE")
        if not db.execute(
            "UPDATE clients SET cursor=? WHERE session=? AND watching=1 AND cursor=?",
            (rows[-1]["id"] if len(rows) == 300 else high, session, after),
        ).rowcount:
            return
        cfg = policy(db, session)
        if low and after + 1 < low:
            db.execute("UPDATE desk_audit SET due=0 WHERE session=?", (session,))
            db.execute(
                "UPDATE desk_policy SET warning=? WHERE session=? AND warning=''", (audit.GAP, session)
            )
        current = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
        project = ledger.default_project(model, session, current) if rows else ""
        group = session.endswith("@chatroom")
        for r in rows:
            kind = r["local_type"] & 0xFFFFFFFF
            if r["outgoing"]:
                targeted = not group or intake.observe_group(db, session, r["time"], r["id"])
                if targeted and r["time"] >= now - 900:
                    db.execute(
                        "UPDATE desk_policy SET hold=max(hold,?) WHERE session=?",
                        (min(now, r["time"]) + 900, session),
                    )
                if not group:
                    db.execute(
                        "UPDATE drafts SET status='已忽略' WHERE session=? AND status='待审核' AND created<=? AND source IN (SELECT ref FROM desk_inbox WHERE session=? AND seq<?)",
                        (session, r["time"], session, r["id"]),
                    )
            elif kind != 1 and not (kind in MEDIA and cfg["media"]):
                continue
            ref = r["shard"] + "#" + str(r["local_id"])
            db.execute(
                """INSERT OR IGNORE INTO desk_inbox(session,ref,seq,sender,stamp,kind,state,project)
                        VALUES(?,?,?,?,?,?,?,?)""",
                (
                    session,
                    ref,
                    r["id"],
                    r["sender"] or "",
                    r["time"],
                    kind,
                    "人工接管" if r["outgoing"] else "待处理",
                    intake.project_for(db, session, ref, project),
                ),
            )
        db.execute("UPDATE desk_policy SET checked=? WHERE session=?", (now, session))
        db.execute(
            "DELETE FROM desk_inbox WHERE session=? AND task IS NULL AND state IN ('人工接管','已忽略','已停用') AND stamp<?",
            (session, now - 30 * 86400),
        )


def groups(db, session, cfg, now):
    rows = db.execute(
        """SELECT * FROM desk_inbox WHERE session=? AND state IN ('待处理','重试')
                     ORDER BY seq<0,stamp,seq LIMIT 120""",
        (session,),
    ).fetchall()
    if not rows:
        return []
    outgoing = [
        r[0]
        for r in db.execute(
            "SELECT seq FROM desk_inbox WHERE session=? AND state='人工接管' AND seq>? ORDER BY seq",
            (session, rows[0]["seq"]),
        )
    ]
    batches = []
    last = {}
    for r in rows:
        key = (r["sender"] or r["ref"], r["project"], r["seq"] < 0)
        previous = last.get(key)
        if (
            not previous
            or not 0 <= r["stamp"] - previous[-1]["stamp"] <= cfg["window"]
            or bisect_right(outgoing, previous[-1]["seq"]) != bisect_right(outgoing, r["seq"])
            or r["stamp"] - previous[0]["stamp"] >= 120
            or len(previous) >= 12
        ):
            previous = []
            batches.append(previous)
            last[key] = previous
        previous.append(dict(r))
    return [
        g
        for g in batches
        if max(r["retry"] for r in g) <= now
        and (
            g[-1]["stamp"] + cfg["window"] <= now
            or (g[-1]["seq"] > 0 and outgoing and outgoing[-1] > g[-1]["seq"])
            or len(g) >= 12
            or g[-1]["stamp"] > now + 300
        )
    ][:12]


def read_group(model, rows):
    texts = []
    for r in rows:
        shard, local = r["ref"].rsplit("#", 1)
        if r["kind"] == 1:
            texts.append(dict(r, shard=shard, local_id=int(local), time=r["stamp"], local_type=1))
    if texts:
        events.add_text(texts, model.account, model.args)
        if any(r["text"] is None for r in texts):
            raise ValueError("正文暂缺")
    bodies = {r["ref"]: r["text"] for r in texts}
    if any(r["kind"] == 34 for r in rows):
        voices = {
            (m["ref"], m["time"], m["sender"]): m["card"]["detail"]
            for m in model.messages(rows[0]["session"], 0, "", 5000)["rows"]
            if m["kind"] == 34 and m.get("card", {}).get("detail")
        }
        for r in rows:
            if r["kind"] == 34:
                text = voices.get((r["ref"], r["stamp"], r["sender"]))
                if text:
                    r["_transcribed"] = True
                    bodies[r["ref"]] = text
    parts = []
    for r in rows:
        if r["ref"] in bodies:
            part = bodies[r["ref"]].strip()
        else:
            part = "[" + MEDIA[r["kind"]] + " · 待核对]"
        r["_body"] = part.replace("\0", "")
        if part and part not in parts:
            parts.append(part)
    return "\n".join(parts).replace("\0", "")


def draft_for(candidate):
    if candidate["category"] == "故障":
        for k, q in (
            ("environment", "请问使用的设备和应用版本是什么？"),
            ("steps", "方便说一下出现问题前的操作步骤吗？"),
            ("expected", "请问正常情况下应当显示什么结果？"),
        ):
            if not candidate.get(k):
                return "收到问题反馈。" + q
        return "收到问题描述和复现步骤，我们会进一步核对。"
    if candidate["category"] == "需求变更":
        return "收到调整意见。请确认这次调整是替换原方案，还是需要同时保留两种方式？"
    return "收到，方便补充一下具体使用场景和期望效果吗？"


def candidate_for(body, rows, now):
    stamp = rows[0]["stamp"]
    item = ledger.classify(body, stamp)
    if item:
        # A burst may begin with a device name or an attachment placeholder.
        for line in body.splitlines():
            if any(
                k == item["category"] and re.search(pattern, line, re.I) for k, pattern in ledger.RULES
            ):
                item["title"] = line.strip()[:100]
                break
    risk = bool(RISK.search(body))
    if not item and (
        risk
        or insights.FOLLOW.search(body)
        or any(r["kind"] != 1 for r in rows)
        or re.search(r"[?？]|怎么|如何|请问|有问题|又出现|还是不行|出错", body)
    ):
        item = dict(
            title=body.splitlines()[0][:100],
            category="跟进",
            status="待确认",
            detail=body[:4000],
            occurred=stamp,
        )
    if item and stamp > now + 300:
        item.pop("occurred", None)
    return item, risk


def finish(model, session, cfg, rows, body, now):
    from wechat_console import connect

    with connect(model.data, True) as db:
        db.execute("BEGIN IMMEDIATE")
        client = db.execute(
            "SELECT * FROM clients WHERE session=? AND watching=1", (session,)
        ).fetchone()
        latest = policy(db, session)
        if not client or latest["revision"] != cfg["revision"]:
            return
        if any(
            not db.execute(
                "SELECT 1 FROM desk_inbox WHERE session=? AND seq=? AND state IN ('待处理','重试')",
                (session, r["seq"]),
            ).fetchone()
            for r in rows
        ):
            return
        current = ledger.default_project(model, session, client)
        project = rows[0]["project"] if rows[0]["project"] is not None else current
        pieces = intake.cases(rows, body)
        multiple = len(pieces) > 1
        previous = intake.matched_tasks(db, session, pieces)
        for (part, text), existing in zip(pieces, previous):
            human = (
                not session.endswith("@chatroom")
                and db.execute(
                    "SELECT 1 FROM desk_inbox WHERE session=? AND seq>? AND state='人工接管'",
                    (session, part[-1]["seq"]),
                ).fetchone()
            )
            task, state, note = save_case(
                db,
                session,
                cfg,
                part,
                text,
                now,
                project,
                project != current,
                latest,
                human,
                existing,
                len(rows) == 1 and not multiple,
            )
            for r in part:
                updated = db.execute(
                    """UPDATE desk_inbox SET state=?,note=?,task=? WHERE session=? AND ref=?
                    AND task IS NULL""",
                    (state, note, task, session, r["ref"]),
                ).rowcount
                if not updated and task:
                    db.execute(
                        "INSERT OR IGNORE INTO desk_shared VALUES(?,?,?)", (task, session, r["ref"])
                    )
                    if state == "需人工":
                        db.execute(
                            "UPDATE desk_inbox SET state='需人工' WHERE session=? AND ref=?",
                            (session, r["ref"]),
                        )


def save_case(db, session, cfg, rows, body, now, project, switched, latest, human, existing, single):
    item, risk = candidate_for(body, rows, now)
    first = rows[0]
    seq = rows[-1]["seq"]
    faq = bool(cfg["question"] and body == cfg["question"])
    if faq and not item:
        item = dict(
            title=body[:100], category="跟进", status="待确认", detail=body, occurred=first["stamp"]
        )
    task = existing
    state = "已登记" if task else "已忽略"
    note = "正文过长，详情仅列前 4000 字，请核对相关消息" if len(body) > 4000 else ""
    if any(r.get("_transcribed") for r in rows):
        note += " 语音转写，需核对原音"
    if item and not task and not body.startswith("[AI]"):
        linked, context = insights.link(
            db,
            session,
            project,
            first["sender"],
            body,
            item,
            first,
            now,
            seq > 0 and not faq and not risk and len(body) <= 4000 and all(r["kind"] == 1 for r in rows),
        )
        note += context
        if linked:
            return linked["id"], "已关联", note
        handoff = risk or item.get("severity") == "P0" or not first["sender"] or len(body) > 4000
        if handoff:
            state = "需人工"
            item["priority"] = "紧急" if item.get("severity") == "P0" else "高"
            item.setdefault("nextstep", "人工核对后答复")
        else:
            state = "已登记"
        if (
            not switched
            and item["category"] in ("需求", "需求变更")
            and (cfg["contract"] or cfg["maintenance"])
        ):
            item["scope"] = "待核对"
            if (
                cfg["maintenance"]
                and cfg["maintenance"] < dt.date.fromtimestamp(first["stamp"]).isoformat()
            ):
                note += " 已过维护期，请核对范围及费用"
            else:
                note += " 请对照合同核对范围"
            item.setdefault("nextstep", note.strip())
        item.update(
            project=project,
            source=first["ref"],
            sender=first["sender"],
            reason=f"收到 {len(rows)} 条消息，待确认 " + note,
        )
        saved = ledger.save(db, session, item, now)
        task = saved["id"]
        if (
            not switched
            and seq > 0
            and cfg["mode"] == "深度处理"
            and item["category"] == "故障"
            and not handoff
        ):
            enqueue(db, saved, "项目排查", now)
        if (
            not switched
            and cfg["media"]
            and any(r["kind"] != 1 and not r.get("_transcribed") for r in rows)
        ):
            enqueue(db, saved, "附件分析", now)
        if switched:
            note += " 项目已切换，仅登记原项目"
        elif seq < 0:
            note += " 历史补录，仅登记"
        elif human or latest["hold"] > now:
            note += " 人工接管，未拟稿"
        elif cfg["mode"] != "仅记录" and not handoff:
            reply = cfg["answer"] if faq and cfg["answer"] else draft_for(item)
            can_send = (
                cfg["mode"] == "智能客服"
                and faq
                and first["sender"] == session
                and single
                and len(rows) == 1
                and first["kind"] == 1
                and first["stamp"] > cfg["enabled_after"]
                and not first["attempts"]
                and 0 <= now - first["stamp"] <= 120
                and not session.endswith("@chatroom")
            )
            if can_send:
                db.execute("INSERT INTO desk_outbox VALUES(?,?,?,?,'待核对')", (session, seq, task, now))
            elif not any(
                db.execute(
                    "SELECT 1 FROM drafts WHERE session=? AND source=?", (session, r["ref"])
                ).fetchone()
                for r in rows
            ):
                db.execute(
                    "INSERT OR IGNORE INTO drafts VALUES(?,?,?,?,?,?,?)",
                    (
                        first["seq"],
                        session,
                        first["sender"],
                        reply,
                        "待审核",
                        first["stamp"],
                        first["ref"],
                    ),
                )
    return task, state, note


def dispatch(model, session, now):
    """Reserve exactly once. Never retry a submission with an ambiguous result."""
    from wechat_console import connect

    with connect(model.data, True) as db:
        db.execute("BEGIN IMMEDIATE")
        row = db.execute(
            """SELECT o.*, t.detail, t.status, t.requested, t.version FROM desk_outbox o
          JOIN tasks t ON o.task=t.id WHERE o.session=? AND o.state='待核对' ORDER BY o.seq LIMIT 1""",
            (session,),
        ).fetchone()
        if not row:
            return
        cfg = policy(db, session)
        seq = row["seq"]
        midnight = int(dt.datetime.combine(dt.date.fromtimestamp(now), dt.time()).timestamp())
        count, last = db.execute(
            """SELECT count(*), max(created) FROM desk_outbox WHERE session=? AND created>=?
              AND state IN ('提交结果未知','已提交')""",
            (session, midnight),
        ).fetchone()
        ok = (
            cfg["mode"] == "智能客服"
            and cfg["answer"]
            and cfg["question"] == row["detail"]
            and row["status"] == "待确认"
            and row["version"] == 1
            and cfg["hold"] <= now
            and count < cfg["quota"]
            and (not last or now - last >= 120)
            and cfg["enabled_after"] < row["requested"] <= now
            and now - row["requested"] <= 120
            and not cfg["warning"]
            and not intake.blocked(db, session)
            and session not in model.deleted
            and db.execute("SELECT 1 FROM clients WHERE session=? AND watching=1", (session,)).fetchone()
        )
        with connect(model.store) as s:
            ok = (
                ok
                and intake.isolated_question(s, session, seq, cfg)
                and not s.execute("SELECT error FROM monitor").fetchone()[0]
            )
        if not ok:
            db.execute(
                """UPDATE desk_inbox SET note=note||' 自动答复暂停，请核对上下文、风险事项和授权'
                   WHERE session=? AND seq=?""",
                (session, seq),
            )
        db.execute(
            "UPDATE desk_outbox SET state=? WHERE session=? AND seq=?",
            ("提交结果未知" if ok else "转人工", session, seq),
        )
    if not ok:
        return
    result = model.submit_chat(
        "send",
        dict(
            confirmed=True,
            name=model.names.get(session),
            text="[AI] " + cfg["answer"],
            faqSeq=seq,
            policyVersion=cfg["revision"],
        ),
        session,
    )
    with connect(model.data, True) as db:
        db.execute(
            "UPDATE desk_outbox SET state=? WHERE session=? AND seq=?",
            (
                (
                    "已提交"
                    if result.get("submitted")
                    else "提交结果未知" if result.get("unknown") else "转人工"
                ),
                session,
                seq,
            ),
        )


def process(model, now=None):
    from wechat_console import connect

    now = now or int(time.time())
    with connect(model.data) as db:
        clients = [r[0] for r in db.execute("SELECT session FROM clients WHERE watching=1")]
    errors = 0
    for session in clients:
        if session in model.deleted:
            continue
        try:
            capture(model, session, now)
            with connect(model.data) as db:
                cfg = policy(db, session)
                batches = groups(db, session, cfg, now)
            for batch in batches:
                try:
                    body = read_group(model, batch)
                    finish(model, session, cfg, batch, body, now)
                except (ValueError, sqlite3.Error, OSError, TypeError, OverflowError, KeyError):
                    with connect(model.data, True) as db:
                        for r in batch:
                            n = r["attempts"]
                            db.execute(
                                """UPDATE desk_inbox SET state=?,attempts=attempts+1,retry=?,note='读取或登记失败'
                            WHERE session=? AND seq=? AND state IN ('待处理','重试')""",
                                (
                                    "重试" if n < len(RETRY) else "待复核",
                                    now + RETRY[min(n, len(RETRY) - 1)],
                                    session,
                                    r["seq"],
                                ),
                            )
            dispatch(model, session, now)
        except (OSError, sqlite3.Error, ValueError, TypeError, KeyError):
            errors += 1
            with connect(model.data, True) as db:
                db.execute(
                    "UPDATE desk_policy SET warning='处理异常，请核对监听进度' WHERE session=?",
                    (session,),
                )
    return errors


def enqueue(db, item, kind, now):
    db.execute(
        """INSERT OR IGNORE INTO desk_jobs(session,task,version,kind,state,created,updated)
                 VALUES(?,?,?,?,'排队中',?,?)""",
        (item["session"], item["id"], item["version"], kind, now, now),
    )


def metrics(db, start, end, session=None):
    tasks = [
        dict(r) for r in db.execute("SELECT * FROM tasks") if session is None or r["session"] == session
    ]
    opened = [r for r in tasks if start <= (r["created"] or r["updated"]) < end]
    costs = Counter()
    hours = Decimal()
    actual, finance = insights.activity(db, start, end, session)
    for r in opened:
        if r["parent"]:
            continue
        if r["fee"]:
            costs[r["currency"]] += Decimal(r["fee"])
        hours += Decimal(r["hours"] or 0)
    closed = count = 0
    times = []
    workloads = {}
    changes = 0
    for r in opened:
        if r["category"] == "故障":
            count += 1
            if r["status"] == "已完成":
                closed += 1
        row = db.execute("SELECT min(at) FROM changes WHERE task=? AND version>1", (r["id"],)).fetchone()
        if row[0] and r["created"]:
            times.append(max(0, row[0] - r["created"]))
        bucket = workloads.setdefault(
            (r["session"], r["project"]),
            dict(session=r["session"], project=r["project"], count=0, hours="0", changes=0),
        )
        bucket["count"] += 1
        bucket["hours"] = str(Decimal(bucket["hours"]) + Decimal(r["hours"] or 0))
        if r["category"] == "需求变更":
            bucket["changes"] += 1
            changes += 1
    delays, unanswered, stale = insights.response_metrics(db, opened, session, end)
    return dict(
        stale=stale,
        opened=len(opened),
        categories=dict(Counter(t["category"] for t in opened)),
        bugs=count,
        closedBugs=closed,
        hours=str(hours),
        spent=str(actual),
        finance=finance,
        activityByRevision=True,
        fees={k: str(v) for k, v in costs.items()},
        workloads=list(workloads.values()),
        changes=changes,
        firstReplyMinutes=round(sum(delays) / len(delays) / 60, 1) if delays else None,
        unanswered=unanswered,
        firstUpdateMinutes=round(sum(times) / len(times) / 60, 1) if times else None,
        pending=sum(r["status"] == "待确认" for r in tasks),
        blocked=sum(bool(r["blocker"]) and r["status"] not in ("已完成", "已归档") for r in tasks),
    )


def scheduled(model, now=None):
    from wechat_console import connect

    now = now or int(time.time())
    local = dt.datetime.fromtimestamp(now)
    with connect(model.data, True) as db:
        last = db.execute("SELECT stamp FROM desk_heartbeat").fetchone()
        if not last or now - last[0] >= 45:
            db.execute("REPLACE INTO desk_heartbeat VALUES(1,?)", (now,))
            # Model tasks are launched by a separate CLI. Never replay a paid call after a crash.
            db.execute(
                """UPDATE desk_jobs SET state='需复核',updated=?,result='长时间未返回，请核对模型及工作树，未自动重试'
                   WHERE state='运行中' AND provider!='' AND updated<?""",
                (now, now - 3600),
            )
        setting = db.execute("SELECT hour,since FROM desk_settings").fetchone()
        if not setting or setting["hour"] < 0:
            return
        today = local.date() - dt.timedelta(days=local.hour < setting["hour"])
        since = max(dt.date.fromtimestamp(setting["since"]), today - dt.timedelta(days=30))
        for offset in range((today - since).days + 1):
            day = since + dt.timedelta(days=offset)
            for period, begin in (
                ("日报", day - dt.timedelta(days=1)),
                ("周报", day - dt.timedelta(days=7)),
                ("月报", (day - dt.timedelta(days=1)).replace(day=1)),
            ):
                if period == "周报" and day.weekday() != 0 or period == "月报" and day.day != 1:
                    continue
                if db.execute(
                    "SELECT 1 FROM desk_reports WHERE period=? AND day=?", (period, day.isoformat())
                ).fetchone():
                    continue
                a, b = [int(dt.datetime.combine(d, dt.time()).timestamp()) for d in (begin, day)]
                summary = metrics(db, a, b)
                summary.pop("workloads")  # No customer identifiers in persisted aggregate reports.
                summary["staleCount"] = len(summary.pop("stale"))
                summary["from"] = begin.isoformat()
                summary["through"] = (day - dt.timedelta(days=1)).isoformat()
                db.execute(
                    "INSERT OR IGNORE INTO desk_reports VALUES(?,?,?,?)",
                    (period, day.isoformat(), now, json.dumps(summary, ensure_ascii=False)),
                )


def view(model, session=None):
    from wechat_console import connect

    now = int(time.time())
    where, params = (" WHERE session=?", (session,)) if session else ("", ())
    with connect(model.data) as db:
        db.execute("BEGIN")
        clients = [dict(r) for r in db.execute("SELECT * FROM clients" + where, params)]
        inbox = [
            dict(r)
            for r in db.execute(
                "SELECT * FROM desk_inbox" + where + " ORDER BY stamp DESC,seq DESC LIMIT 100", params
            )
        ]
        issues = [
            dict(r)
            for r in db.execute(
                "SELECT * FROM desk_inbox WHERE state IN ('待复核','重试','需人工')"
                + (" AND session=?" if session else "")
                + " ORDER BY seq DESC LIMIT 100",
                params,
            )
        ]
        counts = dict(
            db.execute("SELECT state,count(*) FROM desk_inbox" + where + " GROUP BY state", params)
        )
        jobs = [
            dict(r)
            for r in db.execute("SELECT * FROM desk_jobs" + where + " ORDER BY id DESC LIMIT 60", params)
        ]
        replies = [
            dict(r)
            for r in db.execute(
                "SELECT * FROM desk_outbox" + where + " ORDER BY created DESC LIMIT 60", params
            )
        ]
        profiles = {
            c["session"]: dict(
                c, **{k: v for k, v in policy(db, c["session"]).items() if k != "session"}
            )
            for c in clients
        }
        midnight = int(dt.datetime.combine(dt.date.fromtimestamp(now), dt.time()).timestamp())
        usage = [
            dict(r)
            for r in db.execute(
                """SELECT session,count(*) jobs,sum(input_bytes) bytes,
            sum(attempts) attempts,sum(state='失败') failures FROM desk_jobs WHERE created>=? AND provider!=''"""
                + (" AND session=?" if session else "")
                + " GROUP BY session",
                (midnight, *params),
            )
        ]
        for uid, profile in profiles.items():
            a = db.execute(
                "SELECT checked,due,recovered,problem FROM desk_audit WHERE session=?", (uid,)
            ).fetchone()
            profile["audit"] = dict(a) if a else {}
        report = db.execute("SELECT hour FROM desk_settings").fetchone()
        beat = db.execute("SELECT stamp FROM desk_heartbeat").fetchone()
        reports = (
            []
            if session
            else [
                dict(r, summary=json.loads(r["summary"]))
                for r in db.execute("SELECT * FROM desk_reports ORDER BY created DESC,day DESC LIMIT 45")
            ]
        )
        projects = insights.workload(
            db.execute("SELECT * FROM tasks" + where, params), dt.date.fromtimestamp(now).isoformat()
        )
        stats = metrics(db, now - 30 * 86400, now + 1, session)
    with connect(model.store) as store:
        monitor = dict(store.execute("SELECT checked,error FROM monitor").fetchone())
        for uid, c in profiles.items():
            c["backlog"] = (
                store.execute(
                    "SELECT count(*) FROM events WHERE session=? AND id>?", (uid, c["cursor"])
                ).fetchone()[0]
                if c["watching"]
                else 0
            )
    return dict(
        profiles=profiles,
        projects=projects,
        usage=usage,
        inbox=inbox,
        issues=issues,
        counts=counts,
        jobs=jobs,
        replies=replies,
        reports=reports,
        hour=report[0] if report else -1,
        stats=stats,
        monitor=monitor,
        now=now,
        heartbeat=max(getattr(model, "desk_beat", 0), beat[0] if beat else 0),
    )


def control(model, action, req):
    from wechat_console import connect

    session = ledger.text(req.get("session", ""), 256)
    if action == "desk":
        return view(model, session or None)
    now = int(time.time())
    with connect(model.data, True) as db:
        db.execute("BEGIN IMMEDIATE")
        if action == "schedule":
            h = req.get("hour")
            if type(h) is not int or not -1 <= h <= 23:
                raise ValueError()
            db.execute("REPLACE INTO desk_settings VALUES(1,?,?)", (h, now))
        elif not session:
            raise ValueError("请指定会话")
        elif action == "memory":
            client = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
            project = req.get("project")
            if project is None:
                project = ledger.default_project(model, session, client)
            return insights.memory(db, session, ledger.text(project, 100))
        elif action == "audit":
            if not db.execute(
                """UPDATE desk_audit SET due=0 WHERE session=?
                AND session IN (SELECT session FROM clients WHERE watching)""",
                (session,),
            ).rowcount:
                raise ValueError("请先开启持续处理")
        elif action == "evidence":
            item = ledger.get(db, session, req.get("id"))
            refs = [
                dict(r)
                for r in db.execute(
                    "SELECT * FROM desk_sources WHERE session=? AND task=? ORDER BY stamp,seq",
                    (session, item["id"]),
                )
            ]
            return dict(refs=refs)
        elif action == "takeover":
            minutes = req.get("minutes")
            if minutes not in (0, 15, 60, 480):
                raise ValueError()
            if not db.execute(
                """UPDATE desk_policy SET hold=?,revision=revision+1 WHERE session=?
                AND session IN (SELECT session FROM clients WHERE watching=1)""",
                (now + minutes * 60, session),
            ).rowcount:
                raise ValueError("该会话未开启持续处理")
        elif action == "retrycase":
            if not db.execute(
                """UPDATE desk_inbox SET state='待处理',retry=0,attempts=0,note=''
                            WHERE session=? AND seq=? AND state='待复核' AND task IS NULL""",
                (session, req.get("seq")),
            ).rowcount:
                raise ValueError()
        elif action == "retryjob":
            if not db.execute(
                """UPDATE desk_jobs SET state='排队中',updated=? WHERE id=? AND session=? AND state IN ('失败','需复核')
                               AND kind IN ('附件分析','项目排查')""",
                (now, req.get("id"), session),
            ).rowcount:
                raise ValueError()
        elif action == "ack":
            if not db.execute("UPDATE desk_policy SET warning='' WHERE session=?", (session,)).rowcount:
                raise ValueError("未找到客户档案")
        else:
            raise ValueError("未知操作")
    return {"ok": True}
