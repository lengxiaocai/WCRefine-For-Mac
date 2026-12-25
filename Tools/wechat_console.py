"""Loopback-only console. No model, remote resources, or WeChat send capability."""
import contextlib
from collections import OrderedDict
import datetime as dt
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import sqlite3
import threading
import time

import wechat_events as events
import wechat_history as history
import wechat_image as images
from wechat_sqlcipher import load_keys

WEB = Path(__file__).with_name("wechat_web")
TASK_STATES = ("待处理", "进行中", "已完成", "已归档")
TYPES = ("跟进", "需求", "故障", "回访", "其他")
DRAFT_STATES = ("待审核", "已处理", "已忽略")


def clean(data, key, length=500, required=False):
    value = data.get(key, "")
    if not isinstance(value, str) or len(value) > length or "\x00" in value or (required and not value.strip()):
        raise ValueError("请检查输入内容或长度")
    return value.strip()


def enum(value, options):
    if value not in options:
        raise ValueError("选项无效")
    return value


@contextlib.contextmanager
def connect(path, writable=False):
    with contextlib.closing(sqlite3.connect(str(path) if writable else path.as_uri()+"?mode=ro",
                                            uri=not writable, timeout=4)) as db:
        db.row_factory = sqlite3.Row
        with db:
            yield db


def body(content, compression, session, sender, kind):
    try:
        text = history._decompress_content(content, compression)
        if session.endswith("@chatroom") and sender and text.startswith(sender + ":\n"):
            text = text.split(":\n", 1)[1]
        if history._split_msg_type(kind)[0] != 1:
            text = history._format_non_text(kind, text).split("\n  ↳", 1)[0]
        return text
    except (ValueError, TypeError, OverflowError):
        return "[内容暂不可读]"


