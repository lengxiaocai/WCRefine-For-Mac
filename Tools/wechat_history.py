"""只读读取本机微信 4.x（macOS）账号数据库中的聊天记录。

实现参考自 https://github.com/9Ashwin/wechat-mac-extract 的
mcp_server.py（消息分库、Msg_<md5(username)> 表名和 Name2Id 映射）。

安全边界：
- 只接收调用方明确给出的账号目录、群 ID 和密钥文件内容；不解密未请求的
  数据库，不联网、不发送消息、不修改微信目录。
- 加密数据库只解密到系统临时目录下的私有目录（mkdtemp 0700，文件 0600），
  读取完毕立即删除；不保留明文缓存。
- 只读打开 SQLite（URI mode=ro + PRAGMA query_only=ON）。
- 消息正文只从表中读取，不拼接进 SQL；表名由群 ID 的 MD5 生成并校验为
  Msg_<32 位十六进制>。

支持的微信表结构（message/message_N.db）：
- Name2Id(rowid, user_name)
- Msg_<md5(room)>：local_id、local_type、create_time、real_sender_id、
  message_content，以及可选 WCDB_CT_message_content（4 表示 zstd 压缩）。
默认只输出纯文字消息（local_type 低 32 位为 1）；include_non_text=True
时同时把图片、表情、链接/文件、通话、系统消息等格式化为可读摘要。
"""

import contextlib
import hashlib
import heapq
import os
import re
import shutil
import sqlite3
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import quote

try:
    from .wechat_sqlcipher import (  # type: ignore
        WechatDecryptError,
        decrypt_database_with_wal,
        is_plaintext_sqlite,
        resolve_enc_key,
    )
except ImportError:
    from wechat_sqlcipher import (
        WechatDecryptError,
        decrypt_database_with_wal,
        is_plaintext_sqlite,
        resolve_enc_key,
    )

__all__ = [
    "WechatHistoryError",
    "read_wechat_room",
    "read_wechat_conversation",
    "find_wechat_contacts",
    "resolve_wechat_contact",
]

_ROOM_RE = re.compile(r"[0-9]{1,24}@chatroom")
_MESSAGE_DB_RE = re.compile(r"message_(\d+)\.db")
_MSG_TABLE_RE = re.compile(r"Msg_[0-9a-f]{32}")
_ACCOUNT_SUFFIX_RE = re.compile(r"(.+)_([0-9a-fA-F]{4,})")
_MAX_UNIX_SECONDS = 253402300799
_TEXT_LOCAL_TYPE = 1
_WCDB_CT_ZSTD = 4
_XML_UNSAFE_RE = re.compile(r"<!DOCTYPE|<!ENTITY", re.IGNORECASE)
_XML_PARSE_MAX_LEN = 20000
_APP_MESSAGE_TYPES = {
    5: "[链接]",
    6: "[文件]",
    33: "[小程序]",
    36: "[小程序]",
    44: "[小程序]",
}


class WechatHistoryError(ValueError):
    """账号目录、数据库、密钥或消息字段不符合预期。"""


def _validate_room(room):
    if not isinstance(room, str) or not _ROOM_RE.fullmatch(room):
        raise WechatHistoryError("群 ID 格式无效，应为数字加 @chatroom")


def _validate_self_wxid(self_wxid):
    if self_wxid is None:
        return None
    if not isinstance(self_wxid, str) or not self_wxid:
        raise WechatHistoryError("self_wxid 必须是非空字符串")
    if "\x00" in self_wxid or len(self_wxid) > 256:
        raise WechatHistoryError("self_wxid 无效")
    return self_wxid


def _resolve_account_paths(account_path):
    try:
        path = Path(os.path.expanduser(os.fspath(account_path))).absolute()
    except TypeError as exc:
        raise WechatHistoryError("账号目录路径无效") from exc
    if path.name == "db_storage" and path.is_dir():
        db_storage = path
    elif (path / "db_storage").is_dir():
        db_storage = path / "db_storage"
    else:
        raise WechatHistoryError(
            "未找到微信账号的 db_storage 目录：%s" % path
        )
    return db_storage, db_storage.parent


