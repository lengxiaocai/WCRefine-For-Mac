"""Offline recovery, historical association and project finance tests."""

import unittest
from unittest import mock
import test_wechat_desk as base
import wechat_audit as audit
import wechat_console as console
import wechat_jobs as jobs
import wechat_skill as skill

A, B = base.A, base.B


class ReviewTests(unittest.TestCase):
    setUp = base.DeskTests.setUp
    watch = base.DeskTests.watch
    add = base.DeskTests.add
    run_at = base.DeskTests.run_at
    status = base.DeskTests.status
    items = base.DeskTests.items
    cli = base.DeskTests.cli

    def test_gap_reconciles_without_sending_or_crossing_opt_in(self):
        self.watch(B, mode="智能客服", question="如何打印？", answer="选择打印", authorizeFaq=True)
        self.add("如何打印？", B, offset=3)
        self.add("导出闪退", B, offset=63)
        self.add("收到", A, offset=65)
        with console.connect(self.model.store, True) as store:
            store.execute("DELETE FROM events WHERE session=?", (B,))
        self.assertFalse(audit.check(self.model, B, self.now + 100))
        self.run_at(100)
        self.assertTrue(self.status(B)["profiles"][B]["warning"])
        with mock.patch.object(audit, "LIMIT", 1):
            self.assertTrue(audit.check(self.model, B, self.now + 100))
            self.assertTrue(self.status(B)["profiles"][B]["warning"])
            self.assertTrue(audit.check(self.model, B, self.now + 106))
        self.run_at(110)
        profile = self.status(B)["profiles"][B]
        self.assertEqual(profile["audit"]["recovered"], 2)
        self.assertFalse(profile["warning"])
        self.assertEqual(len(self.items()), 2)
        self.assertFalse(self.model.overview()["drafts"])
        self.assertFalse(self.status()["replies"])
        self.cli("desk", "audit", "--session", B)
        self.assertTrue(audit.check(self.model, B, self.now + 120))
        self.run_at(121)
        self.assertEqual(len(self.items()), 2)
        self.model.submit_chat.assert_not_called()

    def test_daily_audit_gap_without_warning_and_opt_out(self):
        self.watch()
        self.add("需要月报")
        self.add("微信闪退", offset=91)
        self.run_at(160)
        with console.connect(self.model.data, True) as db:
            db.execute("DELETE FROM tasks WHERE category='故障'")
        self.assertEqual(len(self.items()), 1)
        self.assertTrue(audit.check(self.model, A, self.now + 160))
        self.run_at(200)
        self.assertEqual(len(self.items()), 2)
        self.assertEqual(self.status(A)["profiles"][A]["audit"]["recovered"], 1)
        self.cli("client", "--session", A, "--watch", "off")
        self.add("服务不可用", offset=240)
        self.watch()
        self.run_at(300)
        self.assertTrue(audit.check(self.model, A, self.now + 300))
        self.run_at(400)
        self.assertEqual(len(self.items()), 2)

    def test_follow_up_history_and_group_sender_boundaries(self):
        self.watch(mode="人工审核")
        for sec, text in [(1, "导出闪退"), (65, "导出闪退"), (150, "上次那个问题还是不行")]:
            self.add(text, offset=sec)
            self.run_at(sec + 35)
        self.assertEqual(len(self.items()), 1)
        task = self.items()[0]
        self.assertEqual(task["version"], 3)
        mem = self.cli("desk", "memory", "--session", A, "--project", "产品")
        self.assertEqual(mem["history"][0]["evidence"], 3)
        self.assertFalse(self.cli("desk", "memory", "--session", B, "--project", "产品")["history"])
        self.add("上次那个问题还是不行", sender=3, offset=231)
        self.run_at(280)
        self.assertEqual(len(self.items()), 2)
        self.add("登录闪退", offset=331)
        self.run_at(380)
        self.add("上次那个问题还是不行", offset=431)
        self.run_at(480)
        self.assertEqual(len(self.items()), 4)
        self.assertIn("请核对", self.status()["inbox"][0]["note"])

    def test_business_summary_and_versioning(self):
        for session, currency in [(A, "CNY"), (B, "USD")]:
            self.model.handle(
                "task",
                dict(
                    session=session,
                    project="同名",
                    title="修复",
                    hours="8",
                    spent="1.20",
                    quote="88.80",
                    paid="50.10",
                    cost="10.50",
                    currency=currency,
                    assignee="开发",
                    due="2027-01-01",
                ),
            )
        state = self.status()
        self.assertEqual(len(state["projects"]), 2)
        project = next(p for p in state["projects"] if p["session"] == A)
        self.assertEqual(project["money"]["CNY"]["balance"], "38.70")
        self.assertEqual(project["money"]["CNY"]["net"], "39.60")
        self.assertEqual(project["conflicts"][0]["hours"], "13.60")
        self.assertEqual(len(project["conflicts"][0]["ids"]), 1)
        self.assertFalse(self.status(A)["projects"][0]["conflicts"])
        with self.assertRaises(ValueError):
            self.model.handle("task", dict(session=A, title="无币种", paid="5"))
        with self.assertRaises(ValueError):
            self.model.handle("task", dict(session=A, title="负数", spent="-5"))
        result = self.cli(
            "ledger", "edit", "--session", A, "--id", "1", "--version", "1", "--spent", "9"
        )
        self.assertEqual(self.status(A)["projects"][0]["overrun"], 1)
        self.assertEqual(
            self.model.handle("timeline", dict(session=A, id=1))["events"][-1]["diff"]["spent"],
            ["1.20", "9"],
        )

    def test_local_alert_private_and_throttled(self):
        self.watch()
        self.add("服务器宕机")
        self.run_at()
        with (
            mock.patch.object(self.model.bridge, "probe", return_value=(None, ["send"])),
            mock.patch("subprocess.run") as send,
        ):
            audit.alert(self.model, self.now + 100)
            audit.alert(self.model, self.now + 2000)
            send.assert_called_once()
            self.assertNotIn(A, str(send.call_args))
            self.assertNotIn("服务器宕机", str(send.call_args))

    def test_24h_overdue_and_report_privacy(self):
        import wechat_desk as desk

        self.watch()
        self.add("登录失败")
        self.run_at()
        with console.connect(self.model.data) as db:
            self.assertFalse(desk.metrics(db, self.now, self.now + 86400)["stale"])
            self.assertEqual(desk.metrics(db, self.now, self.now + 86402)["stale"], [1])
        self.add("已经收到", sender=1, offset=86500)
        self.run_at(86600)
        with console.connect(self.model.data) as db:
            self.assertFalse(desk.metrics(db, self.now, self.now + 87000)["stale"])
        self.cli("desk", "schedule", "--hour", "1")
        desk.scheduled(self.model, self.now + 2 * 86400)
        for r in self.status()["reports"]:
            self.assertNotIn("stale", r["summary"])
            self.assertNotIn("workloads", r["summary"])
            self.assertNotIn(A, str(r["summary"]))

    def test_media_supplements_record_without_sending(self):
        self.watch(B, mode="人工审核", media=True)
        self.add("", B, kind=3)
        self.run_at()
        with mock.patch.object(
            jobs,
            "media",
            return_value=jobs.Analysis(
                "message_0.db#2 · 支付失败\n设备版本 iPhone 15\n步骤：点击支付",
                "支付失败\n设备版本 iPhone 15\n步骤：点击支付",
            ),
        ):
            jobs.run_one(self.model)
        item = self.items()[0]
        self.assertEqual((item["version"], item["severity"], item["category"]), (2, "P0", "故障"))
        self.assertEqual(item["steps"], "点击支付")
        self.assertEqual(self.status()["inbox"][0]["state"], "需人工")
        self.assertEqual(self.model.overview()["drafts"][0]["status"], "已忽略")
        self.model.submit_chat.assert_not_called()

    def test_authorized_providers_only_budget_and_quality(self):
        import subprocess, json

        root = self.env.root / "project"
        root.mkdir()

        def git(*args):
            subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)

        git("init")
        (root / "login.py").write_text("pass\n")
        git("add", "login.py")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "fixture")
        (self.env.root / "projects.json").write_text(
            json.dumps({"projects": {"产品": {"path": str(root), "sessions": [A]}}})
        )
        self.watch(model_limit=1)
        self.add("登录闪退")
        self.run_at()
        self.add("图片错位", offset=90)
        self.run_at(150)
        args = [
            "desk",
            "diagnose",
            "--session",
            A,
            "--version",
            "1",
            "--approve-model",
            "--providers",
            "claude,codex",
            "--adaptive",
            "--id",
        ]
        with mock.patch.object(
            skill,
            "call_provider",
            side_effect=['{"analysis":""}', '{"analysis":"检查登录堆栈和回归测试"}'],
        ) as provider:
            result = self.cli(*args, "1")
            self.assertEqual(result["state"], "待审核", result)
            self.assertEqual([c.args[0] for c in provider.call_args_list], ["codex", "claude"])
            with self.assertRaises(ValueError):
                self.cli(*args, "2")
            self.assertEqual(provider.call_count, 2)
        self.assertEqual(self.status(A)["usage"][0]["attempts"], 2)
        self.assertFalse(self.status(B)["usage"])

    def test_video_sample_local_mp4(self):
        import subprocess, shutil

        exe = shutil.which("ffmpeg")
        if not exe:
            self.skipTest("optional local ffmpeg")
        path = self.env.root / "sample.mp4"
        subprocess.run(
            [
                exe,
                "-v",
                "error",
                "-f",
                "lavfi",
                "-i",
                "color=red:s=32x32:r=1",
                "-t",
                "3",
                "-c:v",
                "mpeg4",
                "-threads",
                "1",
                str(path),
            ],
            check=True,
            timeout=10,
        )
        with mock.patch.object(self.model.attachments, "resolve", return_value=dict(path=path)):
            ocr = mock.Mock(side_effect=["首页", "错误提示", "错误提示"])
            result = jobs.video_text(self.model, A, "ref", 3, ocr)
        self.assertEqual(ocr.call_count, 3)
        self.assertTrue(ocr.call_args.args[0].startswith(b"\x89PNG"))
        self.assertEqual(result.count("错误提示"), 1)
        self.assertIn("视频 1 秒", result)

    def test_missing_amounts_are_not_zero(self):
        self.model.handle("task", dict(session=A, title="报价", quote="50", currency="CNY"))
        state = self.status(A)
        self.assertEqual(state["stats"]["finance"]["CNY"]["paid"], "未填")
        self.assertEqual(state["projects"][0]["money"]["CNY"]["balance"], "待核对")
        self.model.handle("task", dict(session=A, title="到账", paid="0", currency="CNY"))
        self.assertEqual(self.status(A)["projects"][0]["money"]["CNY"]["paid"], "0.00（部分）")

    def test_audit_preserves_warning_for_missing_local_ids(self):
        self.watch()
        self.add("登录失败")
        self.add("新增选项", offset=75)
        table = base.fixture.events.table_for(A)
        self.env.con.execute('DELETE FROM "%s" WHERE create_time=?' % table, (self.now + 1,))
        self.run_at(120)
        self.assertTrue(audit.check(self.model, A, self.now + 121))
        self.assertIn("编号不连续", self.status(A)["profiles"][A]["warning"])
        self.assertTrue(audit.check(self.model, A, self.now + 122, force=True))
        self.assertIn("编号不连续", self.status(A)["profiles"][A]["warning"])

    def test_unrelated_events_do_not_starve_audit_or_consume_live_rows(self):
        self.watch(B)
        self.add("其他会话收到新消息", A)
        self.assertTrue(audit.check(self.model, B, self.now + 5))
        self.add("导出闪退", B, offset=10)
        self.assertFalse(audit.check(self.model, B, self.now + 12, force=True))
        self.run_at(55)
        self.assertTrue(audit.check(self.model, B, self.now + 60, force=True))
        self.assertEqual(len(self.items()), 1)
        self.assertGreater(self.status(B)["inbox"][0]["seq"], 0)
        self.assertEqual(self.status(B)["profiles"][B]["audit"]["recovered"], 0)
        self.model.submit_chat.assert_not_called()

    def test_blocked_batch_yields_to_other_customers(self):
        self.watch(B)
        with console.connect(self.model.data, True) as db:
            for i in range(10):
                uid = f"blocked{i}"
                db.execute("INSERT INTO clients VALUES(?,'','','',1,0)", (uid,))
                audit.start(db, uid, {})
                self.model.deleted.add(uid)
        with (
            mock.patch.object(audit, "alert"),
            mock.patch.object(audit.time, "time", return_value=self.now),
        ):
            audit.run_due(self.model)
            with console.connect(self.model.data) as db:
                self.assertFalse(
                    db.execute("SELECT checked FROM desk_audit WHERE session=?", (B,)).fetchone()[0]
                )
            audit.run_due(self.model)
            with console.connect(self.model.data) as db:
                self.assertEqual(
                    db.execute("SELECT checked FROM desk_audit WHERE session=?", (B,)).fetchone()[0],
                    self.now,
                )
                self.assertEqual(
                    db.execute("SELECT count(*) FROM desk_audit WHERE checked=0").fetchone()[0], 10
                )

    def test_audit_error_backoff_not_overwritten_by_fairness_delay(self):
        self.watch(B)
        with (
            mock.patch.object(audit, "positions", return_value={}),
            mock.patch.object(audit, "alert"),
            mock.patch.object(audit.time, "time", return_value=self.now),
        ):
            audit.run_due(self.model)
        with console.connect(self.model.data) as db:
            row = db.execute("SELECT due, problem FROM desk_audit WHERE session=?", (B,)).fetchone()
            self.assertEqual(row["due"], self.now + 300)
            self.assertTrue(row["problem"])
