"""Draft-only tests with synthetic conversations and no real model calls."""
import unittest
from unittest import mock

import test_wechat_console as fixture
import wechat_reply as reply


def message(n, text, sender="peer", kind=1, **extra):
    return dict(ref="message_0.db#" + str(n), time=n, sender=sender, mine=sender == "me",
                text=text, kind=kind, who=sender, **extra)


class DraftTests(unittest.TestCase):
    def draft(self, rows, session="peer", ref="", cfg=None):
        model = mock.Mock()
        model.messages.return_value = {"rows": rows}
        result = reply.suggest(model, session, ref, cfg or {})
        model.submit_chat.assert_not_called()
        return result

    def test_read_only_and_scoped_to_current_account(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.overview()
        req = dict(session=fixture.ROOM, replyScope=env.model.reply_scope)
        with mock.patch.object(env.model.bridge, "submit") as submit:
            result = env.model.handle("suggest", req)
            self.assertIn("打印", result["reply"])
            self.assertNotIn("报表", str(result))
            req["replyScope"] = "changed"
            self.assertIn("error", env.model.handle("suggest", req))
            submit.assert_not_called()
        snapshot = env.model.overview()
        self.assertFalse(snapshot["drafts"] or snapshot["tasks"])

    def test_target_isolates_group_and_ignores_future_messages(self):
        rows = [message(1, "其他客户私密内容", "a"), message(2, "希望增加导出功能", "b"),
                message(3, "后续报价", "c")]
        result = self.draft(rows, fixture.ROOM, rows[1]["ref"])
        self.assertIn("导出", result["reply"])
        self.assertEqual([c["text"] for c in result["context"]], ["希望增加导出功能"])
        self.assertEqual(result["who"], "b")

    def test_no_reply_after_own_message_or_when_source_missing(self):
        for rows in ([], [message(1, "再联系", "me")], [message(1, "未知", "")]):
            self.assertIn("error", self.draft(rows))
        model = mock.Mock()
        model.messages.return_value = {"rows": [message(90, "新的无关内容")]}
        model.evidence_messages.return_value = [message(1, "希望增加打印")]
        old = reply.suggest(model, "peer", "message_0.db#1", {})
        self.assertIn("打印", old["reply"])
        self.assertNotIn("无关", str(old))

    def test_voice_and_followup(self):
        rows = [message(1, "iPhone 15，点击图片时"),
                message(2, "语音", kind=34, card={"detail": "页面闪退了"})]
        draft = self.draft(rows)
        self.assertIn("语音", draft["note"])
        self.assertEqual(draft["kind"], "故障")
        self.assertNotIn("设备", draft["reply"])
        rows.extend([message(3, "我看一下", "me"), message(4, "进度怎么样了？")])
        result = self.draft(rows)
        self.assertIn("页面闪退", result["reply"])
        self.assertIn("进度", result["reply"])
        self.assertEqual(result["context"][-2]["speaker"], "我")

    def test_privacy_faq_and_missing_voice(self):
        draft = self.draft([message(1, "验证码 123456")])
        self.assertNotIn("123456", str(draft))
        self.assertFalse(draft["context"])
        voice = self.draft([message(1, "不可读", kind=34)])
        self.assertFalse(voice["context"])
        self.assertIn("转写", voice["note"])
        faq = self.draft([message(1, "在哪里下载")], cfg=dict(question="在哪里下载", answer="请打开官网"))
        self.assertEqual(faq["reply"], "请打开官网")
        self.assertNotIn("请打开官网", str(faq["context"]))
