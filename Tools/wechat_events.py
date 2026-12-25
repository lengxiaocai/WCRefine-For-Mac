"""macOS 微信消息库变更 -> 本机按会话和发送者过滤的持久事件流。"""

import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import signal
import sqlite3
import subprocess
import sys
import time

import wechat_history as history
from wechat_sqlcipher import load_keys


DEFAULT_STORE = Path.home() / "Library/Application Support/WCRSupport/events.sqlite"
MAX_EVENTS = 10000


def register(sub):
    watch = sub.add_parser("watch", help="持续监听指定账号的全部私聊和群聊（macOS）")
    watch.add_argument("--wechat-account", type=Path, required=True)
    watch.add_argument("--keys-file", type=Path, required=True)
    watch.add_argument("--self-wxid")
    watch.add_argument("--store", type=Path, default=DEFAULT_STORE)
    watch.add_argument("--background", action="store_true", help="以当前用户权限在后台启动，重复调用复用已有实例")
    watch.set_defaults(handler=run)

    events = sub.add_parser("events", help="读取本机新消息事件，每行一条 JSON")
    events.add_argument("--store", type=Path, default=DEFAULT_STORE)
    events.add_argument("--status", action="store_true", help="仅输出统计和上次扫描状态")
    events.add_argument("--session", help="私聊微信 ID 或群 ID")
    events.add_argument("--sender", help="发送者微信 ID，可与 --session 同用")
    events.add_argument("--incoming", action="store_true", help="排除自己发出的消息")
    events.add_argument("--after", type=int, help="从指定事件序号之后开始")
    events.add_argument("--limit", type=int, default=50, help="最近条数，指定 --after 时为每批条数")
    events.add_argument("--follow", action="store_true", help="持续输出，默认只输出启动后新增的事件")
    events.add_argument("--with-text", action="store_true", help="按需从原消息库读取文本或摘要")
    events.add_argument("--wechat-account", type=Path)
    events.add_argument("--keys-file", type=Path)
    events.set_defaults(handler=read)


def table_for(session):
    return "Msg_" + hashlib.md5(session.encode()).hexdigest()


def initialize(store):
    store.executescript("""
        CREATE TABLE IF NOT EXISTS monitor(
            id INTEGER PRIMARY KEY CHECK(id=1), account TEXT, checked INTEGER, error TEXT
        );
        CREATE TABLE IF NOT EXISTS cursors(
            shard TEXT, session TEXT, last_id INTEGER, PRIMARY KEY(shard, session)
        );
        CREATE TABLE IF NOT EXISTS events(
            id INTEGER PRIMARY KEY AUTOINCREMENT, shard TEXT, session TEXT,
            sender TEXT, outgoing INTEGER, time INTEGER, local_type INTEGER, local_id INTEGER
        );
        CREATE INDEX IF NOT EXISTS by_session ON events(session, id);
        CREATE INDEX IF NOT EXISTS by_sender ON events(sender, id);
    """)


def collect(source, store, shard, account, baseline):
    """只在递增的 local_id 范围内拉取元数据。正文不进入队列。"""
    names = history._load_name2id(source)
    if not names:
        raise ValueError("Name2Id 不可用")
    sessions = {table_for(v): v for v in names.values()}
    cursors = dict(store.execute("SELECT session,last_id FROM cursors WHERE shard=?", (shard,)))
    seq = dict(source.execute("SELECT name,seq FROM sqlite_sequence WHERE name GLOB 'Msg_*'"))
    pending = []
    updates = []
    missing = 0
    for table, high in seq.items():
        session = sessions.get(table)
        if not session:
            missing += 1
            continue
        previous = cursors.get(session, 0)
        if high == previous:
            continue
        if not baseline:
            # 重建的表可能从 1 开始编号。新会话和新分库也从头读取。
            low = previous if previous < high else 0
            rows = source.execute(
                'SELECT local_id,real_sender_id,create_time,local_type FROM "%s" '
                'WHERE local_id>? AND local_id<=? ORDER BY local_id' % table, (low, high))
            for local_id, sender_id, created, kind in rows:
                sender = names.get(sender_id)
                pending.append((shard, session, sender, int(sender == account),
                                created, kind, local_id))
        updates.append((shard, session, high))
    return updates, pending, missing


def stamp(path):
    try:
        st = path.stat()
        return st.st_ino, st.st_size, st.st_mtime_ns
    except FileNotFoundError:
        return None


def signature(path):
    return stamp(path), stamp(Path(str(path) + "-wal"))


