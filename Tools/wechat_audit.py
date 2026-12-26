"""Reconcile the bounded listener queue with per-shard, per-client local IDs."""

import datetime as dt
import json
import sqlite3
import time

import wechat_events as events
import wechat_intake as intake
import wechat_ledger as ledger
import wechat_history as history

GAP = "事件记录存在缺口，请按会话回查"
LIMIT = 300


def migrate(db):
    db.execute("""CREATE TABLE IF NOT EXISTS desk_audit(
        session TEXT PRIMARY KEY, positions TEXT, checked INTEGER DEFAULT 0,
        due INTEGER DEFAULT 0, recovered INTEGER DEFAULT 0, problem TEXT DEFAULT '',
        legacy INTEGER DEFAULT 0)""")
    db.execute("CREATE TABLE IF NOT EXISTS desk_alert(id INTEGER PRIMARY KEY,reason TEXT,stamp INTEGER)")
    db.execute("CREATE INDEX IF NOT EXISTS desk_seq ON desk_inbox(seq)")
    db.execute("CREATE INDEX IF NOT EXISTS desk_response ON desk_inbox(session,state,stamp)")
    db.execute("""INSERT OR IGNORE INTO desk_audit(session,positions,legacy)
        SELECT session,'{}',enabled_after FROM desk_policy JOIN clients USING(session) WHERE watching""")
    db.execute("""CREATE TRIGGER IF NOT EXISTS clear_audit AFTER DELETE ON clients BEGIN
        DELETE FROM desk_audit WHERE session=OLD.session; END""")


def positions(store, session):
    return dict(store.execute("SELECT shard,last_id FROM cursors WHERE session=?", (session,)))


def start(db, session, marks):
    db.execute("REPLACE INTO desk_audit(session,positions) VALUES(?,?)", (session, json.dumps(marks)))


def check(model, session, now=None, force=False):
    """Check one bounded page. Never move the live cursor or submit replies."""
    from wechat_console import connect
    from wechat_desk import MEDIA, policy

    now = now or int(time.time())
    with connect(model.data) as db:
        row = db.execute(
            """SELECT a.*,c.cursor FROM desk_audit a JOIN clients c USING(session)
              WHERE session=? AND watching""",
            (session,),
        ).fetchone()
        if not row or session in model.deleted or (not force and row["due"] > now):
            return False
        cfg = policy(db, session)
    try:
        with connect(model.store) as store:
            store.execute("BEGIN")
            high = store.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
            # A live event for this conversation must never turn into a historical replay.
            if store.execute("SELECT account FROM monitor").fetchone()[0] != model.account:
                raise ValueError("账号变化")
            cursor = row["cursor"]
            if high < cursor or store.execute("SELECT error FROM monitor").fetchone()[0]:
                return False
            if high > cursor:
                if store.execute(
                    "SELECT 1 FROM events WHERE session=? AND id>? LIMIT 1", (session, cursor)
                ).fetchone():
                    return False
                # A missing event could belong to this chat. Let capture mark a gap first.
                retained = store.execute("SELECT count(*) FROM events WHERE id>?", (cursor,)).fetchone()[
                    0
                ]
                if retained != high - cursor:
                    return False
            marks = positions(store, session)
        if model.account not in history._accounts_candidates(model.root.parent, None):
            raise ValueError("本地账号变化")
        last = json.loads(row["positions"])
        if not marks or any(marks.get(k, -1) < v for k, v in last.items()):
            raise ValueError("会话分库变化")
        table = events.table_for(session)
        incomplete = False
        records = []
        left = LIMIT
        for shard, end in sorted(marks.items()):
            low = last.get(shard, 0)
            if end <= low or not left:
                continue
            if not history._MESSAGE_DB_RE.fullmatch(shard):
                raise ValueError()
            with history._open_db(
                model.root / "message" / shard, model.root, events.load_keys(model.args.keys_file)
            ) as src:
                names = history._load_name2id(src)
                part = src.execute(
                    'SELECT local_id,create_time,real_sender_id,local_type FROM "%s" WHERE local_id>? AND local_id<=? ORDER BY local_id LIMIT ?'
                    % table,
                    (low, end, left),
                ).fetchall()
                # Deletions and ID gaps may be legitimate. Keep recoverable rows and flag uncertainty.
                boundary = part[-1][0] if len(part) == left else end
                if boundary - low != len(part):
                    incomplete = True
                for local, stamp, author, raw in part:
                    sender = names.get(author, "")
                    kind = raw & 0xFFFFFFFF
                    mine = sender == model.account
                    if stamp <= row["legacy"] or not (
                        mine or kind == 1 or (cfg["media"] and kind in MEDIA)
                    ):
                        continue
                    records.append((stamp, shard + "#" + str(local), sender, kind, mine))
                last[shard] = boundary
                left -= len(part)
        more = any(last.get(k, 0) < v for k, v in marks.items())
        with connect(model.data, True) as db:
            db.execute("BEGIN IMMEDIATE")
            if (
                policy(db, session)["revision"] != cfg["revision"]
                or not db.execute(
                    "SELECT 1 FROM desk_audit WHERE session=? AND positions=? AND checked=?",
                    (session, row["positions"], row["checked"]),
                ).fetchone()
            ):
                return False
            seq = min(0, db.execute("SELECT coalesce(min(seq),0) FROM desk_inbox").fetchone()[0])
            client = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
            current = ledger.default_project(model, session, client) if records else ""
            added = 0
            for stamp, ref, sender, kind, mine in sorted(records, reverse=True):
                seq -= 1
                count = db.execute(
                    """INSERT OR IGNORE INTO desk_inbox(session,ref,seq,sender,stamp,kind,state,note,project)
                    VALUES(?,?,?,?,?,?,?,'历史补录',?)""",
                    (
                        session,
                        ref,
                        seq,
                        sender,
                        stamp,
                        kind,
                        "人工接管" if mine else "待处理",
                        intake.project_for(db, session, ref, current),
                    ),
                ).rowcount
                if count and mine and not session.endswith("@chatroom") and now - 900 < stamp <= now:
                    db.execute(
                        "UPDATE desk_policy SET hold=max(hold,?) WHERE session=?", (stamp + 900, session)
                    )
                if count and not mine:
                    added += 1
            tomorrow = dt.datetime.fromtimestamp(now).date() + dt.timedelta(days=1)
            due = now + 5 if more else int(dt.datetime.combine(tomorrow, dt.time(0, 5)).timestamp())
            db.execute(
                """UPDATE desk_audit SET positions=?,checked=?,due=?,recovered=recovered+?,problem=''
                WHERE session=?""",
                (json.dumps(last), row["checked"] if more else now, due, added, session),
            )
            if incomplete:
                db.execute(
                    """UPDATE desk_policy SET warning='本机消息编号不连续，仅补录可读记录，请核对'
                    WHERE session=? AND warning IN ('',?)""",
                    (session, GAP),
                )
            elif not more and not row["legacy"]:
                db.execute(
                    "UPDATE desk_policy SET warning='' WHERE session=? AND warning=?", (session, GAP)
                )
        return True
    except (OSError, sqlite3.Error, ValueError, TypeError, KeyError):
        with connect(model.data, True) as db:
            db.execute(
                """UPDATE desk_audit SET due=?,problem='回查失败，5 分钟后重试，请核对本机历史'
                WHERE session=? AND positions=?""",
                (now + 300, session, row["positions"]),
            )
        return False