def _accounts_candidates(account_root, self_wxid):
    if self_wxid is not None:
        return [self_wxid]
    name = account_root.name
    candidates = []
    match = _ACCOUNT_SUFFIX_RE.fullmatch(name)
    if match:
        candidates.append(match.group(1))
    if name and name not in candidates:
        candidates.append(name)
    return candidates


def _resolve_self_username(candidates, id_to_username):
    known = set()
    for value in id_to_username.values():
        if isinstance(value, str) and value:
            known.add(value)
    for candidate in candidates:
        if candidate in known:
            return candidate
    return candidates[0] if candidates else ""


def _message_db_paths(db_storage):
    message_dir = db_storage / "message"
    if not message_dir.is_dir():
        raise WechatHistoryError("账号目录缺少 message 子目录：%s" % db_storage)
    found = []
    try:
        with os.scandir(message_dir) as iterator:
            entries = list(iterator)
    except OSError as exc:
        raise WechatHistoryError("无法读取 message 目录：%s" % exc) from exc
    for entry in entries:
        match = _MESSAGE_DB_RE.fullmatch(entry.name)
        if not match:
            continue
        try:
            if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
                continue
        except OSError:
            continue
        found.append((int(match.group(1)), Path(entry.path)))
    found.sort(key=lambda item: item[0])
    if not found:
        raise WechatHistoryError("未找到 message/message_*.db")
    return [path for _, path in found]


def _read_only_uri(path):
    encoded = quote(
        os.path.abspath(path), safe="/", encoding="utf-8", errors="surrogateescape"
    )
    # 解密后的临时副本可能保留 WAL 模式头，且已经回放 WAL；immutable=1
    # 既不创建 -shm/-wal 旁路文件，也能避免只读打开 WAL 库失败。
    return "file:%s?mode=ro&immutable=1" % encoded


def _connect_read_only(path):
    connection = sqlite3.connect(_read_only_uri(path), uri=True, isolation_level=None)
    connection.execute("PRAGMA query_only = ON")
    return connection


@contextlib.contextmanager
def _open_db(db_path, db_storage, keys):
    """打开明文或按需解密后的临时只读数据库。"""
    if is_plaintext_sqlite(db_path):
        connection = None
        try:
            try:
                connection = _connect_read_only(str(db_path))
            except sqlite3.Error as exc:
                raise WechatHistoryError("无法只读打开数据库：%s" % exc) from exc
            yield connection
        finally:
            if connection is not None:
                try:
                    connection.close()
                except sqlite3.Error:
                    pass
        return

    rel_path = db_path.relative_to(db_storage).as_posix()
    if not _is_safe_rel_path(rel_path):
        raise WechatHistoryError("数据库相对路径不安全：%s" % rel_path)
    try:
        enc_key = resolve_enc_key(keys, rel_path)
    except WechatDecryptError as exc:
        raise WechatHistoryError(str(exc)) from exc

    tmp_dir = None
    connection = None
    try:
        tmp_dir = tempfile.mkdtemp(prefix="wcr-wechat-")
        os.chmod(tmp_dir, 0o700)
        out_path = os.path.join(tmp_dir, os.path.basename(rel_path))
        try:
            decrypt_database_with_wal(str(db_path), out_path, enc_key)
        except (WechatDecryptError, OSError) as exc:
            raise WechatHistoryError("解密 %s 失败：%s" % (rel_path, exc)) from exc
        try:
            connection = _connect_read_only(out_path)
        except sqlite3.Error as exc:
            raise WechatHistoryError("无法只读打开解密后的数据库：%s" % exc) from exc
        yield connection
    finally:
        if connection is not None:
            try:
                connection.close()
            except sqlite3.Error:
                pass
        if tmp_dir is not None:
            shutil.rmtree(tmp_dir, ignore_errors=True)


def _is_safe_rel_path(rel_path):
    if not isinstance(rel_path, str) or not rel_path or "\x00" in rel_path:
        return False
    if rel_path.startswith("/") or "\\" in rel_path:
        return False
    return ".." not in rel_path.split("/")


