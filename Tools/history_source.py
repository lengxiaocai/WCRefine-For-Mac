"""只读接入调用方明确提供的微信聊天记录明文 SQLite 导出库。

安全边界：
- 只打开 read_export() 的 path 参数所指向的、调用方明确提供的文件。
- 不定位或访问微信内部数据库，不解密、不提取密钥、不操作页面、不联网、
  不发送消息，也不对导出库执行任何写操作。
- SQL 使用固定文本；account 和 room 只作为绑定参数，绝不拼接进 SQL。
- 以 SQLite URI mode=ro 打开，并设置 PRAGMA query_only = ON；结果流式产出。

导出库约定：
- 表 messages(account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER,
  body TEXT)，且恰好包含这五列。
- account、room 必须与入参按 BINARY 规则完全相等，不做前缀、LIKE 或大小写
  不敏感匹配。
- timestamp 是 Unix 秒，必须为 [0, 253402300799] 内的整数（1970-01-01 至
  9999-12-31 UTC）；outgoing 必须为整数 0 或 1；body 必须为 TEXT。
- 仅校验被选中的行；其他账号、群中的异常数据不会导致本次查询失败。
- 按 timestamp 非递减输出 {"time": int, "outgoing": bool, "text": str}；
  相同时间戳的行之间不保证顺序。

关于官方接口：
- 本模块在离线环境实现，未能联网核实普通个人微信是否存在官方历史消息查询
  接口，因此结论为“未知”。本模块不依赖任何官方或第三方在线接口。
"""

import os
import sqlite3
import stat
from typing import Any, Dict, Iterator, Union
from urllib.parse import quote

__all__ = ["ExportError", "read_export"]

_EXPECTED_COLUMNS = {
    "account": "TEXT",
    "room": "TEXT",
    "timestamp": "INTEGER",
    "outgoing": "INTEGER",
    "body": "TEXT",
}
_MIN_UNIX_SECONDS = 0
_MAX_UNIX_SECONDS = 253402300799  # 9999-12-31T23:59:59Z

# 固定 SQL。选择条件显式使用 BINARY，避免导出表上的 NOCASE 等排序规则把
# 相近账号或群误纳入结果；实际数据仍会被 _convert_row() 二次校验。
_SELECT_SQL = """
    SELECT account, room, timestamp, outgoing, body
    FROM messages
    WHERE account COLLATE BINARY = ?
      AND room COLLATE BINARY = ?
    ORDER BY timestamp ASC
"""


class ExportError(ValueError):
    """导出文件结构、字段值或选择参数不符合约定。"""


def _validate_selector(name, value):
    if not isinstance(value, str):
        raise TypeError("%s 必须是字符串" % name)
    if not value:
        raise ExportError("%s 不能为空字符串" % name)
    if "\x00" in value:
        raise ExportError("%s 不能包含 NUL 字符" % name)
    try:
        value.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise ExportError("%s 必须是可编码为 UTF-8 的文本" % name) from exc


def _normalize_path(path):
    try:
        raw_path = os.fspath(path)
    except TypeError as exc:
        raise TypeError("path 必须是 str、bytes 或 os.PathLike 对象") from exc
    if isinstance(raw_path, bytes):
        raw_path = os.fsdecode(raw_path)
    if not isinstance(raw_path, str):
        raise TypeError("path 必须解析为文本路径")
    if not raw_path:
        raise ExportError("path 不能为空字符串")
    if "\x00" in raw_path:
        raise ExportError("path 不能包含 NUL 字符")

    absolute_path = os.path.abspath(raw_path)
    file_info = os.stat(absolute_path)
    if not stat.S_ISREG(file_info.st_mode):
        raise ExportError("导出路径必须指向普通文件")
    return absolute_path


def _read_only_uri(absolute_path):
    # quote() 会转义 ?、#、%、空格和非 ASCII 字符，避免它们被当作 URI 语法；
    # 调用方无法借此注入 mode=rwc 等额外 URI 参数。
    encoded_path = quote(
        absolute_path, safe="/", encoding="utf-8", errors="surrogateescape"
    )
    return "file:%s?mode=ro" % encoded_path