def scan(store, db, keys_file, self_wxid, seen):
    """原子提交事件和进度。某个分库暂不可读时，其余分库继续接收。"""
    previous = store.execute("SELECT account FROM monitor WHERE id=1").fetchone()
    paths = history._message_db_paths(db)
    changed = {p: signature(p) for p in paths}
    changed = {p: sig for p, sig in changed.items() if seen.get(p) != sig}
    if not changed:
        return
    keys = load_keys(keys_file)
    account = previous[0] if previous else None
    candidates = history._accounts_candidates(db.parent, self_wxid)
    if account and account not in candidates:
        raise ValueError("每个账号需要独立的事件库")
    good, errors, pending, updates = {}, [], [], []
    for path, sig in changed.items():
        try:
            with history._open_db(path, db, keys) as source:
                if not account:
                    account = history._resolve_self_username(candidates, history._load_name2id(source))
                cursors, events, missing = collect(source, store, path.name, account, not previous)
            if signature(path) != sig:
                errors.append("busy")
                continue
            updates.extend(cursors)
            pending.extend(events)
            if missing:
                errors.append("unmapped")
            else:
                good[path] = sig
        except (ValueError, sqlite3.Error, OSError) as exc:
            errors.append(type(exc).__name__)
    if not previous and errors:
        # 首次启动必须为所有已有分库建立基线，防止恢复时重放历史。
        raise ValueError("初始化消息库失败 " + ",".join(errors))
    pending.sort(key=lambda row: (row[4], row[6]))
    with store:
        store.executemany("REPLACE INTO cursors VALUES(?,?,?)", updates)
        store.executemany(
            "INSERT INTO events(shard,session,sender,outgoing,time,local_type,local_id) "
            "VALUES(?,?,?,?,?,?,?)", pending)
        if pending:
            store.execute("DELETE FROM events WHERE id<=(SELECT max(id) FROM events)-?", (MAX_EVENTS,))
        store.execute("REPLACE INTO monitor VALUES(1,?,?,?)",
                      (account, int(time.time()), ",".join(errors)))
    seen.update(good)


@contextlib.contextmanager
def notifications(paths):
    """先注册再扫描，避免扫描完成到开始等待之间漏掉写入。"""
    with contextlib.closing(select.kqueue()) as queue, contextlib.ExitStack() as stack:
        changes = []
        for path in paths:
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
            except FileNotFoundError:
                continue
            stack.callback(os.close, fd)
            changes.append(select.kevent(
                fd, filter=select.KQ_FILTER_VNODE, flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                fflags=select.KQ_NOTE_WRITE | select.KQ_NOTE_RENAME | select.KQ_NOTE_DELETE |
                       select.KQ_NOTE_EXTEND | select.KQ_NOTE_REVOKE))
        queue.control(changes, 0, 0)
        yield queue


def running_pid(path):
    try:
        with path.open("r") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                pid = f.read().strip()
                return int(pid) if pid.isdigit() else None
    except FileNotFoundError:
        pass
    return None


def background(args, lock):
    pid = running_pid(lock)
    if not pid:
        command = [sys.executable, "-B", str(Path(__file__).resolve().with_name("wechat_skill.py")),
                   "watch", "--wechat-account", str(args.wechat_account.absolute()),
                   "--keys-file", str(args.keys_file.absolute()), "--store", str(args.store.absolute())]
        if args.self_wxid:
            command.extend(["--self-wxid", args.self_wxid])
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, cwd="/", start_new_session=True,
                                   env={k: os.environ[k] for k in ("HOME", "PATH", "LANG") if k in os.environ})
        for _ in range(100):
            time.sleep(0.1)
            pid = running_pid(lock)
            if pid:
                break
            if process.poll() is not None:
                raise ValueError("启动失败，请前台运行 watch 检查权限、账号和密钥文件")
        if not pid:
            raise ValueError("启动未完成，请稍后用 events --status 检查")
    print(json.dumps({"pid": pid}))
    return 0


def run(args):
    os.umask(0o077)
    db, _ = history._resolve_account_paths(args.wechat_account)
    args.store.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = args.store.with_suffix(args.store.suffix + ".pid")
    if args.background:
        if args.store.exists():
            with contextlib.closing(history._connect_read_only(str(args.store))) as store:
                current = store.execute("SELECT account FROM monitor").fetchone()
                if current and current[0] not in history._accounts_candidates(db.parent, args.self_wxid):
                    raise ValueError("每个账号需要独立的事件库")
        return background(args, lock)

    with lock.open("a+") as owner, contextlib.closing(sqlite3.connect(args.store)) as store:
        try:
            fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("该事件库已在监听")
        owner.truncate(0)
        os.chmod(args.store, 0o600)
        initialize(store)
        return monitor(db, args, store, owner)


