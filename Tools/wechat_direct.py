"""Headless media relay. Only the local WeChat bridge receives the final session ID."""
import base64
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import time
import urllib.parse

import wechat_events as events
import wechat_history as history
import wechat_native as native
import wechat_share as share
from wechat_sqlcipher import load_keys

BOT_HOME = Path.home() / ".weixin-bot-cli"
API = "ilinkai.weixin.qq.com"
CDN = "novac2c.cdn.weixin.qq.com"
# iLink upload type, message type and WeChat local type are different enums.
TYPES = {"image": (1, 2, 3), "video": (2, 5, 43), "file": (3, 4, 49)}


class RelayError(Exception):
    pass


def account():
    try:
        ids = json.loads((BOT_HOME / "accounts.json").read_bytes())
        if (not isinstance(ids, list) or len(ids) != 1 or not isinstance(ids[0], str)
                or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}-im-bot", ids[0])):
            raise RelayError("需要唯一的本机 iLink 机器人账号")
        path = BOT_HOME / "accounts" / (ids[0] + ".json")
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
                raise RelayError("请检查机器人账号文件的所有者及访问权限")
            data = json.loads(f.read(16384))
        user, token = data["userId"], data["token"]
        if (data["baseUrl"].rstrip("/") == "https://" + API
                and re.fullmatch(r"[A-Za-z0-9_-]{1,128}@im\.wechat", user)
                and re.fullmatch(r"[!-~]{1,8192}", token)):
            return user, token, ids[0]
    except (OSError, ValueError, KeyError, AttributeError, TypeError):
        pass
    raise RelayError("请先配置本机 weixin-bot-cli 登录账号")


