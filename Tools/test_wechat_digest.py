"""Conversation digest, tested only against synthetic local conversations."""
import datetime as dt
import unittest

import test_wechat_console as fixture
from test_wechat_web import CHROME, sync_playwright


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

    @unittest.skipUnless(sync_playwright and CHROME.is_file(), "Needs installed Chrome and Playwright")
    def test_summary_session_calendar_and_all_pages(self):
        env = self.env
        table = fixture.events.table_for(fixture.PEER)
        start = int(dt.datetime(2024, 4, 3, 12).timestamp())
        env.con.executemany("INSERT INTO %s VALUES(NULL,2,?,1,?,NULL)" % table,
                            [(start + i, "历史消息 %d" % i) for i in range(65)])
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page()
            page.set_default_timeout(4500)
            # Capture only this fixture's copy operation, without touching the system clipboard.
            page.add_init_script("navigator.clipboard && (navigator.clipboard.writeText = async s => window.copied = s)")
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.click('#people [data-id="123@chatroom"]')
            page.click('.toolbar [data-do=summary]')
            page.select_option('#editor [name=session]', fixture.PEER)
            page.click('#editor [data-do=digest]')
            panel = page.get_by_role("dialog", name="聊天整理 · 小叶")
            panel.locator('[data-view="2"]').click()
            panel.locator(".span").select_option("1")
            panel.locator("[type=date]").fill("2024-04-03")
            panel.locator('[data-step="1"]').click()
            self.assertEqual(panel.locator("article").count(), 5)
            panel.locator(".copy").click()
            page.wait_for_function("() => window.copied?.includes('历史消息 64')")
            self.assertIn("历史消息 0", page.evaluate("window.copied"))
            with page.expect_download() as event:
                panel.locator("button.main").click()
            html = event.value.path().read_text()
            self.assertEqual(html.count("<article>"), 65)
            self.assertNotIn("报表", html)
            panel.locator("[type=date]").fill("2024-04-04")
            panel.get_by_text("这段时间没有本机消息", exact=False).wait_for()
            self.assertTrue(panel.locator("button.main").is_disabled())
            browser.close()

    @unittest.skipUnless(sync_playwright and CHROME.is_file(), "Needs installed Chrome and Playwright")
    def test_filters_context_and_offline_export(self):
        env = self.env
        env.con.execute("INSERT INTO Name2Id VALUES('another')")
        env.model.names["another"] = "小叶"
        env.insert(fixture.ROOM, 4, "另外一位的建议是只导出选中记录")
        for _ in range(2):
            env.insert(fixture.ROOM, 2, "文档 https://example.org/path <script>alert(1)</script>")
        env.con.executemany("INSERT INTO %s VALUES(NULL,2,unixepoch(),?,?,NULL)" % self.table, [
            (10000, "入群通知不应计入发言人精华"),
            (49, "<msg><appmsg><type>57</type><title>按这个方案明天交付</title><refermsg>"
                 "<type>1</type><displayname>老李</displayname><content>请保留引用</content>"
                 "</refermsg></appmsg></msg>"),
            (49, "<msg><appmsg><type>6</type><title>附件.pdf</title></appmsg></msg>"),
            (43, "<msg><videomsg/></msg>"),
            (34, "<msg><voicemsg/></msg>"),
            (1, "两张设计稿供参考"),
            (3, ""),
        ])
        env.picture_fixture()
        with sync_playwright() as driver:
            browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
            page = browser.new_page(viewport={"width": 1440, "height": 800})
            page.set_default_timeout(4500)
            errors, external = [], []
            page.on("pageerror", lambda error: errors.append(error.message))
            page.on("request", lambda r: external.append(r.url) if r.url.startswith("http") and
                    not r.url.startswith(env.url + "/") else None)
            page.goto((env.root / "微信会话管理.html").as_uri())
            page.click('#people [data-id="123@chatroom"]')
            page.click('#inspector [data-do=digest]')
            panel = page.get_by_role("dialog", name="聊天整理 · 产品交流小组")
            panel.locator("article").first.wait_for()
            self.assertEqual(panel.locator("h3").all_text_contents().count("小叶 (1)"), 1)
            self.assertIn("小叶 (2)", panel.inner_text())
            self.assertNotIn("入群通知", panel.inner_text())
            self.assertEqual(panel.inner_text().count("example.org"), 1)
            panel.locator(".speaker").select_option("another")
            self.assertEqual(panel.locator("article").count(), 1)
            self.assertIn("另外一位", panel.inner_text())
            panel.locator(".speaker").select_option("")
            panel.locator('[data-view="1"]').click()
            panel.locator(".category").select_option(label="图文")
            panel.locator("[type=search]").fill("设计稿")
            self.assertEqual(panel.locator("article").count(), 3)
            self.assertEqual(panel.locator("button.local-image").count(), 2)
            panel.locator("button.local-image").last.click()
            panel.locator("article img").wait_for(timeout=1800)
            self.assertTrue(panel.locator("article img").evaluate("img => img.naturalWidth === 1"))
            panel.locator("[type=search]").fill("")
            for width in (320, 390, 768, 1024, 1440):
                page.set_viewport_size({"width": width, "height": 640})
                self.assertFalse(page.locator("#mediaView,.digest,.digest-range,.digest-filters,.digest-list,.digest-actions")
                                 .evaluate_all("els=>els.some(e=>e.scrollWidth>e.clientWidth+1)"), width)
            for label, count in (("图片", 2), ("文件", 1), ("视频", 1), ("语音", 1), ("链接", 2)):
                panel.locator(".category").select_option(label=label)
                self.assertEqual(panel.locator("article").count(), count, label)
            panel.locator(".context").last.click()
            self.assertIn("example.org", panel.locator("article:focus").inner_text())
            self.assertIn("入群通知", panel.inner_text())
            self.assertEqual(panel.locator("script").count(), 0)
            search = panel.locator("[type=search]")
            search.fill("老李 保留")
            self.assertIn("引用 老李 · 请保留引用", panel.locator("blockquote").inner_text())

            def export():
                with page.expect_download() as event:
                    panel.locator("button.main").click()
                return event.value.path().read_text()

            html = export()
            self.assertIn("明天交付", html)
            self.assertNotIn("附件.pdf", html)
            self.assertNotIn("wxid_", html)
            search.fill("没这条")
            self.assertTrue(panel.locator("button.main").is_disabled())
            search.fill("")
            html = export()
            self.assertNotIn("<img ", html)
            self.assertIn("&lt;script&gt;", html)
            panel.locator("input[type=checkbox]").check()
            html = export()
            self.assertIn("data:image/png;base64,", html)
            self.assertIn("缩略图", html)
            self.assertIn("未嵌入", html)
            self.assertNotIn("<script", html)
            self.assertNotIn("message_0.db", html)
            # A standalone export still renders when the browser is offline.
            export_file = env.root / "review.html"
            export_file.write_text(html)
            page.context.set_offline(True)
            page.goto(export_file.as_uri())
            self.assertEqual(page.locator("img").count(), 1)
            self.assertTrue(page.locator("img").evaluate("img => img.naturalWidth === 1"))
            self.assertEqual(page.locator("script,a").count(), 0)
            self.assertEqual(external, [])
            self.assertEqual(errors, [])
            browser.close()
