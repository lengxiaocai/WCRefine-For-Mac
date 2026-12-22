import json
import tempfile
import unittest
import sqlite3
import subprocess
import sys
from pathlib import Path
import datetime
from query_group import history, cached_paths, date_filter


class QueryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.snapshot = Path(directory.name) / "old.json"
        self.csv = self.snapshot.with_suffix(".csv")
        self.snapshot.write_text(json.dumps(dict(room="1@chatroom", messages=[
            dict(time=3, outgoing=True, text="测试")] * 2)))
        self.csv.write_text("room,time,outgoing,text\n2@chatroom,1,0,其他群\n"
                            "1@chatroom,3,1,测试\n1@chatroom,2,0,更早\n")

    def test_cached_paths(self):
        directory = self.snapshot.parent
        one = directory / "10.json"
        one.write_bytes(self.snapshot.read_bytes())
        (directory / "11.json").write_text('{"room":"2@chatroom","messages":[]}')
        (directory / "12.json").symlink_to(one)
        self.assertEqual(cached_paths(directory, "1@chatroom"), [one])

    def test_date_range(self):
        day = datetime.date(2026, 12, 21)
        rows = [dict(time=datetime.datetime(2026, 12, d, 23, 59).timestamp())
                for d in (20, 21, 22)]
        self.assertEqual(date_filter(rows, day, day), rows[1:2])
        with self.assertRaises(ValueError):
            date_filter(rows, day, datetime.date(2026, 12, 20))

    def test_export_cli(self):
        path = self.snapshot.parent / "history.sqlite"
        db = sqlite3.connect(path)
        with db:
            db.execute("CREATE TABLE messages(account TEXT, room TEXT, timestamp INTEGER, outgoing INTEGER, body TEXT)")
            db.executemany("INSERT INTO messages VALUES(?,?,?,?,?)", [
                ("a", "1@chatroom", 1609502400, 0, "历史文字"),
                ("b", "1@chatroom", 1609502400, 0, "历史其他账号"),
                ("a", "2@chatroom", 1609502400, 1, "历史其他群"),
                ("a", "1@chatroom", 1709502400, 0, "历史超期"),
                ("a", "1@chatroom", 1609502400, 1, "无关")])
        db.close()
        result = subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("query_group.py")),
                                 "1@chatroom", "--sqlite-export", str(path), "--account", "a",
                                 "--until", "2022-01-01", "--keyword", "历史"],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("匹配 1 条", result.stdout)
        self.assertIn("历史文字", result.stdout)

    def test_merge(self):
        rows = history([self.snapshot, self.csv], "1@chatroom", "")
        self.assertEqual([r["text"] for r in rows], ["更早", "测试", "测试"])

    def test_room(self):
        with self.assertRaises(ValueError):
            history([self.snapshot], "2@chatroom", "")

    def test_filter(self):
        self.assertEqual(len(history([self.csv], "1@chatroom", "早")), 1)

    def test_invalid_direction(self):
        self.csv.write_text("room,time,outgoing,text\n1@chatroom,2,9,test\n")
        with self.assertRaises(ValueError):
            history([self.csv], "1@chatroom", "")

if __name__ == "__main__":
    unittest.main()
