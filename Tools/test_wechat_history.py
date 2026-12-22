"""Fictional-data tests for encrypted WeChat message database querying."""

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_wechat_sqlcipher import (
    create_reserved_sqlite,
    encrypt_sqlcipher,
    insert_sql,
)
from wechat_history import (
    WechatHistoryError,
    find_wechat_contacts,
    read_wechat_conversation,
    read_wechat_room,
    resolve_wechat_contact,
)
from wechat_sqlcipher import load_keys

ROOM = "123456@chatroom"
OTHER_ROOM = "999@chatroom"
ACCOUNT_DIR_NAME = "wxid_self_abcd"
SELF_WXID = "wxid_self"


def msg_table(room):
    return "Msg_%s" % hashlib.md5(room.encode("utf-8")).hexdigest()


MSG_COLUMNS = [
    "local_id",
    "local_type",
    "create_time",
    "real_sender_id",
    "message_content",
    "WCDB_CT_message_content",
]


def make_messages_db(path, room, rows, extra_tables=()):
    statements = [
        "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
        insert_sql("Name2Id", ["rowid", "user_name"], [1, SELF_WXID]),
        insert_sql("Name2Id", ["rowid", "user_name"], [2, "wxid_member"]),
        insert_sql("Name2Id", ["rowid", "user_name"], [3, "wxid_other"]),
        "CREATE TABLE %s (%s)" % (
            msg_table(room),
            ", ".join(
                [
                    "local_id INTEGER PRIMARY KEY",
                    "local_type INTEGER",
                    "create_time INTEGER",
                    "real_sender_id INTEGER",
                    "message_content TEXT",
                    "WCDB_CT_message_content INTEGER",
                ]
            ),
        ),
    ]
    for row in rows:
        statements.append(insert_sql(msg_table(room), MSG_COLUMNS, row))
    statements.extend(extra_tables)
    create_reserved_sqlite(path, statements)


class WechatHistoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.account = self.tmp / ACCOUNT_DIR_NAME
        self.message_dir = self.account / "db_storage" / "message"
        self.message_dir.mkdir(parents=True)

        shard0_rows = [
            (101, 1, 1700000100, 2, "wxid_member:\n虚构消息：需求说明", None),
            (102, 1, 1700000200, 1, "wxid_self:\n虚构回复：收到", None),
            (103, 3, 1700000250, 2, "wxid_member:\n<图片占位>", None),
        ]
        other_rows = [
            (201, 1, 1700000150, 2, "wxid_member:\n其他群的虚构消息", None),
        ]
        shard1_rows = [
            (301, 1, 1700000050, 2, "wxid_member:\n更早虚构消息", None),
            (302, 1, 1700000300, 1, "没有发送者前缀的正文", None),
        ]
        shard0_plain = self.tmp / "plain0.db"
        shard1_plain = self.tmp / "plain1.db"
        make_messages_db(
            shard0_plain,
            ROOM,
            shard0_rows,
            extra_tables=[
                "CREATE TABLE %s (%s)"
                % (
                    msg_table(OTHER_ROOM),
                    ", ".join(
                        [
                            "local_id INTEGER PRIMARY KEY",
                            "local_type INTEGER",
                            "create_time INTEGER",
                            "real_sender_id INTEGER",
                            "message_content TEXT",
                            "WCDB_CT_message_content INTEGER",
                        ]
                    ),
                ),
                insert_sql(msg_table(OTHER_ROOM), MSG_COLUMNS, other_rows[0]),
            ],
        )
        make_messages_db(shard1_plain, ROOM, shard1_rows)

        self.keys = {}
        for rel, plain, name in (
            ("message/message_0.db", shard0_plain, "message_0.db"),
            ("message/message_1.db", shard1_plain, "message_1.db"),
        ):
            enc_key = hashlib.sha256((name + "-key").encode()).digest()
            salt = hashlib.sha256((name + "-salt").encode()).digest()[:16]
            encrypt_sqlcipher(
                plain, self.message_dir / name, enc_key, salt
            )
            self.keys[rel] = {"enc_key": enc_key.hex()}
        self.keys_file = self.tmp / "all_keys.json"
        self.keys_file.write_text(json.dumps(self.keys), encoding="utf-8")

    def test_reads_all_shards_in_order_and_filters(self):
        rows = list(read_wechat_room(self.account, load_keys(self.keys_file), ROOM))
        self.assertEqual(
            rows,
            [
                {"time": 1700000050, "outgoing": False, "text": "更早虚构消息"},
                {"time": 1700000100, "outgoing": False, "text": "虚构消息：需求说明"},
                {"time": 1700000200, "outgoing": True, "text": "虚构回复：收到"},
                {"time": 1700000300, "outgoing": True, "text": "没有发送者前缀的正文"},
            ],
        )

    def test_self_wxid_override_changes_direction(self):
        rows = list(
            read_wechat_room(
                self.account, self.keys, ROOM, self_wxid="wxid_member"
            )
        )
        by_time = {row["time"]: row for row in rows}
        self.assertTrue(by_time[1700000100]["outgoing"])
        self.assertFalse(by_time[1700000200]["outgoing"])

    def test_missing_key_raises_clear_error(self):
        keys = dict(self.keys)
        del keys["message/message_1.db"]
        with self.assertRaises(WechatHistoryError) as raised:
            list(read_wechat_room(self.account, keys, ROOM))
        self.assertIn("密钥", str(raised.exception))

    def test_invalid_room_and_account(self):
        with self.assertRaises(WechatHistoryError):
            list(read_wechat_room(self.account, self.keys, "../1@chatroom"))
        with self.assertRaises(WechatHistoryError):
            list(read_wechat_room(self.tmp / "missing", self.keys, ROOM))

    def test_plaintext_database_path_is_supported(self):
        plain_account = self.tmp / "plain_account"
        plain_message_dir = plain_account / "db_storage" / "message"
        plain_message_dir.mkdir(parents=True)
        make_messages_db(
            plain_message_dir / "message_0.db",
            ROOM,
            [(1, 1, 1700000000, 1, "wxid_self:\n明文虚构消息", None)],
        )
        rows = list(read_wechat_room(plain_account, {}, ROOM))
        self.assertEqual(
            rows,
            [{"time": 1700000000, "outgoing": False, "text": "明文虚构消息"}],
        )

    def test_temporary_decrypted_copy_is_removed(self):
        tmp_root = self.tmp / "private-tmp"
        tmp_root.mkdir()
        with mock.patch("tempfile.tempdir", str(tmp_root)):
            rows = list(read_wechat_room(self.account, self.keys, ROOM))
        self.assertEqual(len(rows), 4)
        self.assertEqual(list(tmp_root.iterdir()), [])

    def test_compressed_content_without_zstandard_raises(self):
        account = self.tmp / "zstd_account"
        message_dir = account / "db_storage" / "message"
        message_dir.mkdir(parents=True)
        plain = self.tmp / "zstd_plain.db"
        make_messages_db(
            plain,
            ROOM,
            [(1, 1, 1700000000, 1, b"\x28\xb5\x2f\xfd\x00\x00", 4)],
        )
        enc_key = hashlib.sha256(b"zstd-key").digest()
        salt = hashlib.sha256(b"zstd-salt").digest()[:16]
        encrypt_sqlcipher(plain, message_dir / "message_0.db", enc_key, salt)
        with mock.patch.dict(sys.modules, {"zstandard": None}):
            with self.assertRaises(WechatHistoryError) as raised:
                list(
                    read_wechat_room(
                        account,
                        {"message/message_0.db": {"enc_key": enc_key.hex()}},
                        ROOM,
                    )
                )
        self.assertIn("zstandard", str(raised.exception))

    def test_query_group_cli_uses_wechat_account(self):
        result = subprocess.run(
            [
                sys.executable,
                "-B",
                str(Path(__file__).with_name("query_group.py")),
                ROOM,
                "--wechat-account",
                str(self.account),
                "--keys-file",
                str(self.keys_file),
                "--keyword",
                "需求",
                "--limit",
                "10",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("本地微信账号数据库中匹配 1 条", result.stdout)
        self.assertIn("虚构消息：需求说明", result.stdout)
        self.assertNotIn("wxid_member", result.stdout)

        full = subprocess.run(
            [
                sys.executable,
                "-B",
                str(Path(__file__).with_name("query_group.py")),
                ROOM,
                "--wechat-account",
                str(self.account),
                "--keys-file",
                str(self.keys_file),
                "--limit",
                "10",
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(full.returncode, 0, full.stderr)
        self.assertIn("本地微信账号数据库中匹配 4 条", full.stdout)
        self.assertLess(full.stdout.index("更早虚构消息"), full.stdout.index("虚构消息：需求说明"))
        self.assertIn("我", full.stdout)
        self.assertIn("群成员", full.stdout)

    def test_contact_lookup_and_direct_conversation(self):
        account = self.tmp / "wxid_self_cafe"
        db_storage = account / "db_storage"
        (db_storage / "contact").mkdir(parents=True)
        (db_storage / "message").mkdir()
        create_reserved_sqlite(db_storage / "contact" / "contact.db", [
            "CREATE TABLE contact (id INTEGER PRIMARY KEY, username TEXT, alias TEXT, remark TEXT, nick_name TEXT)",
            insert_sql("contact", ["id", "username", "alias", "remark", "nick_name"],
                       [1, "wxid_target", "litang0908", "", "李唐"]),
            insert_sql("contact", ["id", "username", "alias", "remark", "nick_name"],
                       [2, "wxid_litang_other", "litang0908_2", "", "李唐二号"]),
        ])
        target = "wxid_target"
        table = msg_table(target)
        create_reserved_sqlite(db_storage / "message" / "message_0.db", [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, SELF_WXID]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, target]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER)" % table,
            insert_sql(
                table, MSG_COLUMNS,
                [1, 1, 1700000400, 1, "含冒号:\n下一行也不截断", None],
            ),
            insert_sql(
                table, MSG_COLUMNS,
                [2, 1, 1700000410, 2, "对方虚构私聊消息", None],
            ),
        ])
        contacts = find_wechat_contacts(account, {}, "litang0908")
        self.assertEqual(contacts[0]["username"], target)
        resolved = resolve_wechat_contact(account, {}, "litang0908")
        self.assertEqual(resolved["username"], target)
        self.assertEqual(resolved["display_name"], "李唐")
        self.assertEqual(resolve_wechat_contact(account, {}, "李唐")["username"], target)
        self.assertEqual(resolve_wechat_contact(account, {}, "wxid_target")["username"], target)
        with self.assertRaises(WechatHistoryError):
            resolve_wechat_contact(account, {}, "不存在的人")
        rows = list(read_wechat_conversation(account, {}, target))
        self.assertEqual(
            rows,
            [
                {"time": 1700000400, "outgoing": True, "text": "含冒号:\n下一行也不截断"},
                {"time": 1700000410, "outgoing": False, "text": "对方虚构私聊消息"},
            ],
        )

    def test_include_non_text_messages(self):
        rows = list(read_wechat_room(self.account, self.keys, ROOM,
                                     include_non_text=True))
        rendered = [(row["time"], row["text"]) for row in rows]
        self.assertIn((1700000250, "[图片]"), rendered)
        self.assertEqual(len(rows), 5)

        account = self.tmp / "wxid_self_demo"
        db_storage = account / "db_storage"
        (db_storage / "message").mkdir(parents=True)
        target = "wxid_target"
        table = msg_table(target)
        link_xml = (
            "<msg><appmsg><title>虚构链接标题</title>"
            "<url>https://example.invalid/a</url><type>5</type></appmsg></msg>"
        )
        quote_xml = (
            "<msg><appmsg><title>虚构引用</title><type>57</type>"
            "<refermsg><displayname>李唐</displayname>"
            "<content>原始虚构消息</content></refermsg></appmsg></msg>"
        )
        sys_xml = (
            '<sysmsg type="revokemsg"><revokemsg>'
            "<content>你撤回了一条消息</content></revokemsg></sysmsg>"
        )
        statements = [
            "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT)",
            insert_sql("Name2Id", ["rowid", "user_name"], [1, SELF_WXID]),
            insert_sql("Name2Id", ["rowid", "user_name"], [2, target]),
            "CREATE TABLE %s (local_id INTEGER PRIMARY KEY, local_type INTEGER, create_time INTEGER, real_sender_id INTEGER, message_content TEXT, WCDB_CT_message_content INTEGER)" % table,
            insert_sql(table, MSG_COLUMNS,
                       [1, 1, 1700000500, 2, "普通文字", None]),
            insert_sql(table, MSG_COLUMNS,
                       [2, 3, 1700000501, 2, b"binary-image", None]),
            insert_sql(table, MSG_COLUMNS,
                       [3, 49, 1700000502, 2, link_xml, None]),
            insert_sql(table, MSG_COLUMNS,
                       [4, 49, 1700000503, 2, quote_xml, None]),
            insert_sql(table, MSG_COLUMNS,
                       [5, 10000, 1700000504, 1, sys_xml, None]),
        ]
        try:
            import zstandard
        except ImportError:
            zstandard = None
        if zstandard is not None:
            compressed = zstandard.ZstdCompressor().compress(link_xml.encode())
            statements.append(insert_sql(
                table, MSG_COLUMNS,
                [6, 49, 1700000505, 2, compressed, 4],
            ))
        create_reserved_sqlite(db_storage / "message" / "message_0.db", statements)

        text_only = list(read_wechat_conversation(account, {}, target))
        self.assertEqual([row["text"] for row in text_only], ["普通文字"])
        all_rows = list(read_wechat_conversation(
            account, {}, target, include_non_text=True
        ))
        texts = [row["text"] for row in all_rows]
        self.assertEqual(texts[:5], [
            "普通文字",
            "[图片]",
            "[链接] 虚构链接标题\nhttps://example.invalid/a",
            "虚构引用\n  ↳ 回复 李唐: 原始虚构消息",
            "[系统消息] 你撤回了一条消息",
        ])
        if zstandard is not None:
            self.assertEqual(len(all_rows), 6)
            self.assertEqual(
                texts[5],
                "[链接] 虚构链接标题\nhttps://example.invalid/a",
            )


if __name__ == "__main__":
    unittest.main()
