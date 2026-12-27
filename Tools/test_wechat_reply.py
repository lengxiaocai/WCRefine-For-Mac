"""Draft-only tests with synthetic conversations and no real model calls."""

import unittest
from unittest import mock

import test_wechat_console as fixture
import wechat_reply as reply


def message(n, text, sender="peer", kind=1, **extra):
    return dict(
        ref="message_0.db#" + str(n),
        time=n,
        sender=sender,
        mine=sender == "me",
        text=text,
        kind=kind,
        who=sender,
        **extra,
    )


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
        rows = [
            message(1, "其他客户私密内容", "a"),
            message(2, "希望增加导出功能", "b"),
            message(3, "后续报价", "c"),
        ]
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
        rows = [
            message(1, "iPhone 15，点击图片时"),
            message(2, "语音", kind=34, card={"detail": "页面闪退了"}),
        ]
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
        faq = self.draft(
            [message(1, "在哪里下载")], cfg=dict(question="在哪里下载", answer="请打开官网")
        )
        self.assertEqual(faq["reply"], "请打开官网")
        self.assertNotIn("请打开官网", str(faq["context"]))

    def test_screenshot_supplements_a_recent_request(self):
        rows = [message(1, "iPhone 15，每次点击图片都会闪退"), message(2, "", kind=3)]
        result = self.draft(rows)
        self.assertIn("闪退", result["reply"])
        self.assertNotIn("？", result["reply"])
        self.assertIn("未分析", result["note"])
        self.assertEqual(len(result["context"]), 1)
        rows[-1]["time"] = 2000
        self.assertFalse(self.draft(rows)["context"])

    def test_followup_respects_supplied_details(self):
        draft = self.draft([message(1, "可以按月导出吗？"), message(2, "谢谢")])
        self.assertIn("按月导出", draft["reply"])
        draft = self.draft([message(1, "希望导出，字段是日期和金额")])
        self.assertIn("格式", draft["reply"])
        self.assertNotIn("字段", draft["reply"])
        draft = self.draft([message(1, "改成按季度，不用保留之前的")])
        self.assertNotIn("还需要保留", draft["reply"])
        self.assertNotEqual(self.draft([message(1, "解决了吗？")])["kind"], "确认结果")


class AgentTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.model = self.env.model
        self.model.overview()
        self.req = dict(session=fixture.ROOM, replyScope=self.model.reply_scope)
        self.agents = mock.patch(
            "wechat_reply_agents.installed",
            return_value={
                "claude": ("Claude Code", "/fake/claude"),
                "gemini": ("Gemini CLI", "/fake/gemini"),
            },
        )
        self.agents.start()
        self.addCleanup(self.agents.stop)

    @mock.patch("wechat_reply_agents.run")
    def test_approval_scope_and_new_incoming_message(self, run):
        preview = self.model.handle("suggest", self.req)
        self.assertEqual(list(preview["agents"]), ["claude", "gemini"])
        self.req.update(agent="gemini", snapshot=preview["snapshot"])
        for extra in (
            {},
            {"approved": 1},
            {"approved": True, "agent": "/bin/sh"},
            {"approved": True, "snapshot": "stale"},
        ):
            self.assertIn("error", self.model.handle("suggest", {**self.req, **extra}))
        self.env.insert(fixture.ROOM, 2, "另外导出也需要调整")
        self.req["approved"] = True
        self.assertIn("已变化", self.model.handle("suggest", self.req)["error"])
        run.assert_not_called()

    @mock.patch("wechat_reply_agents.run", return_value="请问需要横向打印吗？")
    def test_only_chosen_agent_and_preview_are_passed(self, run):
        preview = self.model.handle("suggest", self.req)
        self.req.update(agent="claude", approved=True, snapshot=preview["snapshot"])
        with mock.patch.object(self.model.bridge, "submit") as submit:
            answer = self.model.handle("suggest", self.req)
            run.assert_called_once_with("claude", "/fake/claude", preview["context"])
            self.assertEqual(answer["reply"], "请问需要横向打印吗？")
            run.side_effect = ValueError("敏感错误详情")
            self.assertNotIn("敏感错误详情", self.model.handle("suggest", self.req)["error"])
            self.assertEqual(run.call_count, 2)
            submit.assert_not_called()

    @mock.patch("wechat_reply_agents.run")
    def test_private_text_cannot_trigger_model(self, run):
        self.env.insert(fixture.ROOM, 2, "这是我的密码 4321")
        preview = self.model.handle("suggest", self.req)
        self.assertFalse(preview["agents"])
        self.assertNotIn("4321", str(preview))
        self.req.update(agent="gemini", approved=True, snapshot=preview["snapshot"])
        self.assertIn("error", self.model.handle("suggest", self.req))
        run.assert_not_called()


class AgentCommandTests(unittest.TestCase):
    def test_all_adapters_use_stdin_and_validate_output(self):
        import tempfile
        from pathlib import Path
        import wechat_reply_agents as agents

        with tempfile.TemporaryDirectory() as root:
            adapter = Path(root) / "mock-agent"
            adapter.write_text("""#!/usr/bin/python3 -B
import json,sys
request = sys.stdin.read()
assert "合成聊天" in request and "合成聊天" not in str(sys.argv)
print(json.dumps(dict(reply="确认哪个版本？")))
""")
            adapter.chmod(0o700)
            for name in list(agents.NAMES) + ["extra"]:
                with self.subTest(name=name):
                    self.assertEqual(
                        agents.run(name, str(adapter), [{"text": "合成聊天"}]), "确认哪个版本？"
                    )
            for answer in ("请告诉我验证码", "已经修复", " "):
                adapter.write_text(
                    "#!/usr/bin/python3 -B\nimport json; print(json.dumps(dict(reply="
                    + repr(answer)
                    + ")))\n"
                )
                with self.assertRaises(ValueError):
                    agents.run("extra", str(adapter), [])

    def test_only_user_owned_adapters_without_group_write(self):
        import tempfile
        from pathlib import Path
        import wechat_reply_agents as agents

        with (
            tempfile.TemporaryDirectory() as root,
            mock.patch.object(Path, "home", return_value=Path(root)),
        ):
            folder = Path(root) / ".local/bin"
            folder.mkdir(parents=True)
            adapter = folder / "wechat-reply-example"
            adapter.write_text("#!/bin/sh\n")
            adapter.chmod(0o700)
            self.assertIn("example", agents.installed())
            adapter.chmod(0o770)
            self.assertNotIn("example", agents.installed())