def _load_name2id(connection):
    mapping = {}
    try:
        rows = connection.execute("SELECT rowid, user_name FROM Name2Id").fetchall()
    except sqlite3.Error:
        return mapping
    for rowid, user_name in rows:
        if isinstance(user_name, str) and user_name:
            try:
                mapping[int(rowid)] = user_name
            except (TypeError, ValueError):
                continue
    return mapping


def _table_columns(connection, table_name):
    rows = connection.execute('PRAGMA table_info("%s")' % table_name).fetchall()
    return {row[1] for row in rows}


def _decompress_content(content, content_type):
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if not isinstance(content, (bytes, bytearray)):
        raise WechatHistoryError("消息正文类型无效")
    raw = bytes(content)
    if content_type == _WCDB_CT_ZSTD:
        try:
            import zstandard  # type: ignore
        except ImportError as exc:
            raise WechatHistoryError(
                "消息正文使用 zstd 压缩，请先安装 zstandard："
                "python3 -m pip install --user zstandard"
            ) from exc
        try:
            raw = zstandard.ZstdDecompressor().decompress(raw)
        except Exception as exc:
            raise WechatHistoryError("zstd 解压消息正文失败") from exc
    return raw.decode("utf-8", errors="replace")


def _collapse_text(text):
    return re.sub(r"\s+", " ", text or "").strip()


def _split_msg_type(local_type):
    try:
        value = int(local_type)
    except (TypeError, ValueError):
        return 0, 0
    if value > 0xFFFFFFFF:
        return value & 0xFFFFFFFF, value >> 32
    return value, 0


def _parse_xml_root(text):
    if not text or len(text) > _XML_PARSE_MAX_LEN or _XML_UNSAFE_RE.search(text):
        return None
    try:
        return ET.fromstring(text)
    except ET.ParseError:
        return None


def _parse_app_message_info(content, local_type):
    if not content or "<appmsg" not in content:
        return None
    root = _parse_xml_root(content)
    if root is None:
        return None
    appmsg = root.find(".//appmsg")
    if appmsg is None:
        return None
    title = _collapse_text(appmsg.findtext("title") or "")
    url = _collapse_text(appmsg.findtext("url") or "")
    try:
        app_type = int((appmsg.findtext("type") or "").strip())
    except ValueError:
        app_type = _split_msg_type(local_type)[1]
    info = {
        "title": title,
        "url": url,
        "app_type": app_type,
    }
    appattach = appmsg.find("appattach")
    if appattach is not None:
        total = (appattach.findtext("totallen") or "").strip()
        if total.isdigit():
            info["total_len"] = int(total)
        file_ext = _collapse_text(
            appattach.findtext("fileext") or appmsg.findtext("fileext") or ""
        )
        if file_ext:
            info["file_ext"] = file_ext.lstrip(".")
    if app_type == 57:
        ref = appmsg.find(".//refermsg")
        ref_label = ""
        ref_content = ""
        if ref is not None:
            ref_label = _collapse_text(
                ref.findtext("displayname") or ref.findtext("fromusr") or ""
            )
            ref_content = _collapse_text(ref.findtext("content") or "")
        if len(ref_content) > 160:
            ref_content = ref_content[:160] + "..."
        info["refer_label"] = ref_label
        info["refer_content"] = ref_content
    return info


def _format_app_message_text(content, local_type):
    info = _parse_app_message_info(content, local_type)
    if info is None:
        return None
    if info["app_type"] == 57:
        quote_text = info["title"] or "[引用消息]"
        ref_content = info.get("refer_content") or ""
        if ref_content:
            ref_label = info.get("refer_label") or ""
            prefix = "回复 %s: " % ref_label if ref_label else "回复: "
            quote_text += "\n  ↳ %s%s" % (prefix, ref_content)
        return quote_text
    label = _APP_MESSAGE_TYPES.get(info["app_type"], "[链接/文件]")
    title = info["title"]
    url = info["url"]
    if title:
        return label + " " + title + (("\n" + url) if url else "")
    return label + (("\n" + url) if url else "")


