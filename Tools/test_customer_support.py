import json
import socket
import tempfile
import unittest
from pathlib import Path
import customer_support as service


class SupportTests(unittest.TestCase):
    def setUp(self):
        self.db = service.database(":memory:")
        self.addCleanup(self.db.close)
        self.cfg = {**service.DEFAULT, "session": "12345@chatroom"}
        self.now = 1800000000
        self.events = []

    def model(self, ctx):
        self.events.append(ctx)
        return dict(kind="需求变更", ref=1, summary="导出", reply="记录了"+ctx["message"][:600])

    def call(self, n, text, **changes):
        event = dict(account="owner", session=self.cfg["session"], sender="client",
                     message=text, id=str(n), time=self.now, outgoing=False)
        event.update(changes)
        return service.process(self.db, self.cfg, event, self.model, self.now)

    def test_recent_history(self):
        messages = [str(i) + "x" * 1250 for i in range(27)]
        for i, body in enumerate(messages):
            self.now += 125
            self.call(i, body)
        self.call(19, "另一账号", account="second")
        self.cfg["session"] = "other@chatroom"
        self.call(20, "另一会话")
        self.cfg["session"] = "12345@chatroom"
        self.call(31, "继续")
        ctx = self.events[-1]
        self.assertEqual([r["body"] for r in ctx["history"]], [s[:1200] for s in messages[-24:]])
        self.assertEqual(len(ctx["history"][-1]["proposed"]), 500)
        self.assertEqual(len(ctx["items"]), 24)

    def test_context_and_reference_isolation(self):
        self.call(1, "按月")
        self.call(2, "按周")
        self.assertEqual(self.events[-1]["history"][0]["body"], "按月")
        self.assertEqual(self.events[-1]["items"][0]["n"], 1)
        self.call(3, "按天", sender="other")
        self.assertFalse(self.events[-1]["items"])
        self.assertEqual([r[0] for r in self.db.execute("select ref from turns order by n")], [0, 1, 0])
        self.call(4, "按年", account="another")
        self.assertFalse(self.events[-1]["history"])

    def test_direct_and_outgoing(self):
        self.cfg["session"] = "client"
        self.assertFalse(self.call(1, "好的", outgoing=True, sender="owner"))
        self.assertFalse(self.call(2, "别人的消息", sender="other"))
        self.assertTrue(self.call(3, "咨询"))
        self.assertEqual(self.events[-1]["history"][0]["speaker"], "客服")
        self.assertIsNone(self.events[-1]["log_evidence"])

    def test_dedup_limit(self):
        self.cfg["daily_limit"] = 1
        self.assertTrue(self.call(1, "测试"))
        self.assertFalse(self.call(1, "重发"))
        self.assertFalse(self.call(2, "测试"))
        self.assertFalse(self.call(3, "新的"))
        self.assertEqual(len(self.events), 2)

    def test_filter(self):
        self.assertFalse(self.call(1, "不处理", session="another"))
        self.assertFalse(self.call(2, "[AI] hi"))
        self.assertFalse(self.call(3, "历史", time=self.now-500))
        self.assertEqual(self.events, [])

    def test_fallback_and_exact(self):
        self.cfg["rules"] = [dict(exact="时间", answer="九点")]
        self.assertEqual(self.call(1, "时间"), "九点")
        self.assertFalse(self.events)
        self.model = lambda ctx: None
        self.assertEqual(self.call(2, "故障"), service.HANDOFF)

    def test_auth(self):
        a, b = socket.socketpair()
        with a, b:
            b.sendall(b"wrong\n{}\n")
            service.serve(a, "a"*32, "b"*32, self.db, self.cfg)
            self.assertEqual(b.recv(33), b"a"*32+b"\n")
        self.assertEqual(self.db.execute("select count(*) from turns").fetchone()[0], 0)

    def test_invalid_targets(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"config.json"
            for target in ("", "*", "one,two", "filehelper"):
                path.write_text(json.dumps({"session": target}))
                with self.assertRaises(ValueError):
                    service.config(path)


if __name__ == "__main__":
    unittest.main()
