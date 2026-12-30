"""Authenticated, single-attempt commands to the local WCRefine plugin."""
import base64
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import struct

UNAVAILABLE = {
    "openchat": "当前微信未提供按微信 ID 打开会话的接口",
    "deletechat": "微信删除接口不可用，未删除任何记录",
    "loadimage": "微信未连接或当前版本不支持下载原图",
    "read": "微信客户端的未读数未更改",
    "send": "微信发送接口不可用，请复制回复",
    "forwardmedia": "当前微信插件未提供附件直发接口，请更新插件并重启微信",
}
ACTIONS = {"read": 1, "send": 2, "deletechat": 4, "loadimage": 8, "forwardmedia": 16}
CONTAINER = Path.home() / "Library/Containers/com.tencent.xinWeChat/Data"


def supported(session, account):
    return (session not in (account, "filehelper")
            and bool(re.fullmatch(r"[A-Za-z0-9_-]{5,128}|[0-9]{1,24}@chatroom", session)))


def receive(sock, length):
    data = bytearray()
    while len(data) < length:
        block = sock.recv(length - len(data))
        if not block:
            raise ConnectionError()
        data.extend(block)
    return bytes(data)


def exchange(endpoint, request):
    port, key = endpoint
    body = json.dumps(request, ensure_ascii=False, separators=(",", ":")).encode()
    with socket.create_connection(("127.0.0.1", port), timeout=1) as sock:
        challenge = secrets.token_bytes(32)
        sock.sendall(challenge)
        nonce, proof = receive(sock, 32), receive(sock, 32)
        if not hmac.compare_digest(proof, hmac.digest(key, b"\0"+challenge+nonce, "sha256")):
            raise ConnectionError()
        tag = hmac.digest(key, b"\1"+nonce+body, "sha256")
        sock.settimeout(4)
        # After this point the client may have submitted the operation. Never retry it.
        try:
            sock.sendall(struct.pack("!I", len(body)) + tag + body)
            return receive(sock, 1)[0]
        except OSError as exc:
            raise UnknownResult() from exc


class UnknownResult(Exception):
    pass


class Bridge:
    def __init__(self, root, account):
        self.account = account
        # Other exports, test fixtures and offline copies must never control a live client.
        base = CONTAINER / "Documents/xwechat_files"
        self.directory = CONTAINER / "Library/Caches/WCRConsole" if (
            root.name == "db_storage" and root.parent.parent == base and root.resolve() == root
            and re.fullmatch(re.escape(account) + r"(?:_[A-Fa-f0-9]{4,})?", root.parent.name)
        ) else None

    def endpoints(self):
        if not self.directory:
            return
        try:
            info = self.directory.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return
            files = list(self.directory.glob("*.json"))
        except OSError:
            return
        for path in files:
            try:
                if not re.fullmatch("[1-9][0-9]{0,8}", path.stem):
                    continue
                os.kill(int(path.stem), 0)
                with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
                    info = os.fstat(f.fileno())
                    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                        continue
                    data = json.loads(f.read(1024))
                key = base64.b64decode(data["key"], validate=True)
                port = data["port"]
                if len(key) == 32 and type(port) is int and 0 < port <= 65535:
                    yield port, key
            except (OSError, ValueError, KeyError, TypeError):
                continue

    def probe(self):
        matches = []
        for endpoint in self.endpoints():
            try:
                mask = exchange(endpoint, dict(action="status", account=self.account))
                if mask:
                    matches.append((endpoint, [key for key, bit in ACTIONS.items() if mask & bit]))
            except (OSError, UnknownResult):
                continue
        return matches[0] if len(matches) == 1 else (None, [])

    def submit(self, action, session, text="", *, server_id=None, source=None, kind=None):
        if action not in ACTIONS or not supported(session, self.account):
            return {"error": "当前会话不支持此操作"}
        command = dict(action=action, account=self.account, session=session)
        if action in ("loadimage", "forwardmedia"):
            if type(server_id) is not int or not 0 < server_id < 2**63:
                return {"error": "消息索引不可用"}
            command["serverID"] = server_id
            if action == "forwardmedia":
                if (not isinstance(source, str) or type(kind) is not int or kind not in (3, 43, 49)
                        or not re.fullmatch(r"filehelper|[A-Za-z0-9_-]{5,128}@weclaw", source)):
                    return {"error": "附件来源或类型无效"}
                command.update(source=source, kind=kind)
        else:
            command["text"] = text
        endpoint, actions = self.probe()
        if action not in actions:
            return {"error": UNAVAILABLE[action]}
        try:
            result = exchange(endpoint, command)
        except UnknownResult:
            return {"error": "微信响应超时，结果未知，请先核对微信，避免重复操作", "unknown": True}
        except OSError:
            return {"error": UNAVAILABLE[action]}
        if action == "loadimage":
            if result == 32:
                return {"cached": True}
            if result in (8, 16):
                return {"submitted": True, "original": result == 8}
            if result == 46:
                return {"error": "微信未找到原图片消息，请刷新会话"}
            if result in (42, 43, 44):
                return {"error": "微信无法读取这张图片的下载信息"}
            if result in (47, 48, 50, 51):
                return {"error": "微信返回的消息与当前图片不匹配，已停止下载"}
            if result == 53:
                return {"error": "微信查询图片超时，请稍后重试"}
            return {"error": "微信未能定位这张图片或提交下载"}
        if action == "forwardmedia" and result in (0, 45, 46, 47, 48, 50, 51, 52, 53):
            return {"error": "微信未匹配到原附件，未转发", "nativeCode": result}
        if result != ACTIONS[action]:
            if action == "read":
                return {"error": "会话簿已读，微信未确认同步未读数"}
            if action == "deletechat":
                return {"error": "微信未确认删除，已保留会话簿记录，请核对微信"}
            before_send = {
                61: "微信发送服务未就绪，未提交消息，可复制回复",
                62: "微信无法向此会话提交消息，请核对收件人或复制回复",
                63: "微信未能创建文字消息，未提交，可复制回复",
            }
            if result in before_send:
                return {"error": before_send[result]}
            # Older plugins return zero for both rejected and unconfirmed calls.
            return {"error": "微信未确认发送，请先查看微信聊天记录，避免重复发送", "unknown": True}
        return {"submitted": True}
