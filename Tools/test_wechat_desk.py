"""Local fixtures only. No real conversations, providers, native send or project writes."""

import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest import mock

import test_wechat_console as fixture
import test_wechat_web as web
import wechat_assistant as assistant
import wechat_console as console
import wechat_desk as desk
import wechat_jobs as jobs
import wechat_skill as skill

A, B = fixture.ROOM, fixture.PEER


class DeskTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.model = self.env.model
        self.now = int(time.time())
        self.model.submit_chat = mock.Mock(return_value={"submitted": True})

    def watch(self, session=A, **kw):
        self.model.handle("client", dict(session=session, project="产品", watching=True, **kw))

    def add(self, text, session=A, sender=2, kind=1, offset=1):
        self.env.con.execute(
            "INSERT INTO %s(real_sender_id,create_time,local_type,message_content) VALUES(?,?,?,?)"
            % fixture.events.table_for(session),
            (sender, self.now + offset, kind, text),
        )
        self.env.scan()

    def run_at(self, delta=45):
        desk.process(self.model, self.now + delta)

    def status(self, session=None):
        return desk.view(self.model, session)

    def cli(self, *args):
        return assistant.execute(skill.build_parser().parse_args(args), self.model)

    def items(self):
        return self.cli("ledger", "list")

    def test_batch_dedup_evidence_and_sender_isolation(self):
        self.watch(mode="人工审核", media=True)
        self.add("导出功能有问题")
        self.add("点进去就闪退")
        self.add("iPhone 16")
        self.add("", kind=3)
        self.add("希望改成 PDF", sender=3)
        self.run_at(5)
        self.assertEqual(self.items(), [])
        self.assertEqual(self.status()["counts"]["待处理"], 5)
        self.run_at()
        self.run_at()
        items = self.items()
        self.assertEqual(len(items), 2)
        bug = next(r for r in items if r["category"] == "故障")
        self.assertEqual((bug["severity"], bug["environment"]), ("P1", "iPhone 16"))
        refs = self.cli("desk", "evidence", "--id", str(bug["id"]), "--session", A)["refs"]
        self.assertEqual(len(refs), 4)
        self.assertEqual(len(self.model.overview()["drafts"]), 2)
        # Two historical requests predate opt-in. No part of the merged burst may be duplicated.
        self.assertEqual(self.model.handle("extract", dict(session=A, days=1))["count"], 2)
        self.assertFalse(self.model.handle("extract", dict(session=A, days=1))["count"])
        self.assertEqual(len(self.status()["jobs"]), 1)
        self.model.submit_chat.assert_not_called()

    def test_handoff_and_restart(self):
        self.watch(mode="人工审核")
        self.add("要多少钱？")
        self.add("支付失败")
        self.run_at()
        self.assertEqual(self.items()[0]["severity"], "P0")
        self.assertEqual(self.status()["counts"]["需人工"], 2)
        self.assertFalse(self.model.overview()["drafts"])
        self.add("能不能增加导出？", offset=70)
        self.run_at(72)
        self.model = console.Console(self.env.args)
        self.run_at(105)
        self.assertEqual(len(self.model.overview()["drafts"]), 1)
        self.add("收到，我来处理", sender=1, offset=110)
        self.run_at(115)
        self.add("再加个选项", offset=120)
        self.run_at(160)
        self.assertEqual([d["status"] for d in self.model.overview()["drafts"]], ["已忽略"])
        self.assertGreater(self.status()["profiles"][A]["hold"], self.now + 160)
        self.assertEqual(len(self.items()), 3)

    def test_attachment_survives_ticket_edit_and_heartbeat_survives_cli_open(self):
        self.watch(B, mode="人工审核", media=True)
        self.add("", B, kind=3)
        self.add("iPhone 16", B)
        self.add("导出闪退", B)
        self.run_at()
        item = self.items()[0]
        self.assertEqual(item["title"], "导出闪退")
        self.model.handle("task", dict(session=B, id=item["id"], version=1, status="进行中"))
        with mock.patch.object(
            jobs, "media", return_value=jobs.Analysis("截图识别结果", "截图识别结果")
        ) as local:
            jobs.run_one(self.model)
            local.assert_called_once()
        self.assertEqual(self.status(B)["jobs"][0]["state"], "待审核")
        with self.assertRaises(ValueError):
            self.cli("desk", "takeover", "--session", "absent", "--minutes", "60")
        self.model.process_clients()
        self.model = console.Console(self.env.args)
        self.assertGreater(self.status()["heartbeat"], 0)

    def test_incident_and_interrupted_provider_are_manual_only(self):
        self.watch(mode="深度处理")
        self.add("服务器宕机")
        self.run_at()
        item = self.items()[0]
        self.assertEqual(item["severity"], "P0")
        self.assertFalse(self.status()["jobs"])
        with console.connect(self.model.data, True) as db:
            db.execute(
                """INSERT INTO desk_jobs(session,task,version,kind,state,created,updated,provider)
                   VALUES(?,?,1,'模型排查','运行中',?,?,'codex')""",
                (A, item["id"], self.now, self.now),
            )
        desk.scheduled(self.model, self.now + 3700)
        self.assertEqual(self.status()["jobs"][0]["state"], "需复核")
        self.assertFalse(jobs.run_one(self.model))
        self.model.submit_chat.assert_not_called()

    def test_draft_summary_and_client_pause(self):
        self.watch(B, mode="人工审核")
        self.add("希望增加搜索", B)
        self.run_at()
        self.add("已经收到", B, 1, offset=121)
        self.run_at(122)
        stats = desk.metrics
        with console.connect(self.model.data) as db:
            result = stats(db, self.now - 1, self.now + 200, B)
        self.assertEqual(result["firstReplyMinutes"], 2)
        self.assertEqual(result["workloads"][0]["session"], B)
        self.assertEqual(result["unanswered"], 0)

    def test_failure_recovery_and_client_isolation(self):
        self.watch()
        self.watch(B)
        self.add("无法使用")
        self.add("希望增加打印", B)
        real = desk.read_group

        def no_body(model, rows):
            if rows[0]["session"] == A:
                raise ValueError()
            return real(model, rows)

        with mock.patch.object(desk, "read_group", side_effect=no_body):
            for t in (40, 56, 117, 418):
                self.run_at(t)
        self.assertEqual(self.status(A)["counts"], {"待复核": 1})
        self.assertEqual(self.status(B)["counts"], {"已登记": 1})
        seq = self.status(A)["issues"][0]["seq"]
        self.cli("desk", "retrycase", "--session", A, "--seq", str(seq))
        self.run_at(420)
        self.assertEqual(len(self.items()), 2)
        self.assertFalse(self.status(A)["issues"])
        self.model.submit_chat.assert_not_called()

    def test_auto_requires_explicit_approval_single_private_live_message(self):
        cfg = dict(mode="智能客服", question="如何打印？", answer="在工具栏选择打印")
        with self.assertRaises(ValueError):
            self.watch(B, **cfg)
        with self.assertRaises(ValueError):
            self.watch(A, authorizeFaq=True, **cfg)
        with self.assertRaises(ValueError):
            self.watch(B, authorizeFaq=True, **dict(cfg, answer="提供密码"))
        self.watch(B, authorizeFaq=True, **cfg)
        self.add("如何打印？", B, offset=4)
        self.model.submit_chat.return_value = {"unknown": True}
        self.run_at()
        self.run_at(60)
        self.assertEqual(self.model.submit_chat.call_count, 1)
        self.assertEqual(self.status()["replies"][0]["state"], "提交结果未知")
        self.add("如何打印？", B, offset=360)
        self.run_at(600)
        self.assertEqual(self.model.submit_chat.call_count, 1)
        self.assertEqual(len(self.model.overview()["drafts"]), 1)
        self.add("如何打印？", B, offset=630)
        self.add("我来", B, sender=1, offset=631)
        self.run_at(697)
        self.assertEqual(self.model.submit_chat.call_count, 1)

    def test_headless_faq_rechecks_session_and_refuses_external_seq(self):
        path = self.env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username)")
            db.execute("INSERT INTO SessionTable VALUES(?)", (B,))
        with mock.patch.object(desk.time, "time", return_value=self.now - 5):
            self.watch(B, mode="智能客服", question="如何打印？", answer="选择打印", authorizeFaq=True)
        self.model = console.Console(self.env.args)
        self.assertFalse(self.model.visible)
        self.add("如何打印？", B, offset=0)
        with mock.patch.object(self.model.bridge, "submit", return_value={"submitted": True}) as bridge:
            self.run_at()
            self.run_at(60)
            bridge.assert_called_once_with("send", B, "[AI] 选择打印")
            seq = self.status()["replies"][0]["seq"]
            with self.assertRaises(ValueError):
                self.model.handle("send", dict(session=B, faqSeq=seq, text="任意内容"))
            self.assertEqual(bridge.call_count, 1)

    def test_opt_out_blocks_pending_and_ignores_old(self):
        self.watch()
        self.add("无法使用")
        self.run_at(2)
        self.cli("client", "--session", A, "--watch", "off")
        self.add("希望增加导出")
        self.run_at()
        self.watch()
        self.run_at(90)
        self.assertEqual(self.items(), [])
        self.model.submit_chat.assert_not_called()

    def test_retaining_project_records_revokes_automation(self):
        self.watch(B, mode="深度处理", media=True, contract="维护至明年")
        self.add("导出闪退", B)
        self.run_at()
        with console.connect(self.model.data, True) as db:
            db.execute("INSERT INTO deletion_requests VALUES(?,?,0)", (B, self.now))
        self.model.sync_deletions({B: self.now})
        state = self.status(B)
        retained = state["profiles"][B]
        self.assertFalse(retained["watching"])
        self.assertFalse(retained["media"])
        self.assertEqual(retained["contract"], "维护至明年")
        self.assertEqual(state["jobs"][0]["state"], "已取消")
        self.assertEqual(len(self.items()), 1)

    def test_schedule_fees_and_scope(self):
        self.model.handle(
            "task",
            dict(
                session=A,
                title="导出",
                category="需求",
                hours="1.25",
                fee="200.30",
                currency="CNY",
                scope="新增待报价",
            ),
        )
        self.model.handle(
            "task", dict(session=B, title="另一客户", hours="2.75", fee="100", currency="USD")
        )
        with self.assertRaises(ValueError):
            self.model.handle("task", dict(session=A, title="坏数据", hours="NaN"))
        self.assertEqual(self.status(A)["stats"]["fees"], {"CNY": "200.30"})
        self.assertEqual(self.status()["stats"]["hours"], "4.00")
        self.assertFalse(self.status()["reports"])
        self.cli("desk", "schedule", "--hour", "8")
        now = int(dt.datetime(2027, 2, 1, 9).timestamp())
        with console.connect(self.model.data, True) as db:
            db.execute("UPDATE desk_settings SET since=?", (now,))
        desk.scheduled(self.model, now)
        desk.scheduled(self.model, now + 5)
        self.assertEqual(len(self.status()["reports"]), 3)
        self.assertFalse(self.status(A)["reports"])
        self.cli("desk", "schedule", "--hour", "-1")
        desk.scheduled(self.model, now + 86400)
        self.assertEqual(len(self.status()["reports"]), 3)

    def test_deep_scope_and_isolated_fix(self):
        root = self.env.root / "project"
        root.mkdir()

        def git(*args):
            subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)

        git("init")
        (root / "export.py").write_text("assert False\n")
        git("add", "export.py")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "fixture")
        self.watch(mode="深度处理")
        self.add("导出闪退")
        self.run_at()
        jobs.run_one(self.model)
        job = self.status()["jobs"][0]
        self.assertEqual(job["state"], "失败")
        (self.env.root / "projects.json").write_text(
            json.dumps({"projects": {"产品": {"path": str(root), "sessions": [A]}}})
        )
        self.cli("desk", "retryjob", "--session", A, "--id", str(job["id"]))
        jobs.run_one(self.model)
        self.assertIn("export.py", self.status()["jobs"][0]["result"])
        cmd = ["desk", "repair", "--session", A, "--id", "1", "--version", "1", "--approve-model"]
        with self.assertRaises(ValueError):
            self.cli(*cmd)
        proposal = dict(
            analysis="检查空参数",
            changes=[dict(path="export.py", before="assert False", after="assert True")],
        )
        with mock.patch.object(skill, "orchestrate", return_value=(proposal, "codex", [])):
            result = self.cli(*cmd, "--approve-patch", "--test", sys.executable, "-B", "export.py")
        self.assertEqual(result["state"], "待审核", result)
        self.assertIn("基线退出码 1 · 修改后测试退出码 0", result["result"])
        self.assertEqual((root / "export.py").read_text(), "assert False\n")
        self.assertEqual(
            (self.env.root / "review" / str(result["id"]) / "export.py").read_text(), "assert True\n"
        )
        self.model.submit_chat.assert_not_called()

    @unittest.skipUnless(web.sync_playwright and web.CHROME.exists(), "browser required")
    def test_browser(self):
        self.watch(mode="人工审核")
        self.add("导出闪退")
        self.run_at()
        errors = []
        with web.sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(web.CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1280, "height": 790})
            page.set_default_timeout(4500)
            page.on("pageerror", lambda e: errors.append(e.message))
            page.goto((self.env.root / "微信会话管理.html").as_uri())
            page.locator("nav [data-id=desk]").click()
            page.locator(".desk-metrics").wait_for()
            page.get_by_text("Bug 中心", exact=True).click()
            page.locator(".desk-card").filter(has_text="P1").wait_for()
            page.get_by_text("更新进展", exact=True).click()
            page.fill("#editor [name=steps]", "点击导出")
            page.get_by_text("合同范围、工时与费用", exact=True).click()
            page.fill("#editor [name=quote]", "900")
            page.fill("#editor [name=paid]", "123.45")
            page.fill("#editor [name=currency]", "CNY")
            page.locator("#editor [type=submit]").click()
            page.locator("#modal").wait_for(state="hidden")
            page.get_by_text("排期与收支", exact=True).click()
            page.locator(".desk-cash").filter(has_text="776.55").wait_for()
            page.get_by_text("客户记忆", exact=True).click()
            page.locator("#mediaView").filter(has_text="导出闪退").wait_for()
            page.locator("#mediaView [data-do=closeMedia]").click()
            page.get_by_text("运行监控", exact=True).click()
            page.get_by_text("核对漏单", exact=True).click()
            page.get_by_text("接管一小时", exact=True).click()
            page.get_by_text("结束接管", exact=True).wait_for()
            page.get_by_text("报表设置", exact=True).click()
            page.select_option("#editor select", "9")
            page.locator("#editor [type=submit]").click()
            page.locator("#modal").wait_for(state="hidden")
            page.get_by_text("统计报表", exact=True).click()
            page.locator("#deskBody").filter(has_text="每天 9 时").wait_for()
            for width in (1280, 780, 390, 320):
                page.set_viewport_size({"width": width, "height": 760})
                self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth"), width)
            self.assertFalse(errors)
            browser.close()