def _validate_schema(connection):
    table = connection.execute(
        "SELECT type FROM sqlite_master WHERE name = ? COLLATE BINARY",
        ("messages",),
    ).fetchone()
    if table is None:
        raise ExportError("导出库缺少 messages 表")
    if table[0] != "table":
        raise ExportError("messages 必须是表，不能是 %s" % table[0])

    columns = connection.execute('PRAGMA table_info("messages")').fetchall()
    actual_types = {}
    for column in columns:
        # PRAGMA table_info 的列依次为：
        # cid, name, type, notnull, dflt_value, pk
        actual_types[column[1]] = (column[2] or "").strip().upper()

    if (
        len(columns) != len(_EXPECTED_COLUMNS)
        or set(actual_types) != set(_EXPECTED_COLUMNS)
    ):
        raise ExportError(
            "messages 表必须恰好包含这些列：%s" % ", ".join(_EXPECTED_COLUMNS)
        )
    for name, expected_type in _EXPECTED_COLUMNS.items():
        if actual_types[name] != expected_type:
            raise ExportError(
                "messages.%s 的声明类型必须是 %s" % (name, expected_type)
            )


def _convert_row(row, row_number, account, room):
    if len(row) != 5:
        raise ExportError("第 %d 条选中记录列数异常" % row_number)
    row_account, row_room, timestamp, outgoing, body = row

    if (
        type(row_account) is not str
        or row_account != account
        or type(row_room) is not str
        or row_room != room
    ):
        raise ExportError("第 %d 条选中记录的账号或群与请求不完全一致" % row_number)

    if type(timestamp) is not int:
        raise ExportError("第 %d 条选中记录的 timestamp 不是整数" % row_number)
    if not _MIN_UNIX_SECONDS <= timestamp <= _MAX_UNIX_SECONDS:
        raise ExportError(
            "第 %d 条选中记录的 timestamp 超出支持的 Unix 秒范围" % row_number
        )

    if type(outgoing) is not int or outgoing not in (0, 1):
        raise ExportError(
            "第 %d 条选中记录的 outgoing 必须是整数 0 或 1" % row_number
        )

    if type(body) is not str:
        raise ExportError("第 %d 条选中记录的 body 不是文本" % row_number)

    return {
        "time": timestamp,
        "outgoing": outgoing == 1,
        "text": body,
    }


def read_export(
    path: Union[str, bytes, os.PathLike],
    account: str,
    room: str,
) -> Iterator[Dict[str, Any]]:
    """从调用方明确提供的明文 SQLite 导出库流式读取已授权历史消息。

    生成器在开始迭代时才校验参数并打开文件；每次产出一个新的 dict：
    ``{"time": int, "outgoing": bool, "text": str}``。

    参数:
        path: 导出库路径，支持 str、bytes 或 os.PathLike。
        account: 要读取的账号，必须与库中值完全相等。
        room: 要读取的群，必须与库中值完全相等。

    异常:
        TypeError: path、account 或 room 类型错误。
        FileNotFoundError / OSError: 路径不存在或无法访问。
        ExportError: 路径不是普通文件，或数据库、结构、字段值不符合约定。
    """
    _validate_selector("account", account)
    _validate_selector("room", room)
    absolute_path = _normalize_path(path)

    connection = None
    cursor = None
    try:
        try:
            connection = sqlite3.connect(
                _read_only_uri(absolute_path),
                uri=True,
                isolation_level=None,
            )
            connection.execute("PRAGMA query_only = ON")
            _validate_schema(connection)
            cursor = connection.execute(_SELECT_SQL, (account, room))
        except sqlite3.Error as exc:
            raise ExportError("无法只读打开或校验 SQLite 导出库：%s" % exc) from exc

        try:
            for row_number, row in enumerate(cursor, 1):
                yield _convert_row(row, row_number, account, room)
        except sqlite3.Error as exc:
            raise ExportError("读取 SQLite 导出库失败：%s" % exc) from exc
    finally:
        if cursor is not None:
            try:
                cursor.close()
            except sqlite3.Error:
                pass
        if connection is not None:
            try:
                connection.close()
            except sqlite3.Error:
                pass
