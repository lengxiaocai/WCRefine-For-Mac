"""Loopback-only console. Client mutations go through the authenticated WCRefine plugin."""
import contextlib
from collections import OrderedDict, namedtuple
import datetime as dt
import hashlib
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
import wechat_expressions as expressions
import wechat_native
import wechat_share
import wechat_direct
import wechat_reply
import wechat_voice_notes as voice_notes
import wechat_voice
import wechat_ledger as ledger
import wechat_desk as desk
import wechat_intake as intake
import wechat_jobs
import wechat_audit
import wechat_cards as cards
import wechat_history as history
import wechat_image as images
from wechat_sqlcipher import load_keys

WEB = Path(__file__).with_name("wechat_web")
DRAFT_STATES = ("待审核", "已处理", "已忽略")
ImageRef = namedtuple("ImageRef", "digests server_id")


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
        self.attachments = cards.Attachments(self.root, args.keys_file)
        self.image_lock = threading.Lock()
        self.image_refs = OrderedDict()
        self.image_requests = OrderedDict()
        self.resolvers = OrderedDict()
        self.names, self.recent = {}, {}
        self.avatars = {}
        self.contact_revision = None
        self.session_flags = {}
        self.group_tiles = {}
        self.visible = set()
        self.deleted = set()
        self.avatar_slots = threading.BoundedSemaphore(4)
        self.refresh_at = 0
        self.warning = ""
        self.desk_beat = 0
        with connect(self.store) as s:
            self.account = s.execute("SELECT account FROM monitor").fetchone()[0]
        self.reply_scope = hashlib.sha256(("console-reply:" + self.account).encode()).hexdigest()
        self.bridge = wechat_native.Bridge(self.root, self.account)
        self.command_lock = threading.Lock()
        self.share_lock = threading.Lock()
        with connect(self.data, True) as db:
            os.chmod(self.data, 0o600)
            db.executescript("""
                CREATE TABLE IF NOT EXISTS owner(account TEXT PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS deletion_requests(
                    session TEXT PRIMARY KEY, requested INTEGER, include_records INTEGER);
                CREATE TABLE IF NOT EXISTS read_marks(session TEXT PRIMARY KEY, seq INTEGER,
                    unread INTEGER, cleared INTEGER);
                CREATE TABLE IF NOT EXISTS prefs(session TEXT PRIMARY KEY, label TEXT, note TEXT,
                    pinned INTEGER, enabled INTEGER, keyword TEXT, answer TEXT, cursor INTEGER);
                CREATE TABLE IF NOT EXISTS tasks(id INTEGER PRIMARY KEY, session TEXT, title TEXT,
                    category TEXT, status TEXT, due TEXT, detail TEXT, source TEXT, updated INTEGER);
                CREATE TABLE IF NOT EXISTS drafts(id INTEGER PRIMARY KEY, session TEXT, sender TEXT,
                    answer TEXT, status TEXT, created INTEGER, source TEXT);
                CREATE TABLE IF NOT EXISTS reports(id INTEGER PRIMARY KEY, session TEXT,
                    content TEXT, created INTEGER);
            """)
            db.execute("BEGIN IMMEDIATE")
            owners = db.execute("SELECT account FROM owner").fetchall()
            if owners and (len(owners) != 1 or owners[0][0] != self.account):
                raise ValueError("管理库账号不匹配")
            ledger.migrate(db)
            voice_notes.migrate(db)
            db.execute("INSERT OR IGNORE INTO owner VALUES(?)", (self.account,))

    def index(self, force=False):
        with self.lock:
            if not force and time.monotonic() < self.refresh_at:
                return
            keys = load_keys(self.args.keys_file)
            with history._open_db(self.root/"contact/contact.db", self.root, keys) as db:
                cols = history._table_columns(db,"contact")
                extra = ",".join(k if k in cols else "NULL" for k in ("small_head_url","big_head_url"))
                names, avatars = {}, {}
                for u,r,n,a,small,big in db.execute("SELECT username,remark,nick_name,alias,"+extra+" FROM contact"):
                    if u:
                        names[u]=r or n or a or u
                        if small or big:
                            avatars[u]=small or big
                # Some rooms have no standalone URL. Keep only a bounded set of
                # actual members, in a stable order, for the browser's group grid.
                tiles = {}
                if "id" in cols and {"room_id","member_id"} <= history._table_columns(db,"chatroom_member"):
                    for room,member in db.execute("""
                        SELECT g.username,m.username FROM chatroom_member AS membership
                        JOIN contact AS g ON g.id=membership.room_id
                        JOIN contact AS m ON m.id=membership.member_id
                        WHERE g.username LIKE '%@chatroom'
                        ORDER BY membership.room_id,membership.member_id
                    """):
                        url = avatars.get(member)
                        if not url or member.endswith("@chatroom"):
                            continue
                        group = tiles.setdefault(room, [])
                        if len(group)<9 and url not in group:
                            group.append(url)
                self.names,self.avatars,self.group_tiles=names,avatars,tiles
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

    def contact_flags(self, sessions):
        path = self.root/"contact/contact.db"
        revision = (events.signature(path), frozenset(sessions))
        with self.lock:
            if self.contact_revision == revision:
                return self.session_flags
            keys = load_keys(self.args.keys_file)
            flags = {}
            with history._open_db(path, self.root, keys) as db:
                cols = history._table_columns(db, "contact")
                fields = ",".join(c if c in cols else "NULL" for c in ("chat_room_notify", "flag"))
                ids = list(sessions)
                for start in range(0, len(ids), 500):
                    chunk = ids[start:start+500]
                    sql = "SELECT username," + fields + " FROM contact WHERE username IN (" + ",".join("?"*len(chunk)) + ")"
                    for uid, notify, flag in db.execute(sql, chunk):
                        flag = flag if isinstance(flag, int) else 0
                        group = uid.endswith("@chatroom")
                        muted = notify == 0 if group else bool(flag & 0x200)
                        flags[uid] = (muted, bool(flag & 0x800), group and bool(flag & 0x10000000))
            self.session_flags, self.contact_revision = flags, revision
            return flags

    def revision(self):
        with connect(self.store) as db:
            n, error = db.execute("SELECT (SELECT coalesce(max(id),0) FROM events),error FROM monitor").fetchone()
        # Reading a chat in WeChat changes only the session index, not the message log.
        stamps = []
        for path in self.index_files():
            try:
                stat = path.stat()
                stamps.append(str(stat.st_mtime_ns))
            except OSError:
                stamps.append("0")
        return "-".join([str(n), str(self.data.stat().st_mtime_ns), error or ""] + stamps)

    def index_files(self):
        return tuple(self.root / name / (name + suffix)
                     for name in ("session", "contact") for suffix in (".db", ".db-wal"))

    def wait_for_change(self, cursor, timeout=22):
        # Register before checking the cursor. An update between requests is not lost.
        deadline = time.monotonic()+timeout
        paths = [self.store, self.data]
        paths += [p for p in self.index_files() if not p.is_symlink() and os.access(p, os.R_OK)]
        with events.notifications(paths) as queue:
            while self.revision() == cursor:
                remaining=deadline-time.monotonic()
                if remaining<=0:
                    return {"changed":False}
                queue.control(None,2,min(remaining,1.0))
        return {"changed":True}

    def previews(self, sessions, unread=None, deleted=None, ordering=None):
        """Use only the short summaries already provided by WeChat, never cache them on disk."""
        path = self.root / "session/session.db"
        previews = {}
        if not path.is_file() or path.is_symlink():
            return previews
        try:
            with history._open_db(path, self.root, load_keys(self.args.keys_file)) as db:
                if deleted is not None and {"username", "delete_time"} <= history._table_columns(db, "SessionDeleteTable"):
                    # A hidden row or an unread-count change is never proof of deletion.
                    deleted.update({uid:ts for uid, ts in db.execute("""
                        SELECT d.username,d.delete_time FROM SessionDeleteTable d
                        WHERE NOT EXISTS (SELECT 1 FROM SessionTable s WHERE s.username=d.username)
                    """) if uid in sessions and isinstance(ts, int)})
                fields = ("username", "summary", "last_msg_type", "last_msg_sub_type",
                          "last_msg_sender", "last_sender_display_name", "unread_count", "last_clear_unread_timestamp",
                          "sort_timestamp", "last_timestamp", "is_hidden")
                columns = history._table_columns(db, "SessionTable")
                projection = ",".join(f if f in columns else "NULL" for f in fields)
                for uid, summary, kind, sub, sender, display, count, cleared, sort, last, hidden in db.execute(
                    "SELECT " + projection + " FROM SessionTable"
                ):
                    if uid not in sessions:
                        continue
                    if ordering is not None:
                        last = last if isinstance(last, int) and last > 0 else 0
                        sort = sort if isinstance(sort, int) and sort > 0 else last
                        ordering[uid] = (sort, last, bool(hidden))
                    if unread is not None and isinstance(count, int):
                        unread[uid] = (max(0, count), cleared if isinstance(cleared, int) else 0)
                    if summary is None and kind is None:
                        continue
                    base = history._split_msg_type(kind)[0]
                    text = cards.safe_text(summary, 128) if isinstance(summary, str) else ""
                    if text.startswith("<") or not text:
                        label = cards.APP.get(sub, "分享") if base == 49 else cards.LABEL.get(base, "消息")
                        text = "[" + label + "]"
                    who = "我" if sender == self.account else (display or self.names.get(sender, ""))
                    if (uid.endswith("@chatroom") and isinstance(who, str) and who and base not in (10000, 10002)
                            and not text.startswith((who + "：", who + ":"))):
                        text = who + "：" + text
                    previews[uid] = " ".join(text.split())[:96]
        except (ValueError, OSError, sqlite3.Error):
            pass  # Optional index. Browsing history must still work without it.
        return previews

    def sync_deletions(self, deleted):
        """Clean console data only after a fresh native deletion for an explicit request."""
        now = int(time.time())
        completed = []
        with connect(self.data, True) as db:
            requests = db.execute("SELECT * FROM deletion_requests").fetchall()
            for row in requests:
                uid = row["session"]
                start = row["requested"]
                when = deleted.get(uid, 0)
                if start <= when <= start + 300:
                    completed.append(uid)
                    for table in ("prefs", "read_marks", "drafts", "voice_notes"):
                        db.execute("DELETE FROM " + table + " WHERE session=?", (uid,))
                    if row["include_records"]:
                        for table in ("tasks", "reports", "clients", "project_plans","desk_policy","desk_inbox","desk_jobs","desk_outbox"):
                            db.execute("DELETE FROM " + table + " WHERE session=?", (uid,))
                    elif db.execute("SELECT 1 FROM clients WHERE session=?", (uid,)).fetchone():
                        # Revoke automation without discarding retained project and contract notes.
                        ledger.profile(db, uid, dict(watching=False, media=False, question="", answer=""), 0)
                    # Keep the scanner's high-water mark so it cannot replay old messages.
                    with connect(self.store, True) as store:
                        store.execute("DELETE FROM events WHERE session=? AND time<=?", (uid, when))
                elif not when and now <= start + 300:
                    continue
                db.execute("DELETE FROM deletion_requests WHERE session=? AND requested=?", (uid, start))
        if deleted:
            with self.lock:
                for key in list(self.image_refs):
                    if key[0] in deleted:
                        del self.image_refs[key]
                        self.image_requests.pop(key, None)
                for uid in deleted:
                    self.recent.pop(uid, None)
            with self.image_lock:
                for uid in deleted:
                    self.resolvers.pop(uid, None)
            with self.attachments.lock:
                for key in list(self.attachments.refs):
                    if key[0] in deleted:
                        del self.attachments.refs[key]
        return completed

    def overview(self, refresh=False):
        cursor = self.revision()
        self.index(refresh)
        with connect(self.store) as db:
            state = dict(db.execute("SELECT checked,error FROM monitor").fetchone())
            sessions = {r[0] for r in db.execute("SELECT DISTINCT session FROM cursors")}
            changes = {r[0]:r[1:] for r in db.execute("SELECT session,max(id),max(time) FROM events GROUP BY session")}
        state["pid"] = events.running_pid(Path(str(self.store)+".pid"))
        state["warning"] = self.warning
        state["replyScope"] = self.reply_scope
        _, state["nativeActions"] = self.bridge.probe()
        try:
            with (self.store.parent/"events-login.plist").open("rb") as f:
                state["login"] = plistlib.load(f)["state"]
        except (OSError, KeyError, plistlib.InvalidFileException):
            state["login"] = ""
        unread, deleted, ordering = {}, {}, {}
        previews = self.previews(sessions, unread, deleted, ordering)
        state["syncedDeletions"] = self.sync_deletions(deleted)
        sessions.difference_update(deleted)
        with connect(self.data) as db:
            marks = {r["session"]:r for r in db.execute("SELECT * FROM read_marks")}
            prefs = {r["session"]:dict(r) for r in db.execute("SELECT * FROM prefs")}
            clients = {r["session"]:{**dict(r),**desk.policy(db,r["session"])} for r in db.execute("SELECT * FROM clients")}
            state["deskAlerts"]=db.execute("""SELECT count(*) FROM desk_inbox i LEFT JOIN tasks t ON i.task=t.id
                 WHERE i.state='待复核' OR (i.state='需人工' AND t.status='待确认')""").fetchone()[0]
            state["deskBeat"]=self.desk_beat
            plans = ledger.current_plans(db)
            tasks = [dict(r) for r in db.execute("SELECT * FROM tasks ORDER BY updated DESC,id DESC")]
            drafts = [dict(r) for r in db.execute("SELECT * FROM drafts ORDER BY id DESC")]
            reports = [dict(r) for r in db.execute("SELECT * FROM reports ORDER BY id DESC")]
        self.visible.difference_update(deleted)
        self.visible.update(sessions)
        self.deleted = set(deleted)
        flags = self.contact_flags(sessions)
        result = []
        ranks = {}
        for session in sessions:
            p = prefs.get(session, {})
            seq, stamp = changes.get(session, (0, 0))
            muted, pinned, folded = flags.get(session, (False, False, False))
            sort, last, hidden = ordering.get(session, (0, 0, False))
            stamp = last or max(stamp, self.recent.get(session, 0))
            # Drafts may move a chat without changing the displayed message time.
            # Keep historical conversations accessible below WeChat's main list.
            main = not (hidden or folded) and (not ordering or session in ordering)
            ranks[session] = (main, pinned, bool(p.get("pinned")) and not pinned,
                              sort or stamp, stamp, seq, session)
            count, cleared = unread.get(session, (0, 0))
            mark = marks.get(session)
            # The native count starts a new batch each time WeChat clears it.
            visible = count
            if mark and mark["cleared"] == cleared:
                visible = max(0, count - mark["unread"])
            result.append(dict(id=session, name=self.names.get(session, session), prefs=p,
                               preview=previews.get(session, ""), muted=muted, nativePinned=pinned,
                               unread=0 if muted else visible,
                               native=wechat_native.supported(session, self.account),
                               nativeUnread=count, cleared=cleared, seq=seq, time=stamp))
        result.sort(key=lambda r: ranks[r["id"]], reverse=True)
        return dict(cursor=cursor,state=state, sessions=result, plans=plans, tasks=tasks, clients=clients, drafts=drafts, reports=reports)

    def register_image(self,session,ref,attachment,content,compression,server_id):
        # The packed attachment may only identify a thumbnail. Keep the
        # message's own image digest too, scoped to this session and reference.
        packed = images.extract_md5_from_packed_info(attachment)
        original = None
        try:
            raw = history._decompress_content(content, compression)
            match = re.search(r"""<img\b[^>]*?\smd5\s*=\s*["']([0-9a-f]{32})["']""", raw, re.I)
            if match:
                original = match[1].lower()
        except (ValueError, TypeError, OverflowError):
            pass
        digests = tuple(dict.fromkeys(d for d in (packed, original) if d))
        if not digests:
            return False
        with self.lock:
            key=(session,ref)
            self.image_refs[key]=ImageRef(digests,server_id)
            self.image_refs.move_to_end(key)
            if len(self.image_refs)>12000:
                self.image_refs.popitem(last=False)
        return True

    def link_quotes(self,db,shard,session,pending):
        if not pending:
            return
        table=events.table_for(session)
        columns=history._table_columns(db,table)
        if "server_id" not in columns:
            return
        packed="packed_info_data" if "packed_info_data" in columns else "NULL"
        ids=list(pending)
        for start in range(0,len(ids),400):
            chunk=ids[start:start+400]
            sql=('SELECT server_id,local_id,%s,message_content,WCDB_CT_message_content,(local_type & 4294967295) '
                 'FROM "%s" WHERE (local_type & 4294967295) IN (3,43,62) AND server_id IN (%s)'
                 % (packed,table,",".join("?" for _ in chunk)))
            for server_id,local_id,attachment,c,z,kind in db.execute(sql,chunk):
                ref=shard+"#"+str(local_id)
                quotes=pending.get(str(server_id),{}).get(kind,[])
                if not quotes:
                    continue
                if kind==3:
                    if not self.register_image(session,ref,attachment,c,z,server_id):
                        continue
                    fields={"imageRef":ref,"text":"图片"}
                else:
                    digest=images.extract_md5_from_packed_info(attachment)
                    if not digest:
                        continue
                    self.attachments.remember(session,ref,dict(kind="video",md5=digest))
                    fields={"videoRef":ref,"text":"视频"}
                for quote in quotes:
                    quote.update(fields)
                del pending[str(server_id)][kind]
                if not pending[str(server_id)]:
                    del pending[str(server_id)]

    def evidence_messages(self, session, refs):
        """Read only the original rows requested by a local desk batch."""
        refs = list(dict.fromkeys(refs))
        for start in range(0, len(refs), 300):
            batch = refs[start:start+300]
            yield from self.messages(session, 0, "", len(batch), refs=batch)["rows"]

    def messages(self, session, days, query, limit, *, refs=None, through=None, window=None):
        # Internal history analysis needs all rows but no image blobs, thumbnails or media handles.
        analysis = limit is None
        targets = {}
        if refs is None:
            self.index()
        else:
            for ref in refs:
                shard, _, local = ref.partition("#")
                if not history._MESSAGE_DB_RE.fullmatch(shard) or not re.fullmatch(r"[1-9][0-9]{0,17}", local):
                    raise ValueError("消息引用无效")
                targets.setdefault(shard, []).append(int(local))
        cutoff = window[0] if window else int(time.time()) - days*86400 if days else 0
        keys = load_keys(self.args.keys_file)
        table = events.table_for(session)
        rows = []
        pending = {}
        with connect(self.data) as cache:
            voices = voice_notes.notes(cache, session, refs)
        paths = history._message_db_paths(self.root)
        for path in paths:
            ids = targets.get(path.name, [])
            if refs is not None and not ids:
                continue
            selection = " AND local_id IN (" + ",".join("?" for _ in ids) + ")" if ids else ""
            params = (cutoff, *ids)
            if window:
                selection += " AND create_time < ?"
                params += (window[1],)
            if through is not None:
                # The anchor was read from this conversation, never from client-supplied timestamps.
                shard, local = through["ref"].split("#")
                selection += " AND (create_time < ? OR (create_time = ? AND local_id <= ?))"
                # Local IDs cannot order two different shards within the same second.
                params += (through["time"], through["time"], int(local) if shard == path.name else -1)
            with history._open_db(path, self.root, keys) as db:
                if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone():
                    continue
                names = history._load_name2id(db)
                hits = 0
                columns = history._table_columns(db,table)
                packed = "packed_info_data" if "packed_info_data" in columns else "NULL"
                server = "server_id" if "server_id" in columns else "NULL"
                content = "message_content"
                media = "CASE WHEN (local_type&4294967295) IN (3,34,43,62) THEN %s END" % packed
                if analysis:
                    content = "CASE WHEN (local_type&4294967295) IN (1,49) THEN message_content END"
                    media = "CASE WHEN (local_type&4294967295)=34 THEN %s END" % packed
                    server = "NULL"
                for i,t,k,s,c,z,attachment,server_id in db.execute(
                    'SELECT local_id,create_time,local_type,real_sender_id,%s,'
                    'WCDB_CT_message_content,%s,%s FROM "%s" '
                    'WHERE create_time>=?%s ORDER BY create_time DESC,local_id DESC' % (content,media,server,table,selection),
                    params):
                    sender = names.get(s,"")
                    base,sub = history._split_msg_type(k)
                    card,private = None,{}
                    if analysis and base == 34:
                        card = {"detail": wechat_voice.native_text(attachment) or ""}
                        voice_notes.apply(card, voices.get((path.name+"#"+str(i), t, sender)))
                        text = ""
                    elif analysis and base not in (1,49):
                        text = ""
                    elif base in (1,3):
                        text=body(c,z,session,sender,k)
                    else:
                        try:
                            raw=history._decompress_content(c,z)
                            card,private=cards.describe(base,sub,raw,attachment,i,t,sender)
                            if base==34:
                                voice_notes.apply(card,voices.get((path.name+"#"+str(i),t,sender)))
                            if analysis:
                                card = {key:card[key] for key in ("quote","title","label") if key in card}
                                text = ""
                            else:
                                text=cards.searchable(card)
                        except (TypeError,ValueError,OverflowError):
                            text="["+cards.LABEL.get(base,"其他消息")+" · 内容暂不可读]"
                    who = "我" if sender == self.account else self.names.get(sender, sender or "未知发送者")
                    if query and query not in (text+" "+who+" "+sender).casefold():
                        continue
                    rows.append(dict(ref=path.name+"#"+str(i), time=t, sender=sender, who=who,
                                     mine=sender==self.account, text=text, kind=k & 0xffffffff))
                    if analysis:
                        if card:
                            rows[-1]["card"] = card
                        continue
                    if card:
                        rows[-1]["card"]=card
                        if private.get("kind")=="quoted_media":
                            quote=card["quote"]
                            kind=private["media_kind"]
                            quote["text"]="原图片未同步到本机" if kind==3 else "原视频未同步到本机"
                            if refs is None and private["server_id"]:
                                pending.setdefault(private["server_id"],{}).setdefault(kind,[]).append(quote)
                        else:
                            self.attachments.remember(session,rows[-1]["ref"],private)
                    if base==3:
                        self.register_image(session,rows[-1]["ref"],attachment,c,z,server_id)
                    hits += 1
                    if hits > limit:
                        break
                # Resolve even when the original message is outside this page or search.
                self.link_quotes(db,path.name,session,pending)
        for path in paths[:-1]:
            if not pending:
                break
            with history._open_db(path,self.root,keys) as db:
                self.link_quotes(db,path.name,session,pending)
        rows.sort(key=lambda x:x["time"], reverse=True)
        if analysis:
            rows.reverse()
            return dict(rows=rows, more=False)
        if refs is None:
            self.visible.update(row["sender"] for row in rows[:limit] if row["sender"])
        return dict(rows=rows[:limit][::-1], more=len(rows)>limit)

    def load_image(self, session, ref):
        # Resolve both regular and quoted photos from the original type-3 row.
        # Never accept native IDs, filenames or download URLs from the browser.
        key = (session, ref)
        with self.lock:
            record = self.image_refs.get(key)
            if not record:
                return {"error": "图片索引不可用，请刷新会话"}
            now = time.monotonic()
            previous = self.image_requests.get(key)
            if previous and previous[0] == record and now - previous[1] < 30:
                return previous[2]
            self.image_requests[key] = (record, now, {"pending": True})
            self.image_requests.move_to_end(key)
            if len(self.image_requests) > 256:
                self.image_requests.popitem(last=False)
        result = self.bridge.submit("loadimage", session, server_id=record.server_id)
        with self.lock:
            if self.image_refs.get(key) == record:
                if result.get("submitted") or result.get("unknown"):
                    self.image_requests[key] = (record, now, result)
                else:
                    self.image_requests.pop(key, None)
        return result

    def picture(self, session, ref, thumb):
        # Only accept references from previously returned messages, never browser paths.
        with self.lock:
            record = self.image_refs.get((session,ref))
        if not record:
            return {"error":"图片索引不可用，请刷新会话"}
        with self.image_lock:
            if session not in self.resolvers:
                self.resolvers[session] = images.ImageResolver(self.root,session,self.store.parent)
                if len(self.resolvers) > 8:
                    self.resolvers.popitem(last=False)
            resolver = self.resolvers[session]
            preview = None
            unsupported = False
            found = False
            for digest in record.digests:
                result = resolver.resolve(content_text=digest, in_memory=True, thumbnail=thumb, session_only=True)
                found |= bool(result.get("image_dat_paths"))
                unsupported |= bool(result.get("unsupported") or "wxgf" in result.get("image_error", ""))
                if "image_bytes" not in result:
                    continue
                if thumb or result.get("original"):
                    return result
                if preview is None or not result["thumbnail"] or (preview["thumbnail"] and result.get("bubble")):
                    preview = result
        if preview:
            return dict(preview, unsupported=unsupported)
        if not found:
            return {"error":"本机没有图片，请在微信打开后重试"}
        if unsupported:
            return {"error":"本机仅有微信专用格式"}
        return {"error":"图片暂时无法读取，请重试"}

    def process_rules(self):
        with connect(self.data) as db:
            rules = db.execute("SELECT * FROM prefs WHERE enabled=1").fetchall()
        for rule in rules:
            session = rule["session"]
            with connect(self.data) as db:
                cfg=desk.policy(db,session)
            if cfg["mode"]!="仅记录" or cfg["hold"]>int(time.time()):
                with connect(self.store) as store:
                    high=store.execute("SELECT coalesce(max(id),0) FROM events WHERE session=?",(session,)).fetchone()[0]
                if high>rule["cursor"]:
                    with connect(self.data,True) as db:
                        db.execute("UPDATE prefs SET cursor=? WHERE session=? AND cursor=?",(high,session,rule["cursor"]))
                continue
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

    def share_target(self, request):
        session = clean(request, "session", 256, True)
        name = self.names.get(session, session)
        if (not self.bridge.directory or request.get("replyScope") != self.reply_scope or
                session not in self.visible or session in self.deleted or request.get("name") != name):
            raise ValueError()
        with connect(self.data) as db:
            if db.execute("SELECT 1 FROM deletion_requests WHERE session=?", (session,)).fetchone():
                raise ValueError()
        return f"{name} · {session}"

    def submit_chat(self, action, request, session, *, media=None):
        if action == "deletechat" and request.get("confirmed") is not True:
            raise ValueError("请核对删除操作")
        # Only the internal outbox can submit before the first browser overview.
        internal = action=="send" and "faqSeq" in request
        if not internal and (session not in self.visible or request.get("name") != self.names.get(session, session)):
            return {"error": "会话信息已变化，请刷新后再试"}
        text = ""
        if action == "send":
            if request.get("replyScope", self.reply_scope) != self.reply_scope:
                return {"error": "微信账号已变化，请刷新后核对回复对象"}
            text = clean(request, "text", 4000, True)
            if len(text.encode()) > 4000:
                return {"error": "含引用的回复不能超过 4000 个 UTF-8 字节，请缩短内容"}
        if not self.command_lock.acquire(blocking=False):
            return {"error": "上一条微信操作正在提交"}
        try:
            with connect(self.data) as db:
                if db.execute("SELECT 1 FROM deletion_requests WHERE session=? AND requested>=?",
                              (session, int(time.time())-300)).fetchone():
                    return {"error": "正在等待微信删除记录"}
            path = self.root / "session/session.db"
            if not path.is_file() or path.is_symlink():
                return {"error": "无法核对微信会话"}
            with history._open_db(path, self.root, load_keys(self.args.keys_file)) as db:
                if not db.execute("SELECT 1 FROM SessionTable WHERE username=?", (session,)).fetchone():
                    return {"error": "微信中找不到此会话，请刷新列表"}
                if action == "deletechat" and not {"username", "delete_time"} <= history._table_columns(db, "SessionDeleteTable"):
                    return {"error": "无法核对微信删除记录，未执行删除"}
            if action == "deletechat":
                with connect(self.store) as store:
                    seq = store.execute("SELECT coalesce(max(id),0) FROM events WHERE session=?", (session,)).fetchone()[0]
                if type(request.get("seq")) is not int or request["seq"] != seq:
                    return {"error": "会话有新消息，请刷新后再操作"}
            start = int(time.time())
            if action=="send" and "faqSeq" in request:
                with connect(self.data) as db,connect(self.store) as store:
                    cfg=desk.policy(db,session)
                    pending=db.execute("""SELECT 1 FROM desk_outbox o JOIN tasks t ON t.id=o.task
                        JOIN clients c ON c.session=o.session WHERE o.session=? AND o.seq=?
                        AND o.state='提交结果未知' AND t.version=1 AND t.status='待确认'
                        AND t.requested BETWEEN ? AND ? AND c.watching=1""",
                        (session,request["faqSeq"],start-120,start)).fetchone()
                    if (cfg["revision"]!=request["policyVersion"] or cfg["mode"]!="智能客服" or cfg["hold"]>start
                            or not pending or session.endswith("@chatroom") or cfg["warning"]
                            or text!="[AI] "+cfg["answer"] or intake.blocked(db,session)
                            or store.execute("SELECT error FROM monitor").fetchone()[0]
                            or not intake.isolated_question(store,session,request["faqSeq"],cfg)):
                        return {"error":"会话已变化，自动答复已暂停"}
            reply_ref=clean(request,"replyRef",100) if action=="send" else ""
            if action == "forwardmedia":
                self.share_target(request)
                result = self.bridge.submit(action, session, **media)
            else:
                result = self.bridge.submit(action, session, text)
            if action in ("send", "forwardmedia") and "faqSeq" not in request and (result.get("submitted") or result.get("unknown")):
                with connect(self.data,True) as db:
                    if result.get("submitted") and reply_ref:
                        intake.explicit_reply(db,session,reply_ref,start)
                    if not session.endswith("@chatroom"):
                        db.execute("UPDATE desk_policy SET hold=max(hold,?) WHERE session=?",(start+900,session))
            if action == "deletechat" and result.get("submitted"):
                with connect(self.data, True) as db:
                    db.execute("INSERT OR REPLACE INTO deletion_requests VALUES(?,?,?)",
                               (session, start, int(request.get("includeRecords") is True)))
                result["watching"] = True
            return result
        finally:
            self.command_lock.release()

    def sync_read(self, session, seq, count, cleared):
        # The native operation clears the entire session, never submit a stale snapshot.
        try:
            with connect(self.store) as store:
                latest = store.execute("SELECT coalesce(max(id),0) FROM events WHERE session=?", (session,)).fetchone()[0]
            unread = {}
            self.previews({session}, unread)
            if latest != seq or unread.get(session) != (count, cleared):
                return {"ok": True, "warning": "微信未读状态已变化，本次仅保存会话簿已读位置"}
            result = self.bridge.submit("read", session)
            if result.get("submitted"):
                return {"ok": True, "submitted": True}
            return {"ok": True, "warning": result["error"]}
        except (OSError, ValueError, sqlite3.Error):
            return {"ok": True, "warning": wechat_native.UNAVAILABLE["read"]}

    def process_clients(self):
        errors=desk.process(self)
        desk.scheduled(self)
        self.desk_beat=int(time.time())
        return errors

    def handle(self, action, request):
        if action in ("desk","takeover","schedule","retrycase","retryjob","ack","evidence","audit","memory"):
            return desk.control(self,action,request)
        if action == "journal":
            with connect(self.data) as db:
                return ledger.journal(db, clean(request,"session",256,True),
                                      ledger.text(request.get("project"),100))
        if action == "agenda":
            with connect(self.data) as db:
                return ledger.agenda(db.execute("SELECT * FROM tasks"), dt.date.today(),
                                     clean(request,"session",256) or None,
                                     "" if request.get("unassigned") is True else clean(request,"project",100) or None)
        if action == "portfolio":
            with connect(self.data) as db:
                return {"projects":ledger.project_view(db)}
        if action == "daily":
            return ledger.daily(self,dt.date.today())
        if action == "timeline":
            with connect(self.data) as db:
                return {"events":ledger.timeline(db,clean(request,"session",256,True),request.get("id"))}
        if action == "avatar":
            uid=clean(request,"id",256,True)
            if uid not in self.visible:
                return {"missing":True}
            group=self.group_tiles.get(uid,())
            tile=request.get("tile")
            if tile is not None:
                if type(tile) is not int or not 0<=tile<len(group):
                    return {"missing":True}
                url=group[tile]
            else:
                url=self.avatars.get(uid)
            if url:
                with self.avatar_slots:
                    result=cards.official_image(url,cards.AVATAR_HOSTS,512*1024)
                if result:
                    return result
            if group and tile is None:
                return {"tiles":len(group)}
            return {"missing":True}
        if action == "changes":
            return self.wait_for_change(clean(request,"cursor",256,True))
        if action == "overview":
            return self.overview(request.get("refresh") is True)
        session = clean(request,"session",256,True)
        with connect(self.store) as s:
            if not s.execute("SELECT 1 FROM cursors WHERE session=?", (session,)).fetchone():
                raise ValueError("未找到此会话")
            current = s.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
        if session in self.deleted:
            raise ValueError("该会话已在微信删除")
        if action in ("send", "deletechat"):
            if "faqSeq" in request:raise ValueError()
            return self.submit_chat(action, request, session)
        if action == "loadimage":
            return self.load_image(session, clean(request,"ref",100,True))
        if action == "openchat":
            return {"error": wechat_native.UNAVAILABLE[action]}
        if action == "digest":
            if request.get("replyScope") != self.reply_scope or session not in self.visible:
                return {"error": "账号或会话已变化，请刷新后再整理"}
            end = dt.date.fromisoformat(clean(request, "end", 10, True))
            days = request.get("days")
            if type(days) is not int or days not in (1, 7, 30) or not dt.date(1970, 1, 1) <= end <= dt.date.today():
                raise ValueError("日期范围无效")
            start = end - dt.timedelta(days=days - 1)
            # Convert each local midnight separately, including on daylight saving transitions.
            window = tuple(int(dt.datetime.combine(d, dt.time()).timestamp())
                           for d in (start, end + dt.timedelta(days=1)))
            result = self.messages(session, 0, "", 5000, window=window)
            return dict(result, start=start.isoformat(), end=end.isoformat())
        if action == "portrait":
            if request.get("replyScope") != self.reply_scope:
                return {"error": "微信账号已变化，请重新打开画像"}
            import wechat_portrait
            rows = self.messages(session, 0, "", None)["rows"]
            return wechat_portrait.build(rows, session.endswith("@chatroom"), clean(request, "member", 256))
        if action == "suggest":
            if request.get("replyScope") != self.reply_scope or session not in self.visible:
                return {"error": "账号或会话已变化，请刷新后再生成"}
            with connect(self.data) as db:
                cfg = desk.policy(db, session)
            import wechat_reply_agents
            ref = clean(request, "ref", 100)

            def current_dialogue():
                if session in self.deleted or request["replyScope"] != self.reply_scope:
                    return {"error": "会话已变化，请刷新"}
                return wechat_reply.suggest(self, session, ref, cfg)

            return wechat_reply_agents.generate(current_dialogue(), session, request, current_dialogue)
        if action == "extract":
            rows = self.messages(session,enum(request.get("days",7),(1,7,30)), "", 1000)
            if rows["more"]:
                return {"error":"所选时段超过 1000 条，请缩短时段或使用技能分批提取"}
            with connect(self.data, True) as db:
                client = db.execute("SELECT project FROM clients WHERE session=?", (session,)).fetchone()
                items = ledger.propose(db,session,rows["rows"],ledger.default_project(self,session,client),True)
            return {"count":len(items)}
        if action == "watchdelete":
            if request.get("confirmed") is not True or session not in self.visible:
                raise ValueError("请确认要在本机微信中删除的会话")
            name = self.names.get(session)
            names = [self.names.get(uid, uid) for uid in tuple(self.visible)]
            if not name or names.count(name) != 1 or name != request.get("name"):
                return {"error": "会话重名或名称已变化，请刷新后再试"}
            with history._open_db(self.root/"session/session.db", self.root, load_keys(self.args.keys_file)) as db:
                if not db.execute("SELECT 1 FROM SessionTable WHERE username=?", (session,)).fetchone():
                    return {"error": "微信中找不到此会话，请刷新列表"}
            with connect(self.data, True) as db:
                db.execute("INSERT OR REPLACE INTO deletion_requests VALUES(?,?,?)",
                           (session,int(time.time()),int(request.get("includeRecords") is True)))
            return {"watching": True}
        if action == "canceldelete":
            with connect(self.data, True) as db:
                db.execute("DELETE FROM deletion_requests WHERE session=?", (session,))
            return {"ok":True}
        if action in ("transcribe","importvoice") or (action=="attachment" and request.get("mode")=="voice"):
            try:
                return voice_notes.handle(self,session,clean(request,"ref",100,True),
                                          "play" if action=="attachment" else action,request)
            except wechat_voice.VoiceError as exc:
                return {"error":str(exc)}
        if action == "attachment":
            return self.attachments.resolve(session,clean(request,"ref",100,True),clean(request,"mode",20,True))
        if action == "image":
            if "replyScope" in request and request["replyScope"] != self.reply_scope:
                return {"error": "微信账号已变化，请刷新"}
            return self.picture(session,clean(request,"ref",100,True),request.get("thumbnail") is True)
        if action == "messages":
            return self.messages(session,enum(request.get("days",0),(0,1,7,30)),
                                 clean(request,"query",128).casefold(),enum(request.get("limit",80),(80,300,1000,5000)))
        now = int(time.time())
        with connect(self.data,True) as db:
            if action == "read":
                seq, count, cleared = (request.get(k) for k in ("seq", "nativeUnread", "cleared"))
                if (not all(type(v) is int and 0 <= v < 2**63 for v in (seq, count, cleared))
                        or seq > current):
                    raise ValueError("无效已读位置")
                db.execute("""INSERT INTO read_marks VALUES(?,?,?,?)
                    ON CONFLICT(session) DO UPDATE SET seq=excluded.seq, unread=excluded.unread,
                    cleared=excluded.cleared WHERE (excluded.cleared,excluded.seq,excluded.unread)
                    > (read_marks.cleared,read_marks.seq,read_marks.unread)""", (session, seq, count, cleared))
            elif action == "prefs":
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
            elif action == "plan":
                return {"plan": ledger.save_plan(db, session, request, now)}
            elif action == "task":
                return {"ok":True,"task":ledger.save(db,session,request,now)}
            elif action == "applychange":
                return {"ok":True,"task":ledger.apply_change(db,session,request)}
            elif action == "client":
                db.execute("BEGIN IMMEDIATE")
                active = db.execute("SELECT * FROM clients WHERE session=? AND watching", (session,)).fetchone()
                with connect(self.store) as store:
                    store.execute("BEGIN")
                    high = store.execute("SELECT coalesce(max(id),0) FROM events").fetchone()[0]
                    marks = wechat_audit.positions(store, session)
                if active and "project" in request and request["project"]!=active["project"]:
                    intake.close_project(db,session,marks,ledger.default_project(self,session,active))
                ledger.profile(db, session, request, high)
                if request.get("watching") and not active:
                    wechat_audit.start(db, session, marks)
            elif action == "draft":
                if not db.execute("UPDATE drafts SET answer=?,status=? WHERE id=? AND session=?",
                                  (clean(request,"answer",1000,True),enum(request.get("status"),DRAFT_STATES),
                                   request.get("id"),session)).rowcount:
                    raise ValueError("草稿不存在")
            elif action == "report":
                db.execute("INSERT INTO reports VALUES(NULL,?,?,?)",(session,clean(request,"content",16000,True),now))
            else:
                raise ValueError("未知操作")
        if action == "read" and count and request.get("sync", True) is True:
            return self.sync_read(session, seq, count, cleared)
        return {"ok":True}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, content, mime="application/json", thumbnail=False, preview=""):
        data = content if isinstance(content,bytes) else json.dumps(content,ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type",mime+"; charset=utf-8" if mime in ("text/html","text/css","text/javascript","application/json") else mime)
        if thumbnail:
            self.send_header("X-Thumbnail","1")
        if preview or thumbnail:
            self.send_header("X-Preview", preview or "thumbnail")
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Referrer-Policy","no-referrer")
        self.send_header("Content-Security-Policy","default-src 'self'; img-src 'self' blob:; media-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get("Host") != self.server.host:
            return self.reply(404,{})
        if self.path == "/expressions.json":
            return self.reply(200, expressions.catalog()[0])
        face = re.fullmatch(r"/expressions/([0-9]{1,3})[.]png", self.path)
        if face:
            icons = expressions.catalog()[1]
            i = int(face[1])
            if i < len(icons):
                return self.reply(200, icons[i], "image/png")
        if self.path not in WEB_FILES:
            return self.reply(404,{})
        name,mime = WEB_FILES[self.path]
        self.reply(200,self.server.assets[name],mime)

    def do_POST(self):
        try:
            self.authorized_post()
        except (ConnectionError,TimeoutError):
            pass  # The user switched tabs or cancelled a download.

    def authorized_post(self):
        if not re.fullmatch("/api/[a-z]+",self.path):
            return self.reply(404,{})
        if (self.headers.get("Host") != self.server.host or
                self.headers.get("Origin") != "http://"+self.server.host or
                not hmac.compare_digest(self.headers.get("Authorization","").encode(), self.server.secret)):
            return self.reply(403,{"error":"请使用本机的管理台入口重新打开"})
        try:
            length = int(self.headers.get("Content-Length","0"))
            if self.path in ("/api/sharefiles", "/api/sendfiles"):
                if (self.headers.get_content_type() != "application/octet-stream" or
                        self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) != 1):
                    raise ValueError()
                console = self.server.console
                if not console.share_lock.acquire(blocking=False):
                    return self.reply(409, {"error":"已有附件正在分享，请先完成或取消微信分享"})
                try:
                    self.connection.settimeout(30)
                    direct = None
                    if self.path == "/api/sendfiles":
                        def direct(request, paths):
                            return wechat_direct.direct(console, request, paths, execute=True)
                    result = wechat_share.receive(self.rfile, length, int(self.headers.get("X-Manifest-Length","0")),
                                                  console.share_target, direct=direct)
                    return self.reply(200, result)
                finally:
                    console.share_lock.release()
            if not 0 < length <= (8500000 if self.path=="/api/importvoice" else 100000):
                raise ValueError()
            data = json.loads(self.rfile.read(length))
            if not isinstance(data,dict):
                raise ValueError()
            result = self.server.console.handle(self.path.removeprefix("/api/"), data)
        except PermissionError:
            return self.reply(400,{"error":"微信目录或会话簿数据文件的访问权限不足"})
        except (sqlite3.Error, OSError):
            return self.reply(400,{"error":"暂时无法读取本机数据，请稍后刷新重试"})
        except (ValueError,TypeError,KeyError):
            reason = {"digest":"请检查截止日期，或刷新后重新选择会话",
                      "sharefiles":"请核对账号、会话及附件。一次最多 9 个，合计不超过 512 MiB",
                      "plan":"请核对项目名称和日期。如已有同名计划，请刷新后编辑现有计划",
                      "task":"事项可能已更新，请核对字段并刷新重试",
                      "applychange":"请刷新并核对原需求、客户和项目",
                      "openchat":"找不到对应会话，请刷新后重新打开",
                      "deletechat":"请刷新并核对会话及删除确认信息"}.get(
                          self.path[5:], "操作未完成，请检查输入内容并刷新会话")
            return self.reply(400,{"error":reason})
        if self.path=="/api/avatar" and "payload" in result:
            return self.reply(200,result["payload"],result["mime"])
        if self.path == "/api/attachment":
            if "error" in result:
                return self.reply(200,result)
            if "path" in result:
                with result["path"].open("rb") as f:
                    self.send_response(200)
                    self.send_header("Content-Type",result["mime"])
                    self.send_header("Content-Length",str(os.fstat(f.fileno()).st_size))
                    self.send_header("Cache-Control","no-store")
                    self.send_header("X-Content-Type-Options","nosniff")
                    self.end_headers()
                    while True:
                        chunk=f.read(256*1024)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                return
            if "payload" in result:
                return self.reply(200,result["payload"],result["mime"])
        if self.path == "/api/image":
            if "image_bytes" not in result:
                return self.reply(404,result)
            mime = {"jpg":"jpeg","tif":"tiff"}.get(result["image_format"],result["image_format"])
            preview = "original" if result.get("original") else "standard"
            if result["thumbnail"]:
                preview = "bubble" if result.get("bubble") else "thumbnail"
            if result.get("unsupported"):
                preview += "-unsupported"
            return self.reply(200,result["image_bytes"],"image/"+mime,result["thumbnail"],preview)
        self.reply(200,result)


WEB_FILES = {"/": ("index.html", "text/html"), "/app.css": ("app.css", "text/css"),
             "/logo.svg": ("logo.svg", "image/svg+xml")}
WEB_FILES.update({"/" + name: (name, "text/javascript") for name in
                  ("share.js", "projects.js", "ledger.js", "desk.js", "cards.js", "workspace.js", "digest.js", "app.js")})


def serve(args, port=18768):
    console = Console(args)
    # Keep the web UI and API on the same revision until the next worker restart.
    assets = {name: (WEB/name).read_bytes() for name, _ in WEB_FILES.values()}
    server = ThreadingHTTPServer(("127.0.0.1",port),Handler)
    server.assets = assets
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
                    errors=server.console.process_clients()
                    server.console.process_rules()
                    server.console.warning = "部分客户处理异常，请查看客服中心" if errors else ""
                    queue.control(None,1,10)
            except Exception:
                server.console.warning = "拟稿或需求提取失败，将自动重试"
                time.sleep(10)
    def audits():
        while True:
            try:
                wechat_audit.run_due(server.console)
            except Exception:
                server.console.warning = "历史核对异常，将自动重试"
            time.sleep(10)
    def jobs():
        recover = True
        while True:
            try:
                if recover:
                    with connect(server.console.data, True) as db:
                        db.execute("UPDATE desk_jobs SET state='排队中' WHERE state='运行中' AND provider='' AND kind IN ('附件分析','项目排查')")
                    recover = False
                if wechat_jobs.run_one(server.console):
                    continue
            except Exception:
                # Only one local worker runs here. Recover its abandoned work after a DB outage.
                recover = True
                server.console.warning="后台任务异常，请核对客服中心"
            time.sleep(10)
    threading.Thread(target=audits,daemon=True).start()
    threading.Thread(target=jobs,daemon=True).start()
    threading.Thread(target=rules,daemon=True).start()
