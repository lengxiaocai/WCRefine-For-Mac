"""Fictional-data tests for history_source.read_export.

All account IDs, room IDs, timestamps, and message bodies below are invented.
No test reads a real WeChat database or any file outside its temporary directory.
"""

import inspect
import os
import sqlite3
import stat
import tempfile
import unittest
from pathlib import Path

from history_source import ExportError, read_export


SCHEMA = (
    "CREATE TABLE messages ("
    "account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, body TEXT)"
)
INSERT_SQL = (
    "INSERT INTO messages (account, room, timestamp, outgoing, body) "
    "VALUES (?, ?, ?, ?, ?)"
)

ACCOUNT = "acct-demo"
ROOM = "room-demo@chatroom"
PLUGIN_INSTALLED_AT = 1_700_000_000


class ReadExportTests(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmpdir.cleanup)
        self.tmp = Path(self._tmpdir.name)

    def make_db(self, rows=(), *, name="export.sqlite", schema=SCHEMA):
        path = self.tmp / name
        conn = sqlite3.connect(str(path))
        try:
            if schema is not None:
                conn.execute(schema)
            if rows:
                conn.executemany(INSERT_SQL, rows)
            conn.commit()
        finally:
            conn.close()
        return path

    def test_returns_authorized_messages_older_than_plugin_install(self):
        rows = [
            (ACCOUNT, ROOM, 1451606460, 1, "虚构回复：收到，按计划进行。"),
            (ACCOUNT, ROOM, 1451606400, 0, "虚构消息：第一条，含换行\n第二行"),
            (ACCOUNT, ROOM, 1451606520, 0, ""),
        ]
        path = self.make_db(rows)

        stream = read_export(path, ACCOUNT, ROOM)
        self.assertTrue(inspect.isgenerator(stream))
        messages = list(stream)

        self.assertEqual(
            messages,
            [
                {
                    "time": 1451606400,
                    "outgoing": False,
                    "text": "虚构消息：第一条，含换行\n第二行",
                },
                {
                    "time": 1451606460,
                    "outgoing": True,
                    "text": "虚构回复：收到，按计划进行。",
                },
                {"time": 1451606520, "outgoing": False, "text": ""},
            ],
        )
        for message in messages:
            self.assertEqual(set(message), {"time", "outgoing", "text"})
            self.assertIs(type(message["time"]), int)
            self.assertIs(type(message["outgoing"]), bool)
            self.assertIs(type(message["text"]), str)
            self.assertLess(message["time"], PLUGIN_INSTALLED_AT)

    def test_orders_rows_by_timestamp_ascending(self):
        rows = [
            (ACCOUNT, ROOM, 1451606520, 0, "虚构：第三"),
            (ACCOUNT, ROOM, 1451606400, 1, "虚构：最早"),
            (ACCOUNT, ROOM, 1451606460, 0, "虚构：同秒一"),
            (ACCOUNT, ROOM, 1451606460, 1, "虚构：同秒二"),
            (ACCOUNT, ROOM, 1451606430, 0, "虚构：第二"),
        ]
        path = self.make_db(rows)

        messages = list(read_export(path, ACCOUNT, ROOM))

        self.assertEqual(
            [message["time"] for message in messages],
            [1451606400, 1451606430, 1451606460, 1451606460, 1451606520],
        )
        self.assertCountEqual(
            [message["text"] for message in messages if message["time"] == 1451606460],
            ["虚构：同秒一", "虚构：同秒二"],
        )

    def test_isolates_exact_account_and_room(self):
        rows = [
            (ACCOUNT, ROOM, 1451606400, 0, "虚构：选中一"),
            (ACCOUNT, ROOM, 1451606401, 1, "虚构：选中二"),
            ("acct-demo-other", ROOM, 1451606402, 0, "虚构：账号前缀"),
            ("Acct-demo", ROOM, 1451606403, 0, "虚构：账号大小写不同"),
            (ACCOUNT, "room-demo@chatroom-other", 1451606404, 0, "虚构：群前缀"),
            (ACCOUNT, "ROOM-DEMO@CHATROOM", 1451606405, 0, "虚构：群大小写不同"),
            (ACCOUNT, "room-demo", 1451606406, 0, "虚构：另一个群"),
        ]
        path = self.make_db(rows)

        messages = list(read_export(path, ACCOUNT, ROOM))

        self.assertEqual(
            messages,
            [
                {"time": 1451606400, "outgoing": False, "text": "虚构：选中一"},
                {"time": 1451606401, "outgoing": True, "text": "虚构：选中二"},
            ],
        )

    def test_isolates_exact_case_even_with_case_insensitive_columns(self):
        schema = (
            "CREATE TABLE messages ("
            "account TEXT COLLATE NOCASE, room TEXT COLLATE NOCASE, "
            "timestamp INTEGER, outgoing INTEGER, body TEXT)"
        )
        rows = [
            (ACCOUNT, ROOM, 1451606400, 0, "虚构：精确匹配"),
            (ACCOUNT.upper(), ROOM, 1451606401, 0, "虚构：账号大小写不同"),
            (ACCOUNT, ROOM.upper(), 1451606402, 0, "虚构：群大小写不同"),
        ]
        path = self.make_db(rows, schema=schema)

        self.assertEqual(
            list(read_export(path, ACCOUNT, ROOM)),
            [{"time": 1451606400, "outgoing": False, "text": "虚构：精确匹配"}],
        )

    def test_invalid_rows_for_other_selectors_do_not_break_or_leak(self):
        rows = [
            (ACCOUNT, ROOM, 1451606400, 0, "虚构：可选消息"),
            ("other-account", ROOM, "not-a-timestamp", 7, sqlite3.Binary(b"\x00\x01")),
            (ACCOUNT, "other-room", None, None, None),
        ]
        path = self.make_db(rows)

        self.assertEqual(
            list(read_export(path, ACCOUNT, ROOM)),
            [
                {"time": 1451606400, "outgoing": False, "text": "虚构：可选消息"},
            ],
        )

    def test_returns_empty_when_nothing_matches(self):
        rows = [
            ("other-account", ROOM, 1451606400, 0, "虚构：其他账号"),
            (ACCOUNT, "other-room", 1451606401, 0, "虚构：其他群"),
        ]
        path = self.make_db(rows)

        self.assertEqual(list(read_export(path, ACCOUNT, ROOM)), [])

    def test_selector_values_are_parameters_not_sql(self):
        path = self.make_db([(ACCOUNT, ROOM, 1451606400, 0, "虚构：选中")])
        attempts = [
            ("' OR 1=1 --", ROOM),
            (ACCOUNT, "' OR 1=1 --"),
            (ACCOUNT + "' --", ROOM),
            ("%", ROOM),
            (ACCOUNT, "room-demo%"),
        ]
        for account, room in attempts:
            with self.subTest(account=account, room=room):
                self.assertEqual(list(read_export(path, account, room)), [])

    def test_supports_paths_containing_uri_special_characters(self):
        path = self.make_db(
            [(ACCOUNT, ROOM, 1451606400, 0, "虚构：特殊路径")],
            name="导出 ?#%.sqlite",
        )

        self.assertEqual(
            list(read_export(path, ACCOUNT, ROOM)),
            [{"time": 1451606400, "outgoing": False, "text": "虚构：特殊路径"}],
        )

    def test_is_read_only_and_leaves_export_untouched(self):
        path = self.make_db([(ACCOUNT, ROOM, 1451606400, 0, "虚构：只读检查")])
        before_bytes = path.read_bytes()
        before_entries = sorted(entry.name for entry in self.tmp.iterdir())
        original_file_mode = stat.S_IMODE(path.stat().st_mode)
        original_dir_mode = stat.S_IMODE(self.tmp.stat().st_mode)

        # A successful read with neither file-write nor directory-write permission
        # shows the reader never needs to modify or journal the supplied export.
        os.chmod(str(path), 0o444)
        self.addCleanup(os.chmod, str(path), original_file_mode)
        os.chmod(str(self.tmp), 0o555)
        self.addCleanup(os.chmod, str(self.tmp), original_dir_mode)
        before_stat = path.stat()

        messages = list(read_export(path, ACCOUNT, ROOM))

        self.assertEqual(
            messages,
            [{"time": 1451606400, "outgoing": False, "text": "虚构：只读检查"}],
        )
        after_stat = path.stat()
        self.assertEqual(before_bytes, path.read_bytes())
        self.assertEqual(before_stat.st_size, after_stat.st_size)
        self.assertEqual(before_stat.st_mtime_ns, after_stat.st_mtime_ns)
        self.assertEqual(
            before_entries, sorted(entry.name for entry in self.tmp.iterdir())
        )

    def test_missing_file_raises_file_not_found(self):
        with self.assertRaises(FileNotFoundError):
            list(read_export(self.tmp / "missing.sqlite", ACCOUNT, ROOM))

    def test_directory_path_is_rejected(self):
        with self.assertRaises(ExportError):
            list(read_export(self.tmp, ACCOUNT, ROOM))

    def test_non_sqlite_file_is_rejected(self):
        path = self.tmp / "plain-text.sqlite"
        path.write_bytes(b"fictional plain text, not a SQLite database")
        with self.assertRaises(ExportError):
            list(read_export(path, ACCOUNT, ROOM))

    def test_rejects_wrong_schema(self):
        cases = [
            ("messages table missing", "CREATE TABLE other (id INTEGER)"),
            (
                "body column missing",
                "CREATE TABLE messages ("
                "account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER)",
            ),
            (
                "extra column",
                "CREATE TABLE messages ("
                "account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, "
                "body TEXT, extra TEXT)",
            ),
            (
                "account is not TEXT",
                "CREATE TABLE messages ("
                "account INTEGER, room TEXT, timestamp INTEGER, outgoing INTEGER, "
                "body TEXT)",
            ),
            (
                "timestamp is not INTEGER",
                "CREATE TABLE messages ("
                "account TEXT, room TEXT, timestamp TEXT, outgoing INTEGER, body TEXT)",
            ),
            (
                "outgoing is not INTEGER",
                "CREATE TABLE messages ("
                "account TEXT, room TEXT, timestamp INTEGER, outgoing TEXT, body TEXT)",
            ),
            (
                "body is not TEXT",
                "CREATE TABLE messages ("
                "account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, "
                "body INTEGER)",
            ),
        ]
        for index, (label, schema) in enumerate(cases):
            with self.subTest(case=label):
                path = self.make_db(schema=schema, name="schema-%d.sqlite" % index)
                with self.assertRaises(ExportError):
                    list(read_export(path, ACCOUNT, ROOM))

    def test_rejects_view_named_messages(self):
        path = self.tmp / "view.sqlite"
        conn = sqlite3.connect(str(path))
        try:
            conn.execute(
                "CREATE TABLE source_messages ("
                "account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, body TEXT)"
            )
            conn.execute(
                "CREATE VIEW messages AS "
                "SELECT account, room, timestamp, outgoing, body FROM source_messages"
            )
            conn.execute(
                "INSERT INTO source_messages "
                "(account, room, timestamp, outgoing, body) VALUES (?, ?, ?, ?, ?)",
                (ACCOUNT, ROOM, 1451606400, 0, "虚构：视图"),
            )
            conn.commit()
        finally:
            conn.close()

        with self.assertRaises(ExportError):
            list(read_export(path, ACCOUNT, ROOM))

    def test_rejects_invalid_values_in_selected_rows(self):
        cases = [
            ("timestamp is text", (ACCOUNT, ROOM, "not-a-timestamp", 0, "虚构")),
            ("timestamp is real", (ACCOUNT, ROOM, 1451606400.5, 0, "虚构")),
            ("timestamp is null", (ACCOUNT, ROOM, None, 0, "虚构")),
            ("timestamp is negative", (ACCOUNT, ROOM, -1, 0, "虚构")),
            (
                "timestamp is beyond year 9999",
                (ACCOUNT, ROOM, 253402300800, 0, "虚构"),
            ),
            ("outgoing is two", (ACCOUNT, ROOM, 1451606400, 2, "虚构")),
            ("outgoing is negative", (ACCOUNT, ROOM, 1451606400, -1, "虚构")),
            ("outgoing is real", (ACCOUNT, ROOM, 1451606400, 1.5, "虚构")),
            ("body is null", (ACCOUNT, ROOM, 1451606400, 0, None)),
            (
                "body is blob",
                (ACCOUNT, ROOM, 1451606400, 0, sqlite3.Binary(b"\x00\x01")),
            ),
        ]
        for index, (label, row) in enumerate(cases):
            with self.subTest(case=label):
                path = self.make_db([row], name="invalid-%d.sqlite" % index)
                with self.assertRaises(ExportError):
                    list(read_export(path, ACCOUNT, ROOM))

    def test_rejects_body_that_is_not_valid_utf8_text(self):
        path = self.tmp / "invalid-utf8.sqlite"
        conn = sqlite3.connect(str(path))
        try:
            conn.execute(SCHEMA)
            conn.execute(
                "INSERT INTO messages (account, room, timestamp, outgoing, body) "
                "VALUES (?, ?, ?, ?, CAST(X'FF' AS TEXT))",
                (ACCOUNT, ROOM, 1451606400, 0),
            )
            conn.commit()
        finally:
            conn.close()

        with self.assertRaises(ExportError):
            list(read_export(path, ACCOUNT, ROOM))

    def test_accepts_nonnegative_timestamp_bounds(self):
        rows = [
            (ACCOUNT, ROOM, 0, 0, "虚构：下界"),
            (ACCOUNT, ROOM, 253402300799, 1, "虚构：上界"),
        ]
        path = self.make_db(rows)

        self.assertEqual(
            list(read_export(path, ACCOUNT, ROOM)),
            [
                {"time": 0, "outgoing": False, "text": "虚构：下界"},
                {"time": 253402300799, "outgoing": True, "text": "虚构：上界"},
            ],
        )

    def test_rejects_invalid_selectors(self):
        path = self.make_db([(ACCOUNT, ROOM, 1451606400, 0, "虚构")])

        for bad_account in (None, 123, b"acct-demo"):
            with self.subTest(account=repr(bad_account)):
                with self.assertRaises(TypeError):
                    list(read_export(path, bad_account, ROOM))
        for bad_room in (None, 123, b"room-demo"):
            with self.subTest(room=repr(bad_room)):
                with self.assertRaises(TypeError):
                    list(read_export(path, ACCOUNT, bad_room))

        invalid_strings = [
            ("empty account", "", ROOM),
            ("empty room", ACCOUNT, ""),
            ("nul in account", "acct\x00demo", ROOM),
            ("nul in room", ACCOUNT, "room\x00demo"),
            ("unencodable account", "\ud800", ROOM),
        ]
        for label, account, room in invalid_strings:
            with self.subTest(case=label):
                with self.assertRaises(ExportError):
                    list(read_export(path, account, room))


if __name__ == "__main__":
    unittest.main()
