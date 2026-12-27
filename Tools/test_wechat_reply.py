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
        if ref:
            i = next(i for i, row in enumerate(rows) if row["ref"] == ref)
            rows = rows[: i + 1]
            model.evidence_messages.return_value = [rows[-1]]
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
            self.assertNotIn("报表", result["reply"])
            self.assertEqual([c["speaker"] for c in result["context"]], ["对方", "我", "对方"])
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
        model.messages.return_value = {"rows": [message(1, "希望增加打印")]}
        model.evidence_messages.return_value = [message(1, "希望增加打印")]
        old = reply.suggest(model, "peer", "message_0.db#1", {})
        self.assertIn("打印", old["reply"])
        self.assertNotIn("无关", str(old))
        self.assertEqual(model.messages.call_args.kwargs["through"]["ref"], "message_0.db#1")

    def test_historical_dialogue_pages_before_anchor_even_at_same_second(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.overview()
        for i in range(180):
            env.insert(fixture.ROOM, 2, "后面说的内容")
        result = env.model.handle(
            "suggest", dict(session=fixture.ROOM, ref="message_0.db#3", replyScope=env.model.reply_scope)
        )
        self.assertEqual(len(result["context"]), 3)
        self.assertIn("打印", result["context"][-1]["text"])
        self.assertNotIn("后面说的内容", str(result))

    def test_private_quote_and_third_party_boundary(self):
        quoted = message(5, "", "b", 49, card={"title": "就按这个", "quote": {"text": "按周导出"}})
        self.assertEqual(self.draft([quoted])["context"][0]["quote"], "按周导出")
        rows = [
            message(1, "别人的话", "a"),
            message(2, "回复别人", "me"),
            message(3, "想打印", "b"),
            message(4, "需要什么纸张？", "me"),
            quoted,
        ]
        result = self.draft(rows, fixture.ROOM)
        self.assertEqual(
            [e["text"] for e in result["context"]], ["想打印", "需要什么纸张？", "就按这个"]
        )
        self.assertNotIn("按周导出", str(result))

    def test_all_messages_from_first_day_and_old_exchanges_in_groups(self):
        model = mock.Mock()
        rows = [
            message(1, "很早的记录" + "字" * 900),
            message(2, "我的第一轮回复", "me"),
            message(3, "别人的话", "other"),
            message(4, "回复别的成员", "me"),
        ]
        rows.extend(message(i + 90 * 86400, str(i)) for i in range(200))
        model.messages.return_value = {"rows": rows}
        result = reply.suggest(model, fixture.ROOM, "", {})
        self.assertEqual(len(result["context"]), 202)
        self.assertEqual(result["context"][0]["text"], rows[0]["text"])
        self.assertNotIn("别的成员", str(result))
        self.assertIsNone(model.messages.call_args.args[3])

    def test_full_history_includes_early_rows_and_transcribed_voice_only(self):
        env = fixture.ConsoleTests()
        self.addCleanup(env.doCleanups)
        env.setUp()
        env.model.overview()
        table = fixture.events.table_for(fixture.ROOM)
        env.con.execute(f"UPDATE {table} SET create_time=1")
        env.con.execute(f"INSERT INTO {table} VALUES(NULL,2,2,34,'',NULL)")
        with fixture.console.connect(env.model.data, True) as db:
            db.execute(
                "INSERT INTO voice_notes(session,ref,stamp,sender,transcript) VALUES(?,?,?,?,?)",
                (fixture.ROOM, "message_0.db#4", 2, fixture.PEER, "很早的语音转写"),
            )
        env.con.executemany(
            f"INSERT INTO {table} VALUES(NULL,2,unixepoch(),1,?,NULL)",
            [(f"测试记录{i}",) for i in range(5030)],
        )
        result = env.model.handle(
            "suggest", dict(session=fixture.ROOM, replyScope=env.model.reply_scope, depth=12)
        )
        self.assertEqual(len(result["context"]), 5034)
        self.assertIn("按月导出", result["context"][0]["text"])
        self.assertEqual(result["context"][3]["text"], "很早的语音转写")
        self.assertEqual(result["context"][-1]["text"], "测试记录5029")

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
        self.assertNotIn("闪退", self.draft(rows)["reply"])

    def test_sticker_after_my_question_keeps_dialogue_without_assuming_consent(self):
        rows = [
            message(1, "想打印发票"),
            message(2, "A4 横向打印可以吗？", "me"),
            message(3, "[表情]", kind=47, card={"title": "", "url": "private-file"}),
        ]
        draft = self.draft(rows)
        self.assertIn("方案", draft["reply"])
        self.assertNotIn("就按", draft["reply"])
        self.assertNotIn("private-file", str(draft))
        self.assertEqual([m["speaker"] for m in draft["context"]], ["对方", "我", "对方"])
        self.assertIn("表情", draft["context"][-1]["text"])
        self.assertIn("打印", draft["context"][-2]["text"])

    def test_sticker_and_empty_message_reuse_request_or_offer_a_manual_response(self):
        for tail in [
            message(4, "[表情]", kind=47),
            message(4, "附件", kind=49, card={"label": "表情"}),
            message(4, "[内容暂不可读]"),
            message(4, " "),
        ]:
            result = self.draft([message(3, "希望支持打印发票"), tail])
            self.assertIn("打印", result["reply"])
            self.assertEqual(len(result["context"]), 2)
            self.assertTrue(self.draft([tail])["reply"])
        private = self.draft([message(3, "验证码123456"), message(4, "[表情]", kind=47)])
        self.assertFalse(private["context"])
        self.assertNotIn("123456", str(private))

    def test_followup_respects_supplied_details(self):
        draft = self.draft([message(1, "可以按月导出吗？"), message(2, "谢谢")])
        self.assertIn("按月导出", draft["reply"])
        draft = self.draft([message(1, "希望导出，字段是日期和金额")])
        self.assertIn("格式", draft["reply"])
        self.assertNotIn("字段", draft["reply"])
        draft = self.draft([message(1, "改成按季度，不用保留之前的")])
        self.assertNotIn("还需要保留", draft["reply"])
        self.assertNotEqual(self.draft([message(1, "解决了吗？")])["kind"], "确认结果")

    def test_same_short_answer_depends_on_my_proposal(self):
        for session in ("peer", fixture.ROOM):
            for plan in ("A4 横向打印", "按月导出 Excel"):
                draft = self.draft(
                    [
                        message(1, "上次那个方案怎么定？"),
                        message(2, f"我们{plan}，你看可以吗？", "me"),
                        message(3, "可以"),
                    ],
                    session,
                )
                self.assertIn(plan, draft["reply"])
                self.assertNotIn("你看", draft["reply"])
                self.assertNotIn("随时联系", draft["reply"])

    def test_followup_collects_fields_and_format_without_repeating_questions(self):
        rows = [
            message(1, "希望按月导出报表"),
            message(2, "具体要哪些字段？", "me"),
            message(3, "日期和金额"),
            message(4, "想要什么格式？", "me"),
            message(5, "Excel"),
        ]
        for session in ("peer", fixture.ROOM):
            draft = self.draft(rows, session)
            for detail in ("按月", "日期和金额", "Excel"):
                self.assertIn(detail, draft["reply"])
            self.assertNotIn("？", draft["reply"])
            other = self.draft(rows + [message(6, "另外，希望增加打印功能")], session)
            self.assertIn("打印", other["reply"])
            self.assertNotIn("金额", other["reply"])

    def test_uses_answer_to_environment_question_and_previous_symptoms(self):
        rows = [
            message(1, "每次点击图片就闪退"),
            message(2, "是什么设备？", "me"),
            message(3, "语音", kind=34, card={"detail": "iPhone 15"}),
        ]
        result = self.draft(rows)
        self.assertIn("iPhone 15", result["reply"])
        self.assertIn("点击图片", result["reply"])
        self.assertNotIn("？", result["reply"])

    def test_options_change_quote_and_sensitive_previous_question(self):
        draft = self.draft([message(1, "导出用 Excel 还是 PDF？", "me"), message(2, "第二个")])
        self.assertIn("PDF", draft["reply"])
        self.assertNotIn("Excel", draft["reply"])
        draft = self.draft(
            [message(1, "希望按月导出"), message(2, "我先评估一下", "me"), message(3, "改成按周")]
        )
        self.assertIn("按月", draft["reply"])
        self.assertIn("按周", draft["reply"])
        quote = message(3, "", kind=49, card={"title": "就按这个", "quote": {"text": "A4 横向打印"}})
        draft = self.draft([message(1, "希望导出"), message(2, "按月可以吗？", "me"), quote])
        self.assertIn("A4", draft["reply"])
        self.assertNotIn("按月", draft["reply"])
        draft = self.draft([message(1, "密码是123456，对吗？", "me"), message(2, "可以")])
        self.assertNotIn("123456", str(draft))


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
