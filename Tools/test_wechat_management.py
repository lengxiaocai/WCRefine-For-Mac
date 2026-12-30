"""Synthetic devices and local fixture accounts only."""

import datetime as dt
import json
from pathlib import Path
import sqlite3
import time
import unittest
from unittest import mock
from types import SimpleNamespace

import test_wechat_console as fixture
import test_wechat_web as web
import wechat_assistant as assistant
import wechat_console as console
import wechat_ios as ios
import wechat_ledger as ledger
import wechat_mac as mac
import wechat_skill as skill

A, B = fixture.ROOM, fixture.PEER


class DeviceTests(unittest.TestCase):
    def test_route(self):
        self.assertEqual(mac.route("USB iPhone 关闭免打扰", 1, True), "wechat-ios")
        self.assertEqual(mac.route("USB iPhone 置顶", 2, False), "select-usb")
        self.assertEqual(mac.route("会话簿网页图片", 1, True), "wechat-web")
        self.assertEqual(mac.route("Mac 微信", 1, True), "wechat-mac")
        self.assertEqual(mac.route("好友免打扰", 1, True), "clarify")
        self.assertEqual(mac.route("客户需求变更台账", None, False), "wechat-assistant")
        self.assertEqual(mac.route("看变更时间线和项目进度", 1, True), "wechat-assistant")
        self.assertEqual(mac.route("查一下跟进日程", 0, True), "wechat-assistant")

    def test_roster_and_verify(self):
        args = SimpleNamespace(owner="wxid_me", contact=["user1", "user1"], roster=None, expect=2)
        with self.assertRaises(ValueError):
            ios.roster(args)
        args.contact = ["user1", "user2", "user3"]
        with self.assertRaises(ValueError):
            ios.roster(args)
        api = mock.Mock()
        api.matches.return_value = False
        with self.assertRaises(ValueError):
            ios.batch(api, args.owner, args.contact, "mute", False, True)
        api.matches.return_value = True
        api.read.side_effect = [False, True, None]
        self.assertEqual(
            ios.batch(api, args.owner, args.contact, "mute", False, False)["counts"],
            {"无需修改": 1, "待修改": 1, "不可用": 1},
        )
        api.change.assert_not_called()
        with mock.patch.object(ios.time, "sleep"):
            api.read.side_effect = [False, True, None, True]
            self.assertIn(
                "未验证", ios.batch(api, args.owner, args.contact, "mute", False, True)["counts"]
            )
            api.change.side_effect = TimeoutError()
            api.read.side_effect = [False, True]
            self.assertEqual(
                ios.batch(api, args.owner, args.contact, "mute", False, True)["counts"],
                {"无需修改": 1, "结果未知": 1, "未执行": 1},
            )
            self.assertEqual(api.change.call_count, 2)

    def test_guard(self):
        with mock.patch.object(
            mac,
            "inspect_plugin",
            return_value=dict(signed=True, missing=["loadimage"], versionMatches=True),
        ):
            with self.assertRaises(ValueError):
                mac.guard(Path("plugin"))