def run_due(model):
    from wechat_console import connect

    now = int(time.time())
    with connect(model.data) as db:
        pending = db.execute(
            """SELECT session,due,checked,positions FROM desk_audit JOIN clients USING(session)
            WHERE watching AND due<=? ORDER BY due,session LIMIT 10""",
            (now,),
        ).fetchall()
    for row in pending:
        if check(model, row["session"], now):
            continue
        # Yield this slot on the next pass without advancing the checkpoint or
        # shortening the five minute delay set by a failed history read.
        with connect(model.data, True) as db:
            db.execute(
                """UPDATE desk_audit SET due=?
                WHERE session=? AND due=? AND checked=? AND positions=?""",
                (now + 10, row["session"], row["due"], row["checked"], row["positions"]),
            )
    if now - getattr(model, "last_alert_check", 0) >= 90:
        model.last_alert_check = now
        alert(model, now)


def alert(model, now):
    """Local, generic desktop alert only. A single alert per incident, with cooldown."""
    from wechat_console import connect
    import subprocess

    with connect(model.data) as db:
        if not db.execute("SELECT 1 FROM clients WHERE watching").fetchone():
            return
        pending = db.execute(
            """SELECT 1 FROM desk_inbox i JOIN clients c USING(session)
           LEFT JOIN tasks t ON t.id=i.task WHERE c.watching AND (i.state='待复核'
           OR i.state='需人工' AND t.status='待确认'
           OR i.state IN ('重试','待处理') AND i.stamp<?) LIMIT 1""",
            (now - 900,),
        ).fetchone()
        problem = db.execute(
            """SELECT 1 FROM desk_audit a JOIN clients c USING(session)
            JOIN desk_policy p USING(session) WHERE c.watching AND (a.problem!='' OR p.warning!='') LIMIT 1"""
        ).fetchone()
        previous = db.execute("SELECT reason,stamp FROM desk_alert WHERE id=1").fetchone()
    with connect(model.store) as store:
        scan = store.execute("SELECT error FROM monitor").fetchone()[0]
    disconnected = not model.bridge.probe()[1]
    reason = (
        "微信接口或监听异常"
        if disconnected or scan
        else "历史核对异常" if problem else "有消息需人工核对" if pending else ""
    )
    if reason == (previous[0] if previous else ""):
        return
    if reason and previous and now - previous[1] < 900:
        return
    if reason:
        # Never interpolate customer content or identifiers into notifications.
        subprocess.run(
            [
                "/usr/bin/osascript",
                "-e",
                f'display notification "{reason}，请查看运行监控" with title "会话簿客服中心"',
            ],
            capture_output=True,
            timeout=5,
            check=True,
        )
    with connect(model.data, True) as db:
        db.execute("REPLACE INTO desk_alert VALUES(1,?,?)", (reason, now if reason else previous[1]))