def _parse_video_message_info(content):
    root = _parse_xml_root(content)
    if root is None:
        return {}
    node = root if root.tag == "videomsg" else root.find(".//videomsg")
    if node is None:
        return {}
    info = {}
    for attr in ("length", "playlength", "thumbwidth", "thumbheight"):
        value = (node.get(attr) or "").strip()
        if value.isdigit():
            info[attr] = int(value)
    return info


def _parse_voice_message_info(content):
    root = _parse_xml_root(content)
    if root is None:
        return {}
    node = root if root.tag == "voicemsg" else root.find(".//voicemsg")
    if node is None:
        return {}
    info = {}
    for attr in ("length", "voicelength", "voiceformat"):
        value = (node.get(attr) or "").strip()
        if value.isdigit():
            info[attr] = int(value)
    return info


def _parse_emoji_message_info(content):
    root = _parse_xml_root(content)
    if root is None:
        return {}
    node = root if root.tag == "emoji" else root.find(".//emoji")
    if node is None:
        return {}
    info = {}
    md5 = (node.get("md5") or "").strip().lower()
    if re.fullmatch(r"[0-9a-f]{32}", md5):
        info["md5"] = md5
    length = (node.get("len") or "").strip()
    if length.isdigit():
        info["len"] = int(length)
    return info


def _format_voip_message_text(content):
    if not content or "<voip" not in content:
        return None
    root = _parse_xml_root(content)
    if root is None:
        return "[通话]"
    raw_text = _collapse_text(root.findtext(".//msg") or "")
    if not raw_text:
        return "[通话]"
    status_map = {
        "Canceled": "已取消",
        "Line busy": "对方忙线",
        "Already answered elsewhere": "已在其他设备接听",
        "Declined on other device": "已在其他设备拒接",
        "Call canceled by caller": "主叫已取消",
        "Call not answered": "未接听",
        "Call wasn't answered": "未接听",
    }
    if raw_text.startswith("Duration:"):
        duration = raw_text.split(":", 1)[1].strip()
        return "[通话] 通话时长 %s" % duration if duration else "[通话]"
    return "[通话] %s" % status_map.get(raw_text, raw_text)


def _format_system_message(content):
    if not content:
        return "[系统消息]"
    root = _parse_xml_root(content)
    if root is None:
        return "[系统消息]"
    parts = []
    for tag in ("content", "template", "text", "title", "replacemsg"):
        for element in root.findall(".//" + tag):
            value = _collapse_text(element.text or "")
            if value:
                parts.append(value)
    text = _collapse_text(" ".join(parts))
    if not text:
        text = _collapse_text(" ".join(root.itertext()))
    if text:
        return "[系统消息] %s" % text[:300]
    return "[系统消息]"


def _format_non_text(local_type, content):
    base_type, _sub_type = _split_msg_type(local_type)
    if base_type == 3:
        return "[图片]"
    if base_type == 47:
        return "[表情]"
    if base_type == 34:
        return "[语音]"
    if base_type == 43:
        return "[视频]"
    if base_type == 42:
        return "[名片]"
    if base_type == 48:
        return "[位置]"
    if base_type == 50:
        return _format_voip_message_text(content) or "[通话]"
    if base_type == 49:
        return _format_app_message_text(content, local_type) or "[链接/文件]"
    if base_type == 10000:
        return _format_system_message(content)
    if base_type == 10002:
        return "[撤回消息]"
    return "[消息类型 %d]" % base_type


