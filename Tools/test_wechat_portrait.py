"""Profiles must stay local, scoped to the speaker, and traceable to source messages."""

import unittest
from unittest import mock
from types import SimpleNamespace

import test_wechat_console as fixture
from test_wechat_reply import message
import wechat_assistant as assistant
import wechat_portrait as portrait


class PortraitTests(unittest.TestCase):
    def test_members_with_same_names_and_own_words_are_isolated(self):
        rows = [
            message(1, "我负责门店运营", "a"),
            message(2, "我负责财务", "b"),
            message(3, "我负责报价", "me"),
            message(4, "希望按月导出", "a"),
            message(5, "", "b", 47),
        ]
        for row in rows:
            row["who"] = "同名"
        p = portrait.build(rows, True)
        self.assertEqual(p["selected"], "a")
        self.assertEqual(p["messages"], 2)
        self.assertIn("门店运营", str(p))
        self.assertNotIn("财务", str(p))
        self.assertNotIn("我负责报价", str(p))
        self.assertIn("财务", str(portrait.build(rows, True, "b")))
        self.assertIn("error", portrait.build(rows, True, "not-here"))

    def test_no_sensitive_or_quoted_content_and_voice_evidence(self):
        rows = [
            message(1, "我负责采购，手机号 13812345678"),
            message(2, "验证码 1234"),
            message(3, "", kind=49, card={"title": "谢谢", "quote": {"text": "我是做销售的"}}),
            message(4, "", kind=34, card={"detail": "最好直接发文字给我"}),
        ]
        p = portrait.build(rows, False)
        self.assertEqual(p["withheld"], 2)
        self.assertEqual(p["voices"], 1)
        self.assertEqual(p["readable"], 2)
        self.assertEqual(p["facts"][0]["label"], "沟通与处理偏好")
        self.assertTrue(p["facts"][0]["sources"][0]["voice"])
        for private in ["13812345678", "1234", "销售"]:
            self.assertNotIn(private, str(p))

    def test_all_days_and_changes(self):
        rows = [message(1, "我负责打印报表"), message(2, "请发语音")]
        rows.extend(message(i, "收到") for i in range(3, 5200))
        rows.extend(
            [
                message(3600 * 24 * 35, "不用之前的了，改成导出 Excel"),
                message(3600 * 24 * 36, "以后不要发语音"),
            ]
        )
        p = portrait.build(rows, False)
        self.assertEqual(p["days"], 3)
        self.assertEqual(p["scanned"], len(rows))
        self.assertEqual(p["messages"], sum(p["formats"].values()))
        self.assertEqual(p["messages"], sum(p["hours"].values()))
        self.assertEqual(p["topics"][0]["count"], 2)
        self.assertIn("我负责打印报表", str(p["facts"]))
        self.assertEqual(p["facts"][1]["sources"][0]["text"], "以后不要发语音")
        self.assertIn("方案调整", p["summary"])

    def test_no_text_does_not_invent_traits(self):
        self.assertIn("error", portrait.build([message(1, "我负责开发", "me")], False))
        profile = portrait.build([message(2, "[表情]", kind=47)], False)
        self.assertEqual(profile["facts"], [])
        self.assertEqual(profile["topics"], [])
        self.assertIn("不足", profile["tips"][0])

    def test_api_and_skill_are_read_only(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        model = env.model
        model.overview()
        request = dict(session=fixture.ROOM, replyScope=model.reply_scope)
        with mock.patch.object(model.bridge, "submit") as submit:
            result = model.handle("portrait", request)
            cli = assistant.execute(
                SimpleNamespace(command="portrait", session=fixture.ROOM, member=fixture.PEER), model
            )
            self.assertEqual(result, cli)
            self.assertEqual(result["scanned"], 3)
            self.assertEqual(result["messages"], 2)
            self.assertIn("error", model.handle("portrait", dict(request, replyScope="stale")))
            submit.assert_not_called()
        with fixture.console.connect(model.data) as db:
            for table in ("read_marks", "clients", "tasks", "drafts"):
                self.assertEqual(db.execute("SELECT count(*) FROM " + table).fetchone()[0], 0)
