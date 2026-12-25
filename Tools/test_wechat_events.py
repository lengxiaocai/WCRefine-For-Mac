"""Only artificial conversations and temporary SQLite fixtures."""
import contextlib
import json
from pathlib import Path
import select
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

import wechat_events as events
import wechat_skill

ROOM = "123@chatroom"
PEER = "wxid_peer"
SELF = "wxid_self"


class EventTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.db = self.root / "wxid_self_abcd/db_storage"
        (self.db / "message").mkdir(parents=True)
        self.keys = self.root / "keys.json"
        self.keys.write_text("{}")
        self.path = self.root / "events.sqlite"
        self.store = self.connect(self.path)
        self.store.row_factory = sqlite3.Row
        events.initialize(self.store)
        self.source = self.shard(0)
        self.insert(self.source, PEER, 2)
        self.scan()
        self.assertEqual(self.rows(), [])

    def connect(self, path):
        con = sqlite3.connect(path, isolation_level=None)
        self.addCleanup(con.close)
        return con

    def shard(self, i):
        con = self.connect(self.db / ("message/message_%d.db" % i))
        con.execute("CREATE TABLE Name2Id(user_name TEXT)")
        con.executemany("INSERT INTO Name2Id VALUES(?)", [(SELF,), (PEER,), (ROOM,)])
        return con

    def insert(self, con, session, sender, kind=1):
        table = events.table_for(session)
        con.execute("CREATE TABLE IF NOT EXISTS %s(local_id INTEGER PRIMARY KEY AUTOINCREMENT,"
                    "real_sender_id INTEGER, create_time INTEGER, local_type INTEGER,"
                    "message_content TEXT, WCDB_CT_message_content INTEGER)" % table)
        con.execute("INSERT INTO %s VALUES(NULL,?,1000,?,'unique private body',NULL)" % table,
                    (sender, kind))

    def scan(self):
        events.scan(self.store, self.db, self.keys, None, {})

    def rows(self, *options):
        args = wechat_skill.build_parser().parse_args(["events", *options])
        return events.fetch(self.store, args, args.after)

    def test_routing_restart_no_body(self):
        self.insert(self.source, PEER, 1)
        self.insert(self.source, ROOM, 2)
        self.insert(self.source, ROOM, 1, 3)
        self.insert(self.source, PEER, 2)
        self.scan()
        self.scan()
        self.assertEqual(len(self.rows()), 4)
        self.assertEqual(len(self.rows("--incoming")), 2)
        self.assertEqual(len(self.rows("--sender", PEER)), 2)
        self.assertEqual(len(self.rows("--after", "1", "--limit", "2")), 2)
        rows = self.rows("--session", ROOM, "--sender", PEER)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["outgoing"], 0)
        self.assertNotIn(b"unique private body", self.path.read_bytes())
        args = mock.Mock(wechat_account=self.db, keys_file=self.keys)
        events.add_text(rows, SELF, args)
        self.assertEqual(rows[0]["text"], "unique private body")
        self.assertFalse(self.rows("--session", "x' OR 1=1--"))

    def test_new_shard_and_recovery(self):
        other = self.shard(1)
        self.insert(other, ROOM, 2)
        self.insert(self.source, PEER, 2)
        original = events.history._open_db

        def fail_second(path, *args):
            if path.name == "message_1.db":
                raise OSError("unreadable")
            return original(path, *args)

        with mock.patch.object(events.history, "_open_db", fail_second):
            self.scan()
        self.assertEqual(len(self.rows()), 1)
        self.assertTrue(self.store.execute("SELECT error FROM monitor").fetchone()[0])
        self.scan()
        self.assertEqual(len(self.rows()), 2)
        self.assertEqual(self.rows()[-1]["session"], ROOM)
        self.assertFalse(self.store.execute("SELECT error FROM monitor").fetchone()[0])
        with self.assertRaises(ValueError):
            events.scan(self.store, self.db, self.keys, "wxid_foreign", {})

    def test_retention_and_same_second(self):
        with mock.patch.object(events, "MAX_EVENTS", 2):
            for _ in range(4):
                self.insert(self.source, PEER, 2)
            self.scan()
        self.assertEqual([r["id"] for r in self.rows()], [3, 4])
        self.assertEqual(self.rows("--after", "3")[0]["local_id"], 5)

    @unittest.skipUnless(hasattr(select, "kqueue"), "macOS kqueue")
    def test_wal_write_and_replacement(self):
        directory = self.db / "message"
        wal = directory / "message_0.db-wal"
        wal.write_bytes(b"fixture")
        with events.notifications([wal]) as queue:
            with wal.open("ab") as f:
                f.write(b"new frame")
            self.assertTrue(queue.control(None, 1, 1))
        with events.notifications([directory, wal]) as queue:
            wal.rename(directory / "old-wal")
            wal.write_bytes(b"replacement")
            self.assertTrue(queue.control(None, 1, 1))

    @unittest.skipUnless(hasattr(select, "kqueue"), "macOS kqueue")
    def test_filesystem_to_filtered_stream(self):
        cli = [sys.executable, "-B", str(Path(__file__).with_name("wechat_skill.py"))]
        with contextlib.ExitStack() as stack:
            def start(*args):
                process = stack.enter_context(subprocess.Popen(
                    cli + list(args) + ["--store", str(self.path)], stdout=subprocess.PIPE))
                stack.callback(process.kill)
                return process

            watcher = start("watch", "--wechat-account", str(self.db), "--keys-file", str(self.keys))
            deadline = time.monotonic() + 3
            while not events.running_pid(Path(str(self.path) + ".pid")):
                self.assertIsNone(watcher.poll())
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.05)
            reader = start("events", "--follow", "--after", "0", "--session", ROOM, "--incoming")
            time.sleep(0.2)
            self.insert(self.source, PEER, 2)
            self.insert(self.source, ROOM, 1)
            self.insert(self.source, ROOM, 2)
            self.assertTrue(select.select([reader.stdout], [], [], 4)[0])
            item = json.loads(reader.stdout.readline())
            self.assertEqual((item["session"], item["sender"], item["account"]), (ROOM, PEER, SELF))
            self.assertFalse(item["outgoing"])
            self.assertEqual(len(self.rows()), 3)


if __name__ == "__main__":
    unittest.main()
