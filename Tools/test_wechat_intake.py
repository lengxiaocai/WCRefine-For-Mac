"""Reproductions of support desk failures. Uses temporary data and a stub WeChat bridge."""

import unittest
from unittest import mock
import test_wechat_desk as base
import wechat_audit as audit
import wechat_console as console
import wechat_desk as desk
import wechat_ledger as ledger

A, B = base.A, base.B


class IntakeTests(unittest.TestCase):
    setUp = base.DeskTests.setUp
    watch = base.DeskTests.watch
    add = base.DeskTests.add
    run_at = base.DeskTests.run_at
    status = base.DeskTests.status
    items = base.DeskTests.items
    cli = base.DeskTests.cli

    def auto(self):
        self.watch(B, mode="智能客服", question="如何打印？", answer="选择打印", authorizeFaq=True)

    def metrics(self, session, delta):
        with console.connect(self.model.data) as db:
            return desk.metrics(db, self.now - 10, self.now + delta, session)

    def test_split_burst_retains_context_and_replay_guard(self):
        self.watch(B, mode="人工审核")
        self.model.handle("extract", dict(session=B, days=1))
        self.add("登录闪退", B)
        self.add("iPhone 16", B, offset=3)
        self.add("另一个需求，希望新增导出报表", B, offset=6)
        self.add("还希望增加搜索", B, offset=10)
        self.run_at(50)
        self.run_at(60)
        live = [t for t in self.items() if t["title"] != "可以导出吗？"]
        self.assertEqual(len(live), 3)
        bug = next(t for t in live if t["category"] == "故障")
        self.assertEqual(bug["environment"], "iPhone 16")
        self.assertNotIn("导出", bug["detail"])
        self.assertEqual(len(self.model.overview()["drafts"]), 3)
        self.assertEqual(self.model.handle("extract", dict(session=B, days=1))["count"], 0)

    def test_same_message_multiple_tickets_with_shared_source(self):
        self.watch(B)
        self.add("导出闪退；另一个需求，希望加一个打印按钮", B)
        self.run_at()
        self.assertCountEqual([t["category"] for t in self.items()], ["故障", "需求"])
        refs = [
            self.model.handle("evidence", dict(session=B, id=t["id"]))["refs"][0]["ref"]
            for t in self.items()
        ]
        self.assertEqual(refs[0], refs[1])
        self.assertEqual(len(self.metrics(B, 90000)["stale"]), 2)

    def test_ambiguous_group_reply_then_source_specific_submission(self):
        self.watch(mode="人工审核")
        self.add("登录闪退")
        self.run_at()
        self.add("需要开发发票打印功能", sender=3, offset=80)
        self.run_at(130)
        self.add("收到，先排查登录", sender=1, offset=160)
        self.run_at(170)
        drafts = self.model.overview()["drafts"]
        self.assertEqual([d["status"] for d in drafts], ["待审核", "待审核"])
        self.assertEqual(len(self.metrics(A, 90000)["stale"]), 2)
        path = self.env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username)")
            db.execute("INSERT INTO SessionTable VALUES(?)", (A,))
        request = dict(session=A, name=self.model.names[A], text="排查中", replyRef=drafts[-1]["source"])
        self.model.submit_chat = console.Console.submit_chat.__get__(self.model)
        with (
            mock.patch.object(self.model.bridge, "submit", return_value={"submitted": True}),
            mock.patch.object(console.time, "time", return_value=self.now + 180),
        ):
            self.model.handle("send", request)
        self.add("排查中", sender=1, offset=181)
        self.run_at(190)
        self.assertEqual([d["status"] for d in self.model.overview()["drafts"]], ["待审核", "已处理"])
        self.assertEqual(self.metrics(A, 90000)["stale"], [2])

    def test_incident_blocks_faq_until_resolved(self):
        self.auto()
        self.add("支付失败", B, offset=2)
        self.run_at()
        self.add("如何打印？", B, offset=65)
        self.run_at(100)
        self.model.submit_chat.assert_not_called()
        self.model.handle("task", dict(session=B, id=1, version=1, status="已完成"))
        self.add("如何打印？", B, offset=260)
        self.run_at(300)
        self.model.submit_chat.assert_called_once()

    def test_faq_rechecked_when_urgent_ticket_opens_before_submit(self):
        self.auto()
        self.add("如何打印？", B, offset=5)
        path = self.env.args.wechat_account / "session/session.db"
        path.parent.mkdir()
        with console.connect(path, True) as db:
            db.execute("CREATE TABLE SessionTable(username)")
            db.execute("INSERT INTO SessionTable VALUES(?)", (B,))

        def submit(*args):
            self.model.handle("task", dict(session=B, title="紧急", category="故障", severity="P0"))
            return console.Console.submit_chat(self.model, *args)

        self.model.submit_chat = submit
        with (
            mock.patch.object(self.model.bridge, "submit") as bridge,
            mock.patch.object(console.time, "time", return_value=self.now + 45),
        ):
            self.run_at()
            bridge.assert_not_called()
        self.assertEqual(self.status()["replies"][0]["state"], "转人工")

    def test_ignored_media_is_still_context_for_auto_reply(self):
        self.auto()
        self.add("", B, kind=3, offset=3)
        self.add("如何打印？", B, offset=10)
        self.run_at(60)
        self.model.submit_chat.assert_not_called()
        self.assertFalse(self.status()["jobs"])
        self.assertEqual(len(self.status()["inbox"]), 1)

    def test_waiting_and_not_yet_captured_messages_keep_project(self):
        self.watch(B, mode="深度处理")
        self.add("项目甲无法登录", B)
        self.run_at(4)
        self.add("希望新增打印", B, offset=6)
        self.model.handle("client", dict(session=B, project="项目乙"))
        self.add("需要加个按钮", B, offset=9)
        self.model = console.Console(self.env.args)
        self.run_at(50)
        self.assertEqual(
            {t["title"]: t["project"] for t in self.items()},
            {"项目甲无法登录": "产品", "希望新增打印": "产品", "需要加个按钮": "项目乙"},
        )
        self.assertFalse(self.status()["jobs"])

    def test_reconciliation_uses_old_project(self):
        self.watch(B)
        self.add("登录失败", B)
        self.model.handle("client", dict(session=B, project="乙"))
        self.add("其他会话", A, offset=40)
        with console.connect(self.model.store, True) as db:
            db.execute("DELETE FROM events WHERE session=?", (B,))
        self.run_at(45)
        self.assertTrue(audit.check(self.model, B, self.now + 46))
        self.run_at(50)
        self.assertEqual(self.items()[0]["project"], "产品")

    def test_first_reply_survives_new_follow_up(self):
        self.watch(B)
        self.add("导出闪退", B)
        self.run_at()
        self.add("收到", B, 1, offset=121)
        self.run_at(130)
        self.add("上次那个问题还是不行", B, offset=1001)
        self.run_at(1050)
        stats = self.metrics(B, 90000)
        self.assertEqual(stats["firstReplyMinutes"], 2.0)
        self.assertEqual(stats["stale"], [1])
        self.assertEqual(stats["unanswered"], 0)

    def test_financial_activity_uses_delta_and_revision_timestamp(self):
        with console.connect(self.model.data, True) as db:
            a = ledger.save(
                db,
                A,
                dict(title="老项目", quote="600", currency="CNY", spent="2"),
                self.now - 60 * 86400,
            )
            ledger.save(db, A, dict(id=a["id"], version=1, paid="300", spent="3"), self.now - 1000)
            ledger.save(db, A, dict(id=a["id"], version=2, paid="350", cost="50"), self.now - 500)
            ledger.save(db, A, dict(id=a["id"], version=3, paid="340", status="进行中"), self.now)
            ledger.save(db, A, dict(id=a["id"], version=4, paid="600"), self.now + 500)

            def period(start, end):
                return desk.metrics(db, self.now + start, self.now + end, A)

            historic = period(-60 * 86400, -30 * 86400)
            self.assertEqual(historic["finance"]["CNY"]["paid"], "未填")
            recent = period(-30 * 86400, 1)
            self.assertEqual(recent["finance"]["CNY"]["paid"], "340.00")
            self.assertEqual(recent["finance"]["CNY"]["cost"], "50.00")
            self.assertEqual(recent["spent"], "1")
            self.assertEqual(recent["opened"], 0)
            self.assertEqual(period(-500, 0)["finance"]["CNY"]["paid"], "50.00")
            self.assertEqual(period(0, 1)["finance"]["CNY"]["paid"], "-10.00")
            self.assertFalse(desk.metrics(db, self.now - 1000, self.now + 1, B)["finance"])

    def test_group_echo_cannot_close_sibling_for_same_sender(self):
        import wechat_intake as intake

        self.watch(mode="人工审核")
        self.add("登录闪退")
        self.add("希望增加导出", offset=5)
        self.run_at(45)
        drafts = self.model.overview()["drafts"]
        with console.connect(self.model.data, True) as db:
            intake.explicit_reply(db, A, drafts[1]["source"], self.now + 60)
        self.add("我来排查", sender=1, offset=61)
        self.run_at(100)
        self.assertEqual([d["status"] for d in self.model.overview()["drafts"]], ["待审核", "已处理"])
        self.assertEqual(self.metrics(A, 90000)["stale"], [2])

    def test_p0_does_not_block_other_customers(self):
        self.model.handle("task", dict(session=A, title="支付失败", severity="P0", category="故障"))
        self.auto()
        self.add("如何打印？", B, offset=4)
        self.run_at(50)
        self.model.submit_chat.assert_called_once()

    def test_attachment_with_analysis_still_prevents_send(self):
        self.watch(
            B, mode="智能客服", question="如何打印？", answer="选择打印", authorizeFaq=True, media=True
        )
        self.add("如何打印？", B, offset=5)
        self.add("", B, kind=3, offset=12)
        self.run_at(65)
        self.model.submit_chat.assert_not_called()
        self.assertEqual(len(self.status()["jobs"]), 1)

    def test_different_currencies_never_net_together(self):
        with console.connect(self.model.data, True) as db:
            item = ledger.save(db, B, dict(title="旧币种", currency="USD", paid="100"), self.now - 200)
            ledger.save(db, B, dict(id=item["id"], version=1, currency="CNY", paid="700"), self.now - 10)
            result = desk.metrics(db, self.now - 100, self.now, B)["finance"]
        self.assertEqual(result["USD"]["paid"], "-100.00")
        self.assertEqual(result["CNY"]["paid"], "700.00")

    def test_voice_history_then_live_shares_sources_and_projects(self):
        from test_wechat_voice import packed_text

        self.watch(B, media=True)
        self.model.handle("extract", dict(session=B, days=1))
        table = console.events.table_for(B)
        self.env.con.execute(f"ALTER TABLE {table} ADD COLUMN packed_info_data BLOB")
        self.add("<msg><voicemsg/></msg>", B, kind=34)
        self.env.con.execute(
            f"UPDATE {table} SET packed_info_data=? WHERE local_type=34",
            (packed_text("导出闪退；另一个需求，希望增加打印按钮"),),
        )
        self.model.handle("client", dict(session=B, project="新项目"))
        preview = self.cli("scan", "--session", B, "--days", "1")
        self.assertCountEqual([i["category"] for i in preview["items"]], ["需求", "故障"])
        self.assertEqual(self.model.handle("extract", dict(session=B, days=1))["count"], 2)
        self.run_at()
        items = [t for t in self.items() if t["source"].endswith("#2")]
        self.assertEqual(len(items), 2)
        for item in items:
            self.assertEqual(item["project"], "产品")
            self.assertEqual(
                len(self.model.handle("evidence", dict(session=B, id=item["id"]))["refs"]), 1
            )
        self.assertFalse(self.model.handle("extract", dict(session=B, days=1))["count"])
        self.model.submit_chat.assert_not_called()

    def test_two_requirements_from_same_message_preserve_manual_edit(self):
        self.watch(B)
        self.model.handle("extract", dict(session=B, days=1))
        self.add("希望增加导出；另外希望增加打印", B)
        self.assertEqual(self.model.handle("extract", dict(session=B, days=1))["count"], 2)
        item = next(t for t in self.items() if "打印" in t["detail"])
        self.model.handle("task", dict(session=B, id=item["id"], version=1, detail="人工补充说明"))
        self.assertFalse(self.model.handle("extract", dict(session=B, days=1))["count"])
        self.run_at()
        self.assertEqual(len(self.items()), 3)
        self.assertIn("人工补充说明", [t["detail"] for t in self.items()])
        self.assertEqual(len(self.model.handle("evidence", dict(session=B, id=item["id"]))["refs"]), 1)

    def test_live_native_voice_classifies_without_audio_or_sending(self):
        from test_wechat_voice import packed_text

        self.watch(
            B, mode="智能客服", question="如何打印？", answer="选择打印", authorizeFaq=True, media=True
        )
        table = console.events.table_for(B)
        self.env.con.execute(f"ALTER TABLE {table} ADD COLUMN packed_info_data BLOB")
        self.add("<msg><voicemsg/></msg>", B, kind=34)
        self.env.con.execute(
            f"UPDATE {table} SET packed_info_data=? WHERE local_type=34",
            (packed_text("希望增加打印按钮。另一个问题，支付失败"),),
        )
        self.run_at()
        self.assertCountEqual([t["category"] for t in self.items()], ["故障", "需求"])
        self.assertEqual(self.status()["inbox"][0]["state"], "需人工")
        self.assertFalse(self.status()["jobs"])
        self.model.submit_chat.assert_not_called()

    def test_backfilled_report_uses_period_end_snapshot(self):
        end = self.now
        with console.connect(self.model.data, True) as db:
            ticket = ledger.save(
                db,
                B,
                dict(
                    title="闪退",
                    project="旧项目",
                    category="故障",
                    status="待确认",
                    blocker="等待设备",
                    fee="50",
                    currency="CNY",
                    hours="2",
                ),
                end - 90000,
            )
            db.execute(
                """INSERT INTO desk_inbox(session,ref,stamp,seq,kind,state,task)
                VALUES(?, 'message_0.db#2', ?, 2, 1,'已登记',?)""",
                (B, end - 90000, ticket["id"]),
            )
            before = desk.metrics(db, end - 100000, end, B)
            ledger.save(
                db,
                B,
                dict(
                    id=ticket["id"],
                    version=1,
                    project="新项目",
                    status="已完成",
                    blocker="",
                    fee="500",
                    hours="10",
                ),
                end,
            )
            ledger.save(db, B, dict(title="后来新建", status="待确认", blocker="待办"), end + 1)
            ledger.save(db, B, dict(title="未来事项", status="待确认"), end + 2)
            self.assertEqual(desk.metrics(db, end - 100000, end, B), before)
            self.assertEqual(before["stale"], [ticket["id"]])
            self.assertIsNone(before["firstUpdateMinutes"])
            current = desk.metrics(db, end - 100000, end + 3, B)
            self.assertEqual((current["pending"], current["closedBugs"], current["stale"]), (2, 1, []))
            self.assertEqual(current["firstUpdateMinutes"], 1500)

    def test_merge_does_not_change_earlier_estimates(self):
        with console.connect(self.model.data, True) as db:
            target = ledger.save(db, A, dict(title="打印", category="需求", hours="3"), self.now - 200)
            change = ledger.save(
                db, A, dict(title="改成双面", category="需求变更", hours="2"), self.now - 100
            )
        with (
            console.connect(self.model.data, True) as db,
            mock.patch.object(ledger.time, "time", return_value=self.now),
        ):
            ledger.apply_change(
                db, A, dict(id=target["id"], version=1, change=change["id"], changeVersion=1, hours="6")
            )
            earlier = desk.metrics(db, self.now - 300, self.now, A)
            self.assertEqual((earlier["hours"], earlier["pending"]), ("5", 1))
            merged = desk.metrics(db, self.now - 300, self.now + 1, A)
            self.assertEqual((merged["hours"], merged["pending"]), ("6", 0))
            self.assertEqual(merged["workloads"][0]["hours"], "6")