class Bot:
    def __init__(self):
        self.user, self.token, self.bot_id = account()
        self.context = None

    def api(self, endpoint, **params):
        params["base_info"] = {"channel_version": "0.6.0"}
        headers = {"Content-Type": "application/json", "AuthorizationType": "ilink_bot_token",
                   "Authorization": "Bearer " + self.token, "iLink-App-Id": "bot",
                   "iLink-App-ClientVersion": "1536",
                   "X-WECHAT-UIN": base64.b64encode(str(secrets.randbits(32)).encode()).decode()}
        conn = http.client.HTTPSConnection(API, timeout=40 if endpoint == "getupdates" else 18)
        try:
            conn.request("POST", "/ilink/bot/" + endpoint, json.dumps(params).encode(), headers)
            response = conn.getresponse()
            if response.status != 200:
                raise RelayError("微信机器人接口请求失败，HTTP %s" % response.status)
            data = json.loads(response.read(65537))
            if not isinstance(data, dict):
                raise RelayError("微信机器人返回格式异常")
            for key in ("errcode", "err_code", "ret"):
                code = data.get(key, 0)
                if type(code) is not int or code:
                    detail = str(code) if type(code) is int else "未知"
                    raise RelayError("微信机器人拒绝请求，错误码 " + detail)
            if data.get("errmsg") or data.get("error"):
                raise RelayError("微信机器人拒绝请求，请检查登录状态和回复权限")
            return data
        finally:
            conn.close()

    def bind(self, model, source):
        # Keep the running listener's cursor untouched. Only use an exact, fresh
        # challenge from the linked user, never a context from another chat.
        sync = BOT_HOME / "accounts" / (self.bot_id + ".sync.json")
        cursor = json.loads(sync.read_bytes())["get_updates_buf"] if sync.exists() else ""
        marker = "WCR-" + secrets.token_hex(16)
        endpoint, actions = model.bridge.probe()
        if "forwardmedia" not in actions or native.exchange(endpoint, dict(
                action="relaycheck", account=model.account, session=source, text=marker)) != 2:
            raise RelayError("微信未确认机器人会话校验，未上传附件")
        for _ in range(3):
            data = self.api("getupdates", get_updates_buf=cursor)
            for msg in data.get("msgs") or []:
                if msg.get("from_user_id") != self.user or msg.get("message_type") != 1:
                    continue
                items = msg.get("item_list") or []
                if (len(items) == 1 and items[0].get("type") == 1
                        and items[0].get("text_item", {}).get("text") == marker
                        and msg.get("context_token")):
                    self.context = msg["context_token"]
                    return
            if not data.get("msgs") or not data.get("get_updates_buf"):
                break
            cursor = data["get_updates_buf"]
        raise RelayError("未收到当前账号的机器人会话校验，未上传附件")

    def send(self, item):
        if not self.context:
            raise RelayError("微信机器人会话未校验")
        self.api("sendmessage", msg=dict(from_user_id="", to_user_id=self.user,
                 client_id="wcr-" + secrets.token_hex(16), message_type=2, message_state=2,
                 item_list=[item], context_token=self.context))

    def upload(self, stream, name, kind, size, digest):
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        key, filekey = secrets.token_bytes(16), secrets.token_hex(16)
        padded = (size // 16 + 1) * 16
        upload, message, _ = TYPES[kind]
        info = self.api("getuploadurl", filekey=filekey, media_type=upload, to_user_id=self.user,
                        rawsize=size, rawfilemd5=digest, filesize=padded, no_need_thumb=True, aeskey=key.hex())
        if info.get("upload_full_url"):
            url = urllib.parse.urlsplit(info["upload_full_url"])
            if url.scheme != "https" or url.netloc != CDN or not url.path.startswith("/c2c/"):
                raise RelayError("微信附件上传地址不受支持")
            path = url.path + "?" + url.query
        elif info.get("upload_param"):
            path = "/c2c/upload?" + urllib.parse.urlencode(dict(
                encrypted_query_param=info["upload_param"], filekey=filekey))
        else:
            raise RelayError("微信未提供上传地址")
        # Stream using the negotiated iLink media format. Never forward API credentials to CDN.
        conn = http.client.HTTPSConnection(CDN, timeout=60)
        try:
            conn.putrequest("POST", path)
            conn.putheader("Content-Type", "application/octet-stream")
            conn.putheader("Content-Length", str(padded))
            conn.endheaders()
            encrypt = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
            verify = hashlib.md5()
            remaining = size
            while remaining:
                block = stream.read(min(256 * 1024, remaining))
                if not block:
                    raise RelayError("附件读取中断")
                verify.update(block)
                conn.send(encrypt.update(block))
                remaining -= len(block)
            if stream.read(1) or verify.hexdigest() != digest:
                raise RelayError("附件在上传时发生变化")
            conn.send(encrypt.update(bytes([padded-size]) * (padded-size)) + encrypt.finalize())
            response = conn.getresponse()
            param = response.getheader("x-encrypted-param")
            if response.status != 200 or not param:
                raise RelayError("微信附件上传失败")
        finally:
            conn.close()
        media = dict(encrypt_query_param=param, aes_key=base64.b64encode(key.hex().encode()).decode(),
                     encrypt_type=1)
        fields = {"file": dict(file_name=name, len=str(size)), "image": dict(mid_size=padded),
                  "video": dict(video_size=padded)}
        self.send({"type": message, kind + "_item": dict(media=media, **fields[kind])})


def media_kind(path):
    suffix = path.suffix.lower()
    if suffix in (".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".heic"):
        return "image"
    if suffix in (".mp4", ".mov", ".m4v", ".webm", ".avi", ".mkv"):
        return "video"
    return "file"


def matches(raw, kind, digest, name, size):
    root = history._parse_xml_root(raw)
    if root is None or root.tag != "msg":
        return False
    if kind == "file":
        app = root.find("appmsg")
        return (app is not None and app.findtext("type") == "6" and app.findtext("title") == name
                and app.findtext("appattach/totallen") == str(size)
                and (app.findtext("md5") or app.findtext("appattach/md5") or "").lower() == digest)
    item = root.find("img" if kind == "image" else "videomsg")
    return item is not None and item.get("md5", "").lower() == digest


def watermark(model, session):
    table = events.table_for(session)
    keys = load_keys(model.args.keys_file)
    limits = {}
    for path in history._message_db_paths(model.root):
        with history._open_db(path, model.root, keys) as db:
            if "server_id" in history._table_columns(db, table):
                limits[path.name] = db.execute(f'SELECT coalesce(max(local_id),0) FROM "{table}"').fetchone()[0]
    return limits


def cached_match(model, source, ref, kind, digest, size):
    # iLink images can omit the XML digest. The thumbnail and HD size alone
    # do not identify content. Check the original from this exact message.
    if kind == "image":
        pic = model.picture(source, ref, False)
        payload = pic.get("image_bytes")
        return (pic.get("original") and payload and len(payload) == size
                and hashlib.sha256(payload).digest() == digest)
    if kind == "video":
        media = model.attachments.resolve(source, ref, "video")
        if media.get("path") and media["path"].stat().st_size == size:
            checksum = hashlib.sha256()
            with media["path"].open("rb") as stream:
                for block in iter(lambda: stream.read(256 * 1024), b""):
                    checksum.update(block)
            return checksum.digest() == digest
    return False


def wait_message(model, source, limits, kind, name, size, digest, sha, timeout=30, *, outgoing=False):
    keys = load_keys(model.args.keys_file)
    table = events.table_for(source)
    until = time.monotonic() + timeout
    while True:
        hits = set()
        candidates = {}
        for path in history._message_db_paths(model.root):
            with history._open_db(path, model.root, keys) as db:
                if "server_id" not in history._table_columns(db, table):
                    continue
                names = history._load_name2id(db)
                sql = (f'SELECT local_id,server_id,real_sender_id,message_content,WCDB_CT_message_content FROM "{table}" '
                       'WHERE local_id>? AND (local_type & 4294967295)=? AND server_id>0 '
                       'ORDER BY local_id DESC LIMIT 30')
                for local, server, sender, body, compression in db.execute(sql, (limits.get(path.name,0), TYPES[kind][2])):
                    if names.get(sender) != (model.account if outgoing else source):
                        continue
                    raw = history._decompress_content(body, compression)
                    if source.endswith("@chatroom") and raw.startswith(model.account + ":\n"):
                        raw = raw.partition("\n")[2]
                    if matches(raw, kind, digest, name, size):
                        hits.add(server)
                    elif kind in ("image", "video"):
                        candidates[path.name + "#" + str(local)] = server
        if candidates:
            model.messages(source, 0, "", 30, refs=list(candidates))
            for ref, server in candidates.items():
                if cached_match(model, source, ref, kind, sha, size):
                    hits.add(server)
        if len(hits) == 1:
            return hits.pop()
        if hits or time.monotonic() >= until:
            raise RelayError("未在本机微信中唯一匹配到附件")
        time.sleep(0.9)


def verify_target(model, request):
    model.share_target(request)
    if not native.supported(request["session"], model.account):
        raise RelayError("当前会话不支持附件直发")
    if "forwardmedia" not in model.bridge.probe()[1]:
        raise RelayError(native.UNAVAILABLE["forwardmedia"])
    with history._open_db(model.root / "session/session.db", model.root, load_keys(model.args.keys_file)) as db:
        if not db.execute("SELECT 1 FROM SessionTable WHERE username=?", (request["session"],)).fetchone():
            raise RelayError("微信中找不到目标会话")
        sources = [s for s, in db.execute("SELECT username FROM SessionTable WHERE username LIKE '%@weclaw'")
                   if re.fullmatch(r"[A-Za-z0-9_-]{5,128}@weclaw", s)]
    if len(sources) != 1:
        raise RelayError("需要当前账号中唯一的微信机器人会话")
    return sources[0]


def direct(model, request, paths, *, execute):
    paths, total = share.local_files(paths)
    items = [dict(kind=media_kind(p), status="pending") for p in paths]
    result = dict(mode="wechat-direct", relay="weclaw", count=len(paths), bytes=total, items=items)
    stage = "preflight"
    snapshots = [path.lstat() for path in paths]
    if sum(st.st_size for st in snapshots) != total:
        raise ValueError("附件已变化")
    try:
        import cryptography.hazmat.primitives.ciphers
        source = verify_target(model, request)
        bot = Bot()
        if not execute:
            return dict(result, ready=True, onlineVerified=False)
        # A single lock spans confirmation, CDN transfer, sync and the native submission.
        with share.HELPER.open("rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RelayError("已有附件正在发送")
            stage = "verifyRelay"
            bot.bind(model, source)
            for path, item, expected in zip(paths, items, snapshots):
                stage = "upload"
                kind = item["kind"]
                if source != verify_target(model, request):
                    raise RelayError("会话已变化")
                with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
                    st = os.fstat(stream.fileno())
                    size = st.st_size
                    if (not stat.S_ISREG(st.st_mode) or not os.path.samestat(st, expected)
                            or size != expected.st_size or st.st_mtime_ns != expected.st_mtime_ns):
                        raise RelayError("附件已变化")
                    checksum, strong = hashlib.md5(), hashlib.sha256()
                    for block in iter(lambda: stream.read(256 * 1024), b""):
                        checksum.update(block)
                        strong.update(block)
                    digest = checksum.hexdigest()
                    stream.seek(0)
                    start = watermark(model, source)
                    bot.upload(stream, path.name, kind, size, digest)
                stage = "sync"
                local_type = TYPES[kind][2]
                proof = kind, path.name, size, digest, strong.digest()
                server = wait_message(model, source, start, *proof, timeout=60)
                stage = "target"
                if source != verify_target(model, request):
                    raise RelayError("会话已变化")
                before = watermark(model, request["session"])
                stage = "submit"
                response = model.submit_chat("forwardmedia", request, request["session"],
                                             media=dict(source=source, server_id=server, kind=local_type))
                if not response.get("submitted"):
                    if not response.get("unknown"):
                        stage = "rejected"
                    raise RelayError(response.get("error", "微信未确认提交"))
                item["status"] = "submitted"
                stage = "confirm"
                wait_message(model, request["session"], before, *proof, outgoing=True)
                item["status"] = "recorded"
        return dict(result, submitted=True, recorded=True)
    except (RelayError, OSError, ValueError, KeyError, TypeError, AttributeError, ImportError, native.UnknownResult, sqlite3.Error,
            http.client.HTTPException) as exc:
        unknown = stage in ("submit", "confirm")
        done = sum(item["status"] == "recorded" for item in items)
        if unknown and stage == "submit":
            items[done]["status"] = "unknown"
        error = str(exc) if isinstance(exc, RelayError) else "请检查本机微信账号、文件、依赖和网络"
        if unknown:
            error += "，请核对目标会话，勿重复发送"
        if done:
            error = f"已有 {done} 个附件在目标会话中确认，请勿整批重发。{error}"
        return dict(result, error=error, stage=stage, partial=bool(done), unknown=unknown, ready=False)