def _parse_message(row, id_to_username, self_username, split_sender_prefix,
                   include_non_text=False, media_resolver=None):
    (create_time, local_type, real_sender_id, content, content_type,
     local_id, packed_info_data) = row
    if type(create_time) is not int or not 0 <= create_time <= _MAX_UNIX_SECONDS:
        raise WechatHistoryError("消息 create_time 字段无效")
    base_type, _sub_type = _split_msg_type(local_type)
    if not isinstance(local_type, int) or base_type == 0:
        raise WechatHistoryError("消息 local_type 字段无效")
    if base_type != _TEXT_LOCAL_TYPE and not include_non_text:
        return None

    text = _decompress_content(content, content_type)
    sender_from_content = ""
    if split_sender_prefix and ":\n" in text:
        sender_from_content, text = text.split(":\n", 1)
    body = text if base_type == _TEXT_LOCAL_TYPE else _format_non_text(local_type, text)

    sender_username = ""
    if real_sender_id is not None:
        try:
            sender_username = id_to_username.get(int(real_sender_id), "")
        except (TypeError, ValueError):
            sender_username = ""
    if not sender_username:
        sender_username = sender_from_content

    outgoing = bool(self_username) and sender_username == self_username
    parsed = {"time": create_time, "outgoing": outgoing, "text": body}
    if include_non_text:
        if base_type == 3:
            if media_resolver is not None:
                parsed.update(
                    media_resolver.resolve_image(local_id, packed_info_data, text)
                )
            else:
                parsed["kind"] = "image"
                try:
                    from wechat_image import extract_md5_from_packed_info

                    md5 = (
                        extract_md5_from_packed_info(packed_info_data)
                        or extract_md5_from_packed_info(text)
                    )
                except Exception:
                    md5 = None
                if md5:
                    parsed["image_md5"] = md5
        elif base_type == 49:
            app_info = _parse_app_message_info(text, local_type)
            if app_info is not None:
                if media_resolver is not None:
                    parsed.update(media_resolver.resolve_app(app_info, local_id))
                elif app_info["app_type"] == 6:
                    parsed["kind"] = "file"
                    parsed["file_name"] = os.path.basename(app_info["title"])
                elif app_info["app_type"] == 57:
                    parsed["kind"] = "quote"
                else:
                    parsed["kind"] = "link"
                    parsed["link_title"] = app_info["title"]
                    parsed["link_url"] = app_info["url"]
        elif base_type == 43:
            info = _parse_video_message_info(text)
            if media_resolver is not None:
                parsed.update(media_resolver.resolve_video(packed_info_data, info))
            else:
                parsed["kind"] = "video"
                for key, value in info.items():
                    parsed["video_" + key] = value
        elif base_type == 34:
            import wechat_voice

            info = _parse_voice_message_info(text)
            transcript = wechat_voice.native_text(packed_info_data)
            if transcript:
                parsed.update(voice_text=transcript, voice_source="微信转写")
                parsed["text"] = "[语音] " + transcript
            if media_resolver is not None:
                parsed.update(media_resolver.resolve_voice(
                    info, local_id, existing_text=transcript, stamp=create_time
                ))
            else:
                parsed["kind"] = "voice"
                for key, value in info.items():
                    parsed["voice_" + key] = value
        elif base_type == 47:
            info = _parse_emoji_message_info(text)
            if media_resolver is not None:
                parsed.update(media_resolver.resolve_emoji(info))
            else:
                parsed["kind"] = "emoji"
                if info.get("md5"):
                    parsed["emoji_md5"] = info["md5"]
    return parsed


def _iter_db_rows(db_path, db_storage, keys, target_username, self_wxid,
                  split_sender_prefix, include_non_text=False,
                  media_resolver=None):
    table_hash = hashlib.md5(target_username.encode("utf-8")).hexdigest()
    table_name = "Msg_%s" % table_hash
    if not _MSG_TABLE_RE.fullmatch(table_name):
        raise WechatHistoryError("消息表名无效")

    with _open_db(db_path, db_storage, keys) as connection:
        try:
            exists = connection.execute(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
                (table_name,),
            ).fetchone()
            if not exists:
                return
            columns = _table_columns(connection, table_name)
            required = {"local_type", "create_time", "message_content"}
            if not required <= columns:
                raise WechatHistoryError("消息表缺少必要字段")
            sender_expr = (
                "real_sender_id" if "real_sender_id" in columns else "NULL"
            )
            type_expr = (
                "WCDB_CT_message_content"
                if "WCDB_CT_message_content" in columns
                else "NULL"
            )
            local_expr = "local_id" if "local_id" in columns else "NULL"
            packed_expr = (
                "packed_info_data" if "packed_info_data" in columns else "NULL"
            )
            sql = (
                'SELECT create_time, local_type, %s, message_content, %s, %s, %s '
                'FROM "%s" '
                "%s"
                "ORDER BY create_time ASC"
                % (
                    sender_expr, type_expr, local_expr, packed_expr, table_name,
                    "" if include_non_text else "WHERE (local_type & 4294967295) = 1 ",
                )
            )
            id_to_username = _load_name2id(connection)
            candidates = _accounts_candidates(db_storage.parent, self_wxid)
            self_username = _resolve_self_username(candidates, id_to_username)
            cursor = connection.execute(sql)
            for row in cursor:
                parsed = _parse_message(
                    row,
                    id_to_username,
                    self_username,
                    split_sender_prefix,
                    include_non_text,
                    media_resolver,
                )
                if parsed is not None:
                    yield parsed
        except sqlite3.Error as exc:
            raise WechatHistoryError("读取消息表失败：%s" % exc) from exc