def monitor(db, args, store, owner):
    seen = {}
    stopped = False

    def stop(*_):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGTERM, stop)
    ready = False
    while not stopped:
        try:
            paths = [db / "message", args.keys_file]
            for path in history._message_db_paths(db):
                paths.extend((path, Path(str(path) + "-wal")))
            with notifications(paths) as queue:
                scan(store, db, args.keys_file, args.self_wxid, seen)
                if not ready:
                    # The optional console must never stop collection on a port/config error.
                    try:
                        import wechat_console
                        wechat_console.start_installed(args)
                    except (OSError, ValueError, sqlite3.Error, KeyError, ImportError):
                        print("本机管理台未能启动，消息监听继续运行", file=sys.stderr)
                    owner.write(str(os.getpid()))
                    owner.flush()
                    ready = True
                # 目录通知覆盖新分库和 WAL 重建。超时仅核对文件状态。
                if not stopped and queue.control(None, 1, 1):
                    time.sleep(0.12)
        except (ValueError, OSError, sqlite3.Error) as exc:
            if not ready:
                raise
            seen.clear()
            with store:
                store.execute("UPDATE monitor SET error=?", (type(exc).__name__,))
            time.sleep(5)
    return 0


def fetch(store, args, after):
    conditions, values = [], []
    for field in ("session", "sender"):
        value = getattr(args, field)
        if value is not None:
            conditions.append(field + "=?")
            values.append(value)
    if args.incoming:
        conditions.append("outgoing=0")
    if after is not None:
        conditions.append("id>?")
        values.append(after)
    sql = "SELECT * FROM events"
    if conditions:
        sql += " WHERE " + " AND ".join(conditions)
    sql += " ORDER BY id " + ("ASC" if after is not None else "DESC") + " LIMIT ?"
    rows = [dict(row) for row in store.execute(sql, values + [args.limit])]
    if after is None:
        rows.reverse()
    return rows


def add_text(rows, account, args):
    db, root = history._resolve_account_paths(args.wechat_account)
    if account not in history._accounts_candidates(root, None):
        raise ValueError("账号与事件库不一致")
    keys = load_keys(args.keys_file)
    for shard in {row["shard"] for row in rows}:
        if not history._MESSAGE_DB_RE.fullmatch(shard):
            raise ValueError("分库名无效")
        with history._open_db(db / "message" / shard, db, keys) as source:
            for row in rows:
                if row["shard"] != shard:
                    continue
                record = source.execute(
                    'SELECT message_content, WCDB_CT_message_content FROM "%s" '
                    'WHERE local_id=? AND create_time=?' % table_for(row["session"]),
                    (row["local_id"], row["time"])).fetchone()
                if not record:
                    row["text"] = None
                    continue
                text = history._decompress_content(*record)
                if row["session"].endswith("@chatroom") and text.startswith((row["sender"] or "") + ":\n"):
                    text = text.split(":\n", 1)[1]
                kind = row["local_type"]
                if history._split_msg_type(kind)[0] != 1:
                    # 引用的 XML 可能包含媒体凭据，不输出嵌套原文。
                    text = history._format_non_text(kind, text).split("\n  ↳", 1)[0]
                row["text"] = text


def read(args):
    if args.limit < 1 or (args.after is not None and args.after < 0):
        raise ValueError("--limit 应大于零，--after 不得小于零")
    if args.with_text and not (args.wechat_account and args.keys_file):
        raise ValueError("--with-text 需要 --wechat-account 和 --keys-file")
    with contextlib.closing(sqlite3.connect(args.store.absolute().as_uri() + "?mode=ro", uri=True)) as store:
        store.row_factory = sqlite3.Row
        state = store.execute("SELECT * FROM monitor").fetchone()
        if not state:
            raise ValueError("监听器正在建立基线")
        if args.status:
            stats = dict(store.execute(
                "SELECT count(*) AS events,min(id) AS oldest,max(id) AS latest FROM events").fetchone())
            stats.update(pid=running_pid(args.store.with_suffix(args.store.suffix + ".pid")),
                         checked=state["checked"], error=state["error"],
                         sessions=store.execute("SELECT count(DISTINCT session) FROM cursors").fetchone()[0])
            print(json.dumps(stats))
            return 0
        after = args.after
        if args.follow and after is None:
            after = store.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
        while True:
            with notifications([args.store]) if args.follow else contextlib.nullcontext() as queue:
                rows = fetch(store, args, after)
                if args.with_text and rows:
                    add_text(rows, state["account"], args)
                for row in rows:
                    after = row["id"]
                    row["account"] = state["account"]
                    row["outgoing"] = bool(row["outgoing"])
                    print(json.dumps(row, ensure_ascii=False), flush=True)
                if not args.follow:
                    return 0
                if len(rows) < args.limit:
                    queue.control(None, 1, 30)
