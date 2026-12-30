"""Conversation digest, tested only against synthetic local conversations."""
import datetime as dt
import unittest

import test_wechat_console as fixture


class DigestTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.table = fixture.events.table_for(fixture.ROOM)
        self.env.model.overview()
        self.request = dict(session=fixture.ROOM, replyScope=self.env.model.reply_scope,
                            days=1, end=dt.date.today().isoformat())

    def test_calendar_boundaries_and_account(self):
        # Midnight boundaries (including a DST change where applicable).
        date = dt.datetime(2024, 3, 10)
        start = int(date.timestamp())
        stop = int((date + dt.timedelta(days=1)).timestamp())
        self.env.con.executemany("INSERT INTO %s VALUES(NULL,2,?,1,?,NULL)" % self.table,
                                 [(start - 1, "昨天"), (start, "零点"), (stop - 1, "最后一秒"), (stop, "次日")])
        handle = self.env.model.handle
        request = dict(self.request, end="2024-03-10")
        self.assertEqual([r["text"] for r in handle("digest", request)["rows"]], ["零点", "最后一秒"])
        result = handle("digest", dict(request, days=7))
        self.assertEqual(result["start"], "2024-03-04")
        self.assertEqual(len(result["rows"]), 3)
        self.assertIn("error", handle("digest", dict(request, replyScope="other")))
        self.assertIn("error", handle("image", dict(request, replyScope="other", ref="message_0.db#1")))
        for invalid in (dict(days=2), dict(days=True), dict(end="2024-02-30"), dict(end="9999-12-31")):
            with self.assertRaises(ValueError):
                handle("digest", dict(request, **invalid))
        self.env.model.deleted.add(fixture.ROOM)
        with self.assertRaises(ValueError):
            handle("digest", request)

    def test_reports_truncation_and_stable_order(self):
        self.env.con.executemany("INSERT INTO %s VALUES(NULL,2,unixepoch(),1,?,NULL)" % self.table,
                                 [(str(i),) for i in range(5001)])
        result = self.env.model.handle("digest", self.request)
        self.assertTrue(result["more"])
        self.assertEqual([r["text"] for r in result["rows"]], [str(i) for i in range(1, 5001)])