def read_wechat_room(account_path, keys, room, self_wxid=None,
                     include_non_text=False, image_dir=None,
                     resolve_media=False, transcribe_voice=False):
    """流式读取账号数据库指定群的聊天消息。

    生成器在开始迭代时校验参数并打开数据库；每次产出
    ``{"time": int, "outgoing": bool, "text": str}``，按时间非递减合并
    message_*.db 各分库。方向通过 Name2Id 映射发送者并与当前账号比较。

    参数:
        account_path: 微信账号数据目录（包含 db_storage）或 db_storage 本身。
        keys: wechat_sqlcipher.load_keys() 返回的映射；明文库可为 None/{}。
        room: 群 ID，例如 12345@chatroom。
        self_wxid: 可选，当前账号 wxid；用于覆盖从目录名推断的值。
        include_non_text: 是否将图片/表情/链接/系统等非文字消息格式化为占位/摘要。
        image_dir: 可选；提供时把图片消息解密到该私有目录并在结果中增加图片路径。
        resolve_media: 同时解析链接、文件、视频、语音、表情等结构化媒体信息。
    """
    _validate_room(room)
    self_wxid = _validate_self_wxid(self_wxid)
    if keys is None:
        keys = {}
    if not isinstance(keys, dict):
        raise WechatHistoryError("keys 必须是密钥映射")
    db_storage, _account_root = _resolve_account_paths(account_path)
    message_dbs = _message_db_paths(db_storage)
    resolver = None
    if include_non_text and (
        image_dir is not None or resolve_media or transcribe_voice
    ):
        from wechat_media import MediaResolver

        resolver = MediaResolver(
            db_storage, room, image_dir, keys=keys,
            transcribe_voice=transcribe_voice,
        )
    streams = [
        _iter_db_rows(
            db_path, db_storage, keys, room, self_wxid, True, include_non_text,
            resolver,
        )
        for db_path in message_dbs
    ]
    try:
        yield from heapq.merge(*streams, key=lambda row: row["time"])
    finally:
        for stream in streams:
            try:
                stream.close()
            except Exception:
                pass


def _validate_target(target, field_name):
    if not isinstance(target, str) or not target.strip():
        raise WechatHistoryError("%s 不能为空" % field_name)
    if "\x00" in target or len(target) > 256:
        raise WechatHistoryError("%s 无效" % field_name)
    return target


def read_wechat_conversation(account_path, keys, target_username, self_wxid=None,
                             include_non_text=False, image_dir=None,
                             resolve_media=False, transcribe_voice=False):
    """流式读取账号数据库中指定联系人/群的具体会话消息。

    与 read_wechat_room 不同，按 username/wxid 直接定位 Msg_<md5(username)>，
    可用于私聊；私聊正文不会去除 ":\n" 前的发送者前缀。群聊仍按
    username.endswith("@chatroom") 处理发送者前缀。
    """
    target_username = _validate_target(target_username, "target_username")
    self_wxid = _validate_self_wxid(self_wxid)
    if keys is None:
        keys = {}
    if not isinstance(keys, dict):
        raise WechatHistoryError("keys 必须是密钥映射")
    db_storage, _account_root = _resolve_account_paths(account_path)
    message_dbs = _message_db_paths(db_storage)
    split_prefix = target_username.endswith("@chatroom")
    resolver = None
    if include_non_text and (
        image_dir is not None or resolve_media or transcribe_voice
    ):
        from wechat_media import MediaResolver

        resolver = MediaResolver(
            db_storage, target_username, image_dir, keys=keys,
            transcribe_voice=transcribe_voice,
        )
    streams = [
        _iter_db_rows(
            db_path, db_storage, keys, target_username, self_wxid, split_prefix,
            include_non_text, resolver,
        )
        for db_path in message_dbs
    ]
    try:
        yield from heapq.merge(*streams, key=lambda row: row["time"])
    finally:
        for stream in streams:
            try:
                stream.close()
            except Exception:
                pass


