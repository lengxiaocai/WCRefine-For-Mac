"""Bind messages to projects, split distinct intents, and scope reply attribution."""

import re
import wechat_ledger as ledger


def migrate(db):
    columns = {r[1] for r in db.execute("PRAGMA table_info(desk_inbox)")}
    if "start_seq" not in {r[1] for r in db.execute("PRAGMA table_info(desk_policy)")}:
        db.execute("ALTER TABLE desk_policy ADD COLUMN start_seq INTEGER DEFAULT 0")
    if "project" not in columns:
        db.execute("ALTER TABLE desk_inbox ADD COLUMN project TEXT")
        db.execute(
            """UPDATE desk_inbox SET project=(SELECT project FROM clients c WHERE c.session=desk_inbox.session)
                      WHERE state IN ('待处理','重试','待复核')"""
        )
    db.execute("""CREATE TABLE IF NOT EXISTS desk_routes(session TEXT,shard TEXT,through_id INTEGER,
        project TEXT,PRIMARY KEY(session,shard,through_id))""")
    db.execute("""CREATE TRIGGER IF NOT EXISTS desk_clear_routes AFTER DELETE ON clients BEGIN
        DELETE FROM desk_routes WHERE session=OLD.session; END""")
    db.execute("""CREATE TABLE IF NOT EXISTS desk_responses(task INTEGER,stamp INTEGER,seq INTEGER,
        PRIMARY KEY(task,stamp,seq))""")
    db.execute("""CREATE TABLE IF NOT EXISTS desk_shared(task INTEGER,session TEXT,ref TEXT,
        PRIMARY KEY(task,session,ref))""")
    db.execute("""CREATE TRIGGER IF NOT EXISTS desk_clear_links AFTER DELETE ON tasks BEGIN
        DELETE FROM desk_responses WHERE task=OLD.id;
        DELETE FROM desk_shared WHERE task=OLD.id; END""")
    db.execute("""CREATE VIEW IF NOT EXISTS desk_sources AS
        SELECT task,session,ref,stamp,seq,kind,state,note FROM desk_inbox WHERE task IS NOT NULL
        UNION ALL SELECT s.task,i.session,i.ref,i.stamp,i.seq,i.kind,'已登记','同一消息拆分'
        FROM desk_shared s JOIN desk_inbox i ON i.session=s.session AND i.ref=s.ref""")
    db.execute("CREATE INDEX IF NOT EXISTS desk_risk ON tasks(session,status,severity)")


def close_project(db, session, marks, old_project):
    # Include events the listener has seen but the desk worker has not read yet.
    db.executemany(
        "INSERT OR IGNORE INTO desk_routes VALUES(?,?,?,?)",
        [(session, shard, high, old_project) for shard, high in marks.items()],
    )


def project_for(db, session, ref, current):
    if not re.fullmatch(r"message_[0-9]+[.]db#[0-9]{1,18}", ref):
        return current
    shard, local = ref.rsplit("#", 1)
    row = db.execute(
        """SELECT project FROM desk_routes WHERE session=? AND shard=? AND through_id>=?
                    ORDER BY through_id LIMIT 1""",
        (session, shard, int(local)),
    ).fetchone()
    return row[0] if row else current


# Keep context (device, reproduction, expected result, attachment) with its issue.
CONTEXT = re.compile(
    r"^(?:复现步骤|步骤|预期|实际|环境|版本|设备|补充|具体是|比如|例如|点击后|点进去|然后|还是|仍然|同样|也会|导致)"
)
SEPARATE = re.compile(r"^(?:另一个|另外|还有|再加|同时|其次|第[二三四五六七八九十]|\d+[.、)）])")
BREAK = re.compile(
    r"(?:[。；;\n]+|[，,](?=\s*(?:另|还有|再加|同时|希望|新增|需要|请增加|改为|改成|并新增|并增加)))"
)


def category(text):
    return next((k for k, pattern in ledger.RULES[:3] if re.search(pattern, text, re.I)), None)


def cases(rows, body):
    """A single source may support multiple tickets. Partition only on positive intent cues."""
    result = []
    current = []
    parts = []
    prior = None
    for row in rows:
        text = row["_body"]
        # A heading and its description are one request even when separated by punctuation.
        fragments = (
            BREAK.split(text, maxsplit=15) if row["kind"] == 1 or row.get("_transcribed") else [text]
        )
        for i in range(len(fragments) - 2, -1, -1):
            if re.fullmatch(
                r"(?:另一个|还有一个|另外一个|新增|第二个|第一个)?(?:需求|问题|故障|bug)\s*[:：]?",
                fragments[i].strip(),
                re.I,
            ):
                fragments[i : i + 2] = [fragments[i] + "，" + fragments[i + 1]]
        for fragment in fragments:
            line = fragment.strip()
            if not line and len(fragments) > 1:
                continue
            kind = category(line) if not CONTEXT.match(line) else None
            if (
                prior
                and kind
                and line not in parts
                and (
                    kind != prior
                    or SEPARATE.match(line)
                    or (kind == "需求" and re.search(r"新增|增加|希望|需要|加个|想要|支持", line))
                    or (
                        kind == "故障"
                        and re.search(
                            r"登录|导出|支付|打印|上传|打开|下载|保存|搜索|注册|页面|订单|图片|视频|消息|服务|数据丢失|宕机",
                            line,
                        )
                    )
                )
            ):
                result.append((current, "\n".join(parts)))
                current, parts = [], []
                prior = None
            if not current or current[-1]["ref"] != row["ref"]:
                current.append(row)
            if line and line not in parts:
                parts.append(line)
            if kind:
                prior = kind
        if not current or current[-1]["ref"] != row["ref"]:
            current.append(row)
    if current:
        result.append((current, "\n".join(parts)))
    # Never normalize punctuation into an exact FAQ match.
    if len(result) == 1:
        return [(rows, body)]
    return result