class LedgerTests(unittest.TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.model = self.env.model

    def command(self, *args):
        return assistant.execute(skill.build_parser().parse_args(args), self.model)

    def add(self, session=A, **kwargs):
        return self.model.handle(
            "task",
            dict(
                dict(
                    session=session,
                    title="导出",
                    project="云盘",
                    category="需求",
                    milestone="1.0",
                    due="2026-12-01",
                ),
                **kwargs,
            ),
        )["task"]

    def test_migration(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript(
            """CREATE TABLE tasks(id INTEGER PRIMARY KEY,session,title,category,status,due,detail,source,updated);
            INSERT INTO tasks VALUES(1,'x','old','需求','进行中','','abc','m',120);"""
        )
        for i in range(2):
            with db:
                ledger.migrate(db)
        entries = ledger.timeline(db, "x", 1)
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["at"], 120)
        self.assertIsNone(entries[0]["occurred"])
        self.assertEqual(entries[0]["diff"]["title"], [None, "old"])

    def test_change_and_concurrency(self):
        orig = self.add(source="message_0.db#1", occurred=1000)
        change = self.add(
            category="需求变更",
            status="待确认",
            source="message_0.db#2",
            occurred=2000,
            title="改成 CSV",
            sender=B,
        )
        req = dict(
            session=A,
            id=orig["id"],
            version=1,
            change=change["id"],
            changeVersion=1,
            detail="用 CSV 导出",
            due="2027-01-01",
            status="待验收",
        )
        self.model.handle("applychange", req)
        with self.assertRaises(ValueError):
            self.model.handle("applychange", req)
        with self.assertRaises(ValueError):
            self.model.handle("task", dict(orig, status="已完成"))
        history = self.command("ledger", "history", "--session", A, "--id", "1")
        self.assertEqual([e["occurred"] for e in history], [1000, 2000])
        self.assertEqual(history[-1]["sender"], B)
        self.assertEqual(history[-1]["diff"]["due"], ["2026-12-01", "2027-01-01"])
        self.assertEqual(history[-1]["source"], "message_0.db#2")
        self.assertEqual(
            self.command("ledger", "list", "--session", A, "--status", "已归档")[0]["parent"], 1
        )
        self.command(
            "ledger", "edit", "--session", A, "--id", "1", "--version", "2", "--status", "已完成"
        )
        self.assertEqual(self.command("ledger", "progress")[0]["milestones"]["1.0"]["done"], 1)
        self.assertEqual(len(self.command("ledger", "export", "--status", "已完成")[0]["history"]), 3)
        with self.assertRaises(ValueError):
            self.command("ledger", "history", "--session", B, "--id", "1")
        with console.connect(self.model.data, True) as db:
            db.execute("DELETE FROM tasks WHERE id=1")
            self.assertEqual(db.execute("SELECT count(*) FROM changes WHERE task=1").fetchone()[0], 0)

    def test_wrong_customer_and_project(self):
        orig = self.add()
        for peer, proj in [(B, "云盘"), (A, "other")]:
            c = self.add(session=peer, project=proj, status="待确认", category="需求变更")
            with self.assertRaises(ValueError):
                self.model.handle(
                    "applychange",
                    dict(session=A, id=orig["id"], version=1, change=c["id"], changeVersion=1),
                )
        self.assertEqual(len(self.model.handle("timeline", orig)["events"]), 1)

    def test_progress_scope_and_noop_merge(self):
        orig = self.add()
        self.add(session=B, status="已完成")
        self.assertEqual(len(self.command("ledger", "progress", "--project", "云盘")), 2)
        progress = self.command("ledger", "progress", "--project", "云盘", "--session", A)
        self.assertEqual(progress[0]["total"], 1)
        self.assertEqual(progress[0]["done"], 0)
        change = self.add(category="需求变更", status="待确认")
        with self.assertRaises(ValueError):
            self.model.handle(
                "applychange",
                dict(session=A, id=orig["id"], version=1, change=change["id"], changeVersion=1),
            )
        self.assertEqual(len(self.model.handle("timeline", orig)["events"]), 1)

    def test_deadline_and_bound_project(self):
        stamp = int(dt.datetime(2026, 12, 12).timestamp())
        self.assertEqual(ledger.classify("从12月31日延期到1月5日交付", stamp)["due"], "2027-01-05")
        (self.env.root / "projects.json").write_text(
            json.dumps({"projects": {"示例": {"path": str(self.env.root), "sessions": [A]}}})
        )
        self.assertEqual(
            self.command("ledger", "add", "--session", A, "--title", "新增")["task"]["project"], "示例"
        )
        self.assertEqual(
            self.command("ledger", "add", "--session", B, "--title", "另一个")["task"]["project"], ""
        )

    def test_project_journal_follows_revision_scope_and_time(self):
        self.add(session=B, title="别的客户")
        self.add(title="另一项目", project="私有", occurred=200)
        self.add(title="先提出", occurred=100, source="a#7")
        self.command(
            "ledger",
            "edit",
            "--session",
            A,
            "--id",
            "2",
            "--version",
            "1",
            "--project",
            "云盘",
            "--title",
            "新范围",
            "--when",
            "2020-01-01T10:00",
        )
        self.command(
            "ledger",
            "edit",
            "--session",
            A,
            "--id",
            "3",
            "--version",
            "1",
            "--due",
            "2026-12-06",
            "--reason",
            "客户延期",
            "--when",
            "2021-01-10T10:00",
        )
        self.command(
            "ledger",
            "edit",
            "--session",
            A,
            "--id",
            "3",
            "--version",
            "2",
            "--due",
            "2026-12-03",
            "--reason",
            "重新排期",
            "--when",
            "2021-01-09T10:00",
        )
        report = self.command("ledger", "journal", "--session", A, "--project", "云盘")
        self.assertEqual(report, self.model.handle("journal", dict(session=A, project="云盘")))
        events = report["events"]
        self.assertEqual([e["title"] for e in events], ["先提出", "新范围", "先提出", "先提出"])
        self.assertEqual(events[0]["source"], "a#7")
        self.assertEqual(events[1]["diff"]["title"], [None, "新范围"])
        self.assertEqual([e.get("shiftDays") for e in events], [None, None, -3, 5])
        self.assertEqual(events[2]["diff"]["due"], ["2026-12-06", "2026-12-03"])
        with self.assertRaises(ValueError):
            self.command("ledger", "journal", "--project", "云盘")
        with self.assertRaises(ValueError):
            self.model.handle("journal", dict(session=A))

    def test_agenda_date_boundaries_and_review(self):
        now = dt.date.today()
        date = lambda n: (now + dt.timedelta(days=n)).isoformat()
        main = self.add(followup=date(-2), due=date(6), nextstep="核对", blocker="等待测试账号")
        self.add(session=B, followup=date(0), due=date(-5))
        self.add(project="别的项目", followup=date(1), due=date(1))
        self.add(followup=date(0), due=date(-9), status="待确认")
        self.add(followup=date(7), due=date(8))
        self.add(followup=date(0), due=date(0), status="已完成", blocker="旧阻塞")
        self.add(followup=date(0), due=date(0), status="已归档")
        scope = ("--session", A, "--project", "云盘")
        plan = self.command("ledger", "agenda", *scope)
        self.assertEqual(plan, self.model.handle("agenda", dict(session=A, project="云盘")))
        self.assertEqual(
            [(e["kind"], e["date"], e["late"]) for e in plan["schedule"]],
            [("followup", date(-2), True), ("followup", date(0), False), ("due", date(6), False)],
        )
        self.assertEqual([r["blocker"] for r in plan["blocked"]], ["等待测试账号"])
        progress = self.command("ledger", "progress", *scope)[0]
        self.assertEqual(
            [progress[k] for k in ("total", "done", "review", "blocked", "late", "archived")],
            [3, 1, 1, 1, 0, 1],
        )
        self.assertEqual(progress["milestones"]["1.0"]["total"], 3)
        daily = self.command("daily", "--session", A)
        self.assertEqual(len(daily["followups"]), 2)
        self.assertEqual(len(daily["blocked"]), 1)
        with self.assertRaises(ValueError):
            self.add(followup="2026-02-29")
        self.command(
            "ledger",
            "edit",
            "--session",
            A,
            "--id",
            str(main["id"]),
            "--version",
            "1",
            "--followup",
            date(2),
            "--blocker",
            "",
            "--nextstep",
            "开始验收",
        )
        revised = self.command("ledger", "agenda", *scope)
        self.assertEqual(revised["blocked"], [])
        self.assertEqual(revised["schedule"][1]["nextstep"], "开始验收")
        trail = self.model.handle("timeline", main)["events"]
        self.assertEqual(trail[-1]["diff"]["blocker"], ["等待测试账号", ""])

    def test_incremental_and_opt_in(self):
        self.env.insert(A, 2, "希望增加导出")
        self.env.scan()
        self.assertEqual(len(self.command("scan", "--session", A)["items"]), 1)
        self.assertFalse(self.command("ledger", "list"))
        self.command(
            "client", "--session", A, "--project", "云盘", "--watch", "on", "--preference", "简短"
        )
        self.env.insert(A, 2, "导出改成 CSV，明天交付")
        self.env.insert(A, 1, "增加功能")
        self.env.insert(B, 2, "闪退")
        self.env.scan()
        self.model.process_clients()
        self.model.process_clients()
        rows = self.command("ledger", "list")
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["due"], (dt.date.today() + dt.timedelta(days=1)).isoformat())
        self.assertEqual(
            (rows[0]["category"], rows[0]["project"], rows[0]["status"]), ("需求变更", "云盘", "待确认")
        )
        self.assertEqual(self.command("scan", "--session", A, "--commit")["count"], 0)
        daily = self.command("daily")
        self.assertIn(B, daily["possiblyUnanswered"])
        self.assertNotIn(A, daily["possiblyUnanswered"])
        self.assertEqual(len(daily["review"]), 1)
        self.assertFalse(self.command("daily", "--session", B)["changes"])
        self.assertEqual(self.command("client", "--session", A)["profile"]["preference"], "简短")
        self.command("client", "--session", A, "--watch", "off")
        self.env.insert(A, 2, "发生故障")
        self.env.scan()
        self.model.process_clients()
        self.assertEqual(len(self.command("ledger", "list")), 1)
        self.assertEqual(len(self.command("scan", "--session", A, "--commit")["items"]), 1)
        self.assertEqual(len(self.command("scan", "--session", A, "--commit")["items"]), 0)

    def test_project_plan_history_is_scoped_and_versioned(self):
        day = dt.date.today()
        target = str(day + dt.timedelta(days=5))
        req = dict(project="云盘", version=0, lead="甲", target=target, phase="筹备中")
        for peer in (A, B):
            self.model.handle("plan", dict(req, session=peer))
        self.assertEqual(len(self.model.overview()["plans"]), 2)
        self.assertEqual(self.model.overview()["clients"], {})
        self.assertEqual(self.command("ledger","progress","--session",A)[0]["total"], 0)
        for invalid in [dict(version=0), dict(version=1, phase="无效"),
                        dict(version=1, target="2026-02-29"), dict(version=True)]:
            with self.assertRaises(ValueError):
                self.model.handle("plan", dict(req, session=A, **invalid))
        self.model.handle("plan", dict(req, session=A, version=1, lead="乙", phase="进行中"))
        self.add(due=str(day - dt.timedelta(days=1)))
        self.add(due=target)
        self.add(project="", due=target)
        self.add(status="待确认", due=str(day))
        rows = self.model.handle("portfolio", {})["projects"]
        group = next(r for r in rows if r["session"] == A and r["project"] == "云盘")
        self.assertEqual((group["plan"]["version"],group["late"],group["nextDue"]), (2,1,target))
        self.assertEqual(len(self.model.handle("agenda",dict(session=A,unassigned=True))["schedule"]),1)
        for peer,leads in [(A,["甲","乙"]),(B,["甲"])]:
            journal = self.model.handle("journal",dict(session=peer,project="云盘"))
            self.assertEqual([v["lead"] for v in journal["plans"]], leads)

    def test_deletion_retains_records_unless_selected(self):
        now = int(time.time())
        for peer in (A, B):
            self.add(session=peer)
            self.model.handle("plan",dict(session=peer,project="云盘",version=0,phase="筹备中"))
            self.command("client", "--session", peer, "--project", "云盘", "--watch", "on")
            with console.connect(self.model.data, True) as db:
                db.execute("INSERT INTO deletion_requests VALUES(?,?,?)", (peer, now, peer == B))
        self.model.sync_deletions({A: now, B: now})
        with console.connect(self.model.data) as db:
            for table in ("clients", "tasks", "changes", "project_plans"):
                self.assertEqual([r[0] for r in db.execute("SELECT session FROM " + table)], [A])
            self.assertFalse(db.execute("SELECT watching FROM clients").fetchone()[0])
        for peer in (A, B):
            self.assertIsNone(ledger.incremental(self.model, peer, True, automatic=True))

    def test_extraction_replay_and_ocr(self):
        req = dict(session=A, days=1)
        self.assertGreater(self.model.handle("extract", req)["count"], 0)
        self.assertEqual(self.model.handle("extract", req)["count"], 0)
        png = self.env.quote_fixture()
        with mock.patch.object(assistant, "ocr", return_value="导出失败") as ocr:
            with mock.patch.object(self.model, "load_image") as load:
                read = self.command("screen", "--session", A, "--record")
                self.assertEqual(read["task"]["category"], "故障")
                self.assertEqual(read["quality"], "预览图")
                load.assert_not_called()
                ocr.assert_called_once()
                self.assertTrue(png)

    @unittest.skipUnless(web.sync_playwright and web.CHROME.exists(), "requires local browser")
    def test_browser(self):
        self.add(blocker="客户未确认", followup=dt.date.today().isoformat())
        self.add(category="需求变更", title="改成 PDF", status="待确认", occurred=int(time.time()) - 60)
        errors = []
        with web.sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(web.CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1280, "height": 800})
            page.set_default_timeout(4000)
            page.on("pageerror", lambda e: errors.append(e.message))
            page.goto((self.env.root / "微信会话管理.html").as_uri())
            page.locator('nav [data-id="ledger"]').click()
            page.locator("[data-do=directory]").click()
            page.fill(".client-search", B)
            page.locator(".directory-list button").click()
            self.assertEqual(page.input_value("#editor [name=session]"), B)
            self.assertFalse(page.is_checked("#editor [name=watching]"))
            page.fill("#editor [name=project]", "客户乙")
            page.locator("#editor [type=submit]").click()
            page.locator('.ledger-tools option[value="客户乙"]').wait_for(state="attached")
            self.assertEqual(self.command("client", "--session", B)["profile"]["project"], "客户乙")
            page.locator("[data-do=mergeChange]").click()
            page.locator(".media-body button").click()
            page.fill("#editor [name=detail]", "改用 PDF")
            page.fill("#editor [name=due]", "2027-03-01")
            page.locator("#editor [type=submit]").click()
            page.locator('#records [data-do=timeline][data-id="1"]').filter(has_text="2").click()
            page.locator(".revision del").filter(has_text="2026-12-01").wait_for()
            self.assertIn("改用 PDF", page.locator(".media-body").inner_text())
            page.keyboard.press("Escape")
            page.locator("[data-do=portfolio]").click()
            page.locator(".project-progress").wait_for()
            page.get_by_text("项目时间线", exact=True).click()
            page.locator(".journal-controls select").select_option(label="交期变动")
            self.assertEqual(page.locator(".journal-events summary").count(), 1)
            page.locator(".journal-events summary").click()
            page.locator(".revision .shift").filter(has_text="延期 90 天").wait_for()
            with page.expect_download() as download:
                page.locator(".journal-controls .download").click()
            report = json.loads(download.value.path().read_text())
            self.assertEqual(len(report["events"]), 4)
            self.assertEqual(report["session"], A)
            page.keyboard.press("Escape")
            page.locator("[data-do=agenda]").click()
            page.locator(".agenda-item button").first.click()
            page.fill("#editor [name=blocker]", "")
            page.fill("#editor [name=nextstep]", "发起验收")
            page.fill("#editor [name=reason]", "客户已确认")
            page.locator("#editor [type=submit]").click()
            page.locator("#records .record").filter(has_text="发起验收").wait_for()
            page.locator("[data-do=portfolio]").click()
            page.get_by_role("button", name="查看事项").click()
            page.locator("[data-do=daily]").click()
            page.locator(".media-body").filter(has_text="项目进度").wait_for()
            page.keyboard.press("Escape")
            for width in [1280, 780, 390, 320]:
                page.set_viewport_size({"width": width, "height": 760})
                overflow = page.locator(
                    "#work,#work header,.ledger-tools,#work .bar,.record"
                ).evaluate_all("els=>els.filter(e=>e.scrollWidth>e.clientWidth+1).map(e=>e.className)")
                self.assertFalse(overflow, (width, overflow))
            self.assertFalse(errors)
            browser.close()