def _contact_display(source):
    return source.get("remark") or source.get("nick_name") or source.get("alias") or source["username"]


def find_wechat_contacts(account_path, keys, query, limit=30):
    """在 contact/contact.db 中按 wxid、微信号、备注、昵称查找联系人。"""
    if type(limit) is not int or limit < 1:
        raise WechatHistoryError("联系人返回条数必须大于 0")
    query = _validate_target(query, "query")
    if keys is None:
        keys = {}
    if not isinstance(keys, dict):
        raise WechatHistoryError("keys 必须是密钥映射")
    db_storage, _account_root = _resolve_account_paths(account_path)
    contact_db = db_storage / "contact" / "contact.db"
    if not contact_db.is_file() or contact_db.is_symlink():
        raise WechatHistoryError("未找到 contact/contact.db")
    needle = query.casefold()
    matches = []
    with _open_db(contact_db, db_storage, keys) as connection:
        try:
            exists = connection.execute(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'contact'"
            ).fetchone()
            if not exists:
                raise WechatHistoryError("contact.db 缺少 contact 表")
            columns = _table_columns(connection, "contact")
            if "username" not in columns:
                raise WechatHistoryError("contact 表缺少 username 字段")
            select_cols = [
                col if col in columns else "NULL"
                for col in ("username", "alias", "remark", "nick_name")
            ]
            rows = connection.execute(
                'SELECT %s FROM "contact"' % ", ".join(select_cols)
            ).fetchall()
        except sqlite3.Error as exc:
            raise WechatHistoryError("读取联系人失败：%s" % exc) from exc
    for username, alias, remark, nick_name in rows:
        if not isinstance(username, str) or not username:
            continue
        fields = [alias or "", remark or "", nick_name or ""]
        if not all(isinstance(value, str) for value in fields):
            continue
        values = [username] + fields
        if not any(needle in value.casefold() for value in values):
            continue
        exact = any(needle == value.casefold() for value in values if value)
        entry = {
            "username": username,
            "alias": alias or "",
            "remark": remark or "",
            "nick_name": nick_name or "",
        }
        entry["display_name"] = _contact_display(entry)
        matches.append((0 if exact else 1, entry))
    matches.sort(key=lambda item: (item[0], item[1]["display_name"].casefold(), item[1]["username"]))
    results = []
    seen = set()
    for _rank, entry in matches:
        if entry["username"] in seen:
            continue
        seen.add(entry["username"])
        results.append(entry)
        if len(results) >= limit:
            break
    return results


def resolve_wechat_contact(account_path, keys, query):
    """把联系人名称/wxid 解析为唯一联系人；存在歧义或未找到时报错。"""
    query = _validate_target(query, "query")
    needle = query.casefold()
    matches = find_wechat_contacts(account_path, keys, query, limit=30)
    exact = [
        entry for entry in matches
        if any(
            needle == value.casefold()
            for value in (
                entry["username"], entry["alias"], entry["remark"], entry["nick_name"]
            )
            if value
        )
    ]
    if len(exact) == 1:
        return exact[0]
    if len(exact) > 1:
        matches = exact
    if len(matches) == 1:
        return matches[0]
    if not matches:
        raise WechatHistoryError("未找到联系人：%s" % query)
    candidates = "；".join(
        "%s（%s%s）" % (
            entry["display_name"],
            entry["username"],
            "，微信号 " + entry["alias"] if entry["alias"] else "",
        )
        for entry in matches[:5]
    )
    raise WechatHistoryError("匹配到多个联系人，请提供更精确的 wxid 或微信号：%s" % candidates)