class Console:
    def __init__(self, args):
        self.args = args
        self.root, _ = history._resolve_account_paths(args.wechat_account)
        self.store = args.store.absolute()
        self.data = self.store.with_name("console.sqlite")
        self.lock = threading.Lock()
        self.image_lock = threading.Lock()
        self.image_refs = OrderedDict()
        self.resolvers = OrderedDict()
        self.names, self.recent = {}, {}
        self.refresh_at = 0
        self.warning = ""
        with connect(self.store) as s:
            self.account = s.execute("SELECT account FROM monitor").fetchone()[0]
        with connect(self.data, True) as db:
            os.chmod(self.data, 0o600)
            db.executescript("""
                CREATE TABLE IF NOT EXISTS owner(account TEXT PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS prefs(session TEXT PRIMARY KEY, label TEXT, note TEXT,
                    pinned INTEGER, enabled INTEGER, keyword TEXT, answer TEXT, cursor INTEGER);
                CREATE TABLE IF NOT EXISTS tasks(id INTEGER PRIMARY KEY, session TEXT, title TEXT,
                    category TEXT, status TEXT, due TEXT, detail TEXT, source TEXT, updated INTEGER);
                CREATE TABLE IF NOT EXISTS drafts(id INTEGER PRIMARY KEY, session TEXT, sender TEXT,
                    answer TEXT, status TEXT, created INTEGER, source TEXT);
                CREATE TABLE IF NOT EXISTS reports(id INTEGER PRIMARY KEY, session TEXT,
                    content TEXT, created INTEGER);
            """)
            db.execute("INSERT OR IGNORE INTO owner VALUES(?)", (self.account,))
            if db.execute("SELECT count(*) FROM owner").fetchone()[0] != 1:
                raise ValueError("管理库账号不匹配")

    def index(self, force=False):
        with self.lock:
            if not force and time.monotonic() < self.refresh_at:
                return
            keys = load_keys(self.args.keys_file)
            with history._open_db(self.root/"contact/contact.db", self.root, keys) as db:
                self.names = {u: r or n or a or u for u, r, n, a in db.execute(
                    "SELECT username,remark,nick_name,alias FROM contact") if u}
            latest = {}
            for path in history._message_db_paths(self.root):
                with history._open_db(path, self.root, keys) as db:
                    tables = {events.table_for(v):v for v in history._load_name2id(db).values()}
                    for table, in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Msg_*'"):
                        session = tables.get(table)
                        if not session:
                            continue
                        row = db.execute('SELECT create_time FROM "%s" ORDER BY local_id DESC LIMIT 1' % table).fetchone()
                        if row:
                            latest[session] = max(latest.get(session, 0), row[0])
            self.recent = latest
            self.refresh_at = time.monotonic() + 600

    def overview(self, refresh=False):
        self.index(refresh)
        with connect(self.store) as db:
            state = dict(db.execute("SELECT checked,error FROM monitor").fetchone())
            sessions = {r[0] for r in db.execute("SELECT DISTINCT session FROM cursors")}
            changes = {r[0]:r[1:] for r in db.execute("SELECT session,max(id),max(time) FROM events GROUP BY session")}
        state["pid"] = events.running_pid(Path(str(self.store)+".pid"))
        state["warning"] = self.warning
        try:
            with (self.store.parent/"events-login.plist").open("rb") as f:
                state["login"] = plistlib.load(f)["state"]
        except (OSError, KeyError, plistlib.InvalidFileException):
            state["login"] = ""
        with connect(self.data) as db:
            prefs = {r["session"]:dict(r) for r in db.execute("SELECT * FROM prefs")}
            tasks = [dict(r) for r in db.execute("SELECT * FROM tasks ORDER BY updated DESC,id DESC")]
            drafts = [dict(r) for r in db.execute("SELECT * FROM drafts ORDER BY id DESC")]
            reports = [dict(r) for r in db.execute("SELECT * FROM reports ORDER BY id DESC")]
        result = []
        for session in sessions:
            p = prefs.get(session, {})
            seq, stamp = changes.get(session, (0, 0))
            result.append(dict(id=session, name=self.names.get(session, session), prefs=p,
                               seq=seq, time=max(stamp,self.recent.get(session,0))))
        result.sort(key=lambda r: (r["prefs"].get("pinned",0), r["time"], r["seq"]), reverse=True)
        return dict(state=state, sessions=result, tasks=tasks, drafts=drafts, reports=reports)

    def messages(self, session, days, query, limit):
        self.index()
        cutoff = int(time.time()) - days*86400 if days else 0
        keys = load_keys(self.args.keys_file)
        table = events.table_for(session)
        rows = []
        for path in history._message_db_paths(self.root):
            with history._open_db(path, self.root, keys) as db:
                if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone():
                    continue
                names = history._load_name2id(db)
                hits = 0
                packed = ("packed_info_data" if "packed_info_data" in history._table_columns(db,table)
                          else "NULL")
                for i,t,k,s,c,z,attachment in db.execute(
                    'SELECT local_id,create_time,local_type,real_sender_id,message_content,'
                    'WCDB_CT_message_content,CASE WHEN (local_type&4294967295)=3 THEN %s END FROM "%s" '
                    'WHERE create_time>=? ORDER BY create_time DESC,local_id DESC' % (packed,table),
                    (cutoff,)):
                    sender = names.get(s,"")
                    text = body(c,z,session,sender,k)
                    who = "我" if sender == self.account else self.names.get(sender, sender or "未知发送者")
                    if query and query not in (text+" "+who+" "+sender).casefold():
                        continue
                    rows.append(dict(ref=path.name+"#"+str(i), time=t, sender=sender, who=who,
                                     mine=sender==self.account, text=text, kind=k & 0xffffffff))
                    if rows[-1]["kind"] == 3:
                        digest = images.extract_md5_from_packed_info(attachment)
                        if not digest:
                            try:
                                xml = history._decompress_content(c,z)
                                match = re.search(r'\bmd5=["\x27]([0-9a-fA-F]{32})["\x27]',xml)
                                digest = match[1].lower() if match else None
                            except ValueError:
                                digest = None
                        if digest:
                            with self.lock:
                                key = (session,rows[-1]["ref"])
                                self.image_refs[key] = digest
                                self.image_refs.move_to_end(key)
                                if len(self.image_refs) > 12000:
                                    self.image_refs.popitem(last=False)
                    hits += 1
                    if hits > limit:
                        break
        rows.sort(key=lambda x:x["time"], reverse=True)
        return dict(rows=rows[:limit][::-1], more=len(rows)>limit)

    def picture(self, session, ref, thumb):
        # Only accept references from previously returned messages, never browser paths.
        with self.lock:
            digest = self.image_refs.get((session,ref))
        if not digest:
            return {"error":"图片索引不可用，请刷新会话"}
        with self.image_lock:
            if session not in self.resolvers:
                self.resolvers[session] = images.ImageResolver(self.root,session,self.store.parent)
                if len(self.resolvers) > 8:
                    self.resolvers.popitem(last=False)
            resolver = self.resolvers[session]
            result = resolver.resolve(content_text=digest, in_memory=True, thumbnail=thumb, session_only=True)
        if "image_bytes" in result:
            return result
        if not result.get("image_dat_paths"):
            return {"error":"本机没有图片，请在微信打开后重试"}
        if "wxgf" in result.get("image_error",""):
            return {"error":"本机仅有微信专用格式"}
        return {"error":"图片暂时无法读取，请重试"}

    def process_rules(self):
        with connect(self.data) as db:
            rules = db.execute("SELECT * FROM prefs WHERE enabled=1").fetchall()
        for rule in rules:
            session = rule["session"]
            with connect(self.store) as s:
                rows = [dict(r) for r in s.execute(
                    "SELECT * FROM events WHERE session=? AND id>? AND outgoing=0 AND (local_type & 4294967295)=1 "
                    "ORDER BY id LIMIT 200", (session,rule["cursor"]))]
            if not rows:
                continue
            events.add_text(rows, self.account, self.args)
            with connect(self.data,True) as db:
                if not db.execute("UPDATE prefs SET cursor=? WHERE session=? AND cursor=? AND enabled=1 "
                                  "AND keyword=? AND answer=?", (rows[-1]["id"],session,rule["cursor"],
                                                                rule["keyword"],rule["answer"])).rowcount:
                    continue
                for row in rows:
                    if row["sender"] and rule["keyword"].casefold() in (row["text"] or "").casefold():
                        db.execute("INSERT OR IGNORE INTO drafts VALUES(?,?,?,?,?,?,?)",
                                   (row["id"],session,row["sender"],rule["answer"],"待审核",row["time"],
                                    row["shard"]+"#"+str(row["local_id"])))

    def handle(self, action, request):
        if action == "overview":
            return self.overview(request.get("refresh") is True)
        session = clean(request,"session",256,True)
        with connect(self.store) as s:
            if not s.execute("SELECT 1 FROM cursors WHERE session=?", (session,)).fetchone():
                raise ValueError("未找到此会话")
            current = s.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
        if action == "image":
            return self.picture(session,clean(request,"ref",100,True),request.get("thumbnail") is True)
        if action == "messages":
            return self.messages(session,enum(request.get("days",0),(0,1,7,30)),
                                 clean(request,"query",128).casefold(),enum(request.get("limit",80),(80,300,1000,5000)))
        now = int(time.time())
        with connect(self.data,True) as db:
            if action == "prefs":
                enabled = request.get("enabled") is True
                keyword = clean(request,"keyword",100,enabled)
                answer = clean(request,"answer",1000,enabled)
                db.execute("""INSERT INTO prefs VALUES(?,?,?,?,?,?,?,?)
                    ON CONFLICT(session) DO UPDATE SET label=excluded.label,note=excluded.note,
                    pinned=excluded.pinned,enabled=excluded.enabled,keyword=excluded.keyword,answer=excluded.answer,
                    cursor=CASE WHEN prefs.enabled AND excluded.enabled AND prefs.keyword=excluded.keyword
                    AND prefs.answer=excluded.answer THEN prefs.cursor ELSE excluded.cursor END""",
                           (session,clean(request,"label",50),clean(request,"note",1000),
                            request.get("pinned") is True,enabled,keyword,answer,current))
            elif action == "task":
                due = clean(request,"due",10)
                if due:
                    dt.date.fromisoformat(due)
                values = (clean(request,"title",120,True),enum(request.get("category"),TYPES),
                          enum(request.get("status"),TASK_STATES),due,clean(request,"detail",4000))
                if request.get("id"):
                    if not db.execute("UPDATE tasks SET title=?, category=?,status=?,due=?,detail=?,updated=? "
                                      "WHERE id=? AND session=?",values+(now,request["id"],session)).rowcount:
                        raise ValueError("事项不存在")
                else:
                    db.execute("INSERT INTO tasks VALUES(NULL,?,?,?,?,?,?,?,?)",
                               (session,)+values+(clean(request,"source",100),now))
            elif action == "draft":
                if not db.execute("UPDATE drafts SET answer=?,status=? WHERE id=? AND session=?",
                                  (clean(request,"answer",1000,True),enum(request.get("status"),DRAFT_STATES),
                                   request.get("id"),session)).rowcount:
                    raise ValueError("草稿不存在")
            elif action == "report":
                db.execute("INSERT INTO reports VALUES(NULL,?,?,?)",(session,clean(request,"content",16000,True),now))
            else:
                raise ValueError("未知操作")
        return {"ok":True}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, content, mime="application/json", thumbnail=False):
        data = content if isinstance(content,bytes) else json.dumps(content,ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type",mime if mime.startswith("image/") else mime+"; charset=utf-8")
        if thumbnail:
            self.send_header("X-Thumbnail","1")
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Referrer-Policy","no-referrer")
        self.send_header("Content-Security-Policy","default-src 'self'; img-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        files = {"/":("index.html","text/html"),"/app.js":("app.js","text/javascript"),"/app.css":("app.css","text/css"),"/logo.svg":("logo.svg","image/svg+xml")}
        if self.headers.get("Host") != self.server.host or self.path not in files:
            return self.reply(404,{})
        name,mime = files[self.path]
        self.reply(200,(WEB/name).read_bytes(),mime)

    def do_POST(self):
        if (self.headers.get("Host") != self.server.host or
                self.headers.get("Origin") != "http://"+self.server.host or
                not hmac.compare_digest(self.headers.get("Authorization","").encode(), self.server.secret)):
            return self.reply(403,{"error":"请使用本机的管理台入口重新打开"})
        try:
            length = int(self.headers.get("Content-Length","0"))
            if not 0 < length <= 100000:
                raise ValueError()
            data = json.loads(self.rfile.read(length))
            if not isinstance(data,dict):
                raise ValueError()
            result = self.server.console.handle(self.path.removeprefix("/api/"), data)
        except (ValueError,TypeError,sqlite3.Error,OSError,KeyError):
            return self.reply(400,{"error":"操作失败，请检查输入内容、微信目录与账号权限"})
        if self.path == "/api/image":
            if "image_bytes" not in result:
                return self.reply(404,result)
            mime = {"jpg":"jpeg","tif":"tiff"}.get(result["image_format"],result["image_format"])
            return self.reply(200,result["image_bytes"],"image/"+mime,result["thumbnail"])
        self.reply(200,result)


def serve(args, port=18768):
    console = Console(args)
    server = ThreadingHTTPServer(("127.0.0.1",port),Handler)
    server.host = "127.0.0.1:%d" % server.server_port
    server.console = console
    token = secrets.token_urlsafe(32)
    server.secret = ("Bearer "+token).encode()
    entry = console.store.parent/"微信会话管理.html"
    tmp = entry.with_suffix(".tmp")
    with tmp.open("w") as file:
        os.fchmod(file.fileno(),0o600)
        file.write('<!doctype html><meta charset=utf-8><title>微信会话管理</title>'
                   '<script>location.replace("http://%s/#%s")</script>' % (server.host,token))
    tmp.replace(entry)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    return server


def start_installed(args):
    """Only the configured account opts into the console on watcher startup."""
    config = args.store.parent/"events-config.plist"
    if args.store != events.DEFAULT_STORE or not config.is_file():
        return
    with config.open("rb") as f:
        prefs = plistlib.load(f)
    root, _ = history._resolve_account_paths(args.wechat_account)
    if not prefs.get("Console") or root.resolve() != Path(prefs["Database"]):
        return
    server = serve(args)
    def rules():
        while True:
            try:
                with events.notifications([args.store]) as queue:
                    server.console.process_rules()
                    server.console.warning = ""
                    queue.control(None,1,30)
            except (ValueError, OSError, sqlite3.Error):
                server.console.warning = "拟稿读取失败，将自动重试"
                time.sleep(10)
    threading.Thread(target=rules,daemon=True).start()