def matched_tasks(db, session, pieces):
    """Match each prior ticket once, even if several intents share the same source."""
    existing = {}
    for part, _ in pieces:
        for row in part:
            ref = row["ref"]
            if ref not in existing:
                existing[ref] = db.execute(
                    "SELECT id,detail,category FROM tasks WHERE session=? AND source=? ORDER BY id",
                    (session, ref),
                ).fetchall()
    result = [None] * len(pieces)
    used = set()
    # Reserve exact matches before matching manually edited or older unsplit items.
    for rank in range(3):
        for i, (part, text) in enumerate(pieces):
            if result[i] is not None:
                continue
            for row in part:
                match = next(
                    (
                        task
                        for task in existing[row["ref"]]
                        if task["id"] not in used
                        and (
                            rank == 2
                            or task["detail"] == text[:4000]
                            or (rank == 1 and task["category"] == category(text))
                        )
                    ),
                    None,
                )
                if match:
                    result[i] = match["id"]
                    used.add(match["id"])
                    break
    return result


def blocked(db, session):
    return bool(
        db.execute(
            """SELECT 1 FROM tasks t WHERE t.session=? AND t.status NOT IN ('已完成','已归档')
        AND (t.severity='P0' OR EXISTS (SELECT 1 FROM desk_inbox i WHERE i.task=t.id AND i.state='需人工')) LIMIT 1""",
            (session,),
        ).fetchone()
        or db.execute(
            """SELECT 1 FROM desk_jobs j JOIN tasks t ON j.task=t.id
               WHERE j.session=? AND j.kind='附件分析' AND j.state IN ('排队中','运行中','需复核','失败')
               AND t.status NOT IN ('已完成','已归档') LIMIT 1""",
            (session,),
        ).fetchone()
        or db.execute(
            """SELECT 1 FROM desk_inbox WHERE session=?
        AND state IN ('待处理','重试','待复核') LIMIT 1""",
            (session,),
        ).fetchone()
        or db.execute("SELECT 1 FROM desk_audit WHERE session=? AND problem!=''", (session,)).fetchone()
    )


def isolated_question(store, session, seq, cfg):
    # Check the full event stream, including media without permission to read its content.
    recent = store.execute(
        """SELECT id,time,outgoing FROM events WHERE session=? AND id>? ORDER BY id DESC LIMIT 2""",
        (session, cfg["start_seq"]),
    ).fetchall()
    if not recent or recent[0]["id"] != seq or recent[0]["outgoing"]:
        return False
    return (
        len(recent) == 1
        or recent[1]["outgoing"]
        or recent[0]["time"] - recent[1]["time"] > cfg["window"]
    )


def explicit_reply(db, session, ref, stamp):
    """A confirmed console submission only affects the selected source."""
    match = db.execute(
        """SELECT task FROM desk_sources WHERE session=? AND ref=?""", (session, ref)
    ).fetchall()
    if len(match) != 1:
        return
    task = match[0]["task"]
    db.execute("INSERT OR IGNORE INTO desk_responses VALUES(?,?,?)", (task, stamp, 2**63 - 1))
    db.execute(
        """UPDATE drafts SET status='已处理' WHERE session=? AND status='待审核'
        AND source IN (SELECT ref FROM desk_sources WHERE task=? AND stamp<=?)""",
        (session, task, stamp),
    )


def observe_group(db, session, stamp, seq):
    """No blanket acknowledgement or automatic handover for an ambiguous group message."""
    rows = db.execute(
        """SELECT DISTINCT t.id,i.sender,i.state FROM desk_inbox i JOIN tasks t ON i.task=t.id
        WHERE i.session=? AND t.status NOT IN ('已完成','已归档') AND i.stamp<=?
        AND i.seq<? AND i.stamp>=?""",
        (session, stamp, seq, stamp - 30 * 86400),
    ).fetchall()
    if not rows or len({r["sender"] for r in rows}) != 1 or not rows[0]["sender"]:
        return False
    if db.execute(
        """SELECT 1 FROM desk_inbox WHERE session=? AND seq<? AND state IN ('待处理','重试')
            AND sender!=?""",
        (session, seq, rows[0]["sender"]),
    ).fetchone():
        return False
    if db.execute(
        """SELECT 1 FROM desk_shared s JOIN tasks t ON t.id=s.task
            WHERE s.session=? AND t.status NOT IN ('已完成','已归档')""",
        (session,),
    ).fetchone():
        return False
    candidates = {r["id"] for r in rows}
    if len(candidates) > 1:
        # Sending a draft already marks it handled before the echo arrives. Never
        # assign that echo to the sole remaining draft of another open ticket.
        eligible = {r["id"] for r in rows if r["state"] != "需人工"}
        if len(eligible) != 1:
            return False
        pending = db.execute(
            """SELECT DISTINCT i.task FROM drafts d JOIN desk_inbox i
            ON i.session=d.session AND i.ref=d.source WHERE d.session=? AND d.status='待审核'
            AND d.created<=? AND i.seq<?""",
            (session, stamp, seq),
        ).fetchall()
        if len(pending) != 1 or pending[0][0] not in eligible:
            return False
        target = pending[0][0]
    else:
        target = rows[0]["id"]
    db.execute("INSERT OR IGNORE INTO desk_responses VALUES(?,?,?)", (target, stamp, seq))
    db.execute(
        """UPDATE drafts SET status='已忽略' WHERE session=? AND status='待审核' AND created<=?
        AND source IN (SELECT ref FROM desk_sources WHERE task=? AND seq<?)""",
        (session, stamp, target, seq),
    )
    return True
