"""Browser tests with synthetic messages and stub agents."""

import threading
from unittest import TestCase, mock, skipUnless

import test_wechat_console as fixture
from test_wechat_web import CHROME, sync_playwright


@skipUnless(sync_playwright and CHROME.exists(), "requires local Chrome")
class ReplyWebTests(TestCase):
    def setUp(self):
        self.env = fixture.ConsoleTests()
        self.addCleanup(self.env.doCleanups)
        self.env.setUp()
        self.env.model.bridge.probe = mock.Mock(return_value=(None, ["send"]))
        self.env.model.bridge.submit = mock.Mock()
        installed = mock.patch(
            "wechat_reply_agents.installed",
            return_value={"gemini": ("Gemini CLI", "fake"), "claude": ("Claude Code", "another")},
        )
        installed.start()
        self.addCleanup(installed.stop)
        runner = mock.patch("wechat_reply_agents.run", return_value="你希望打印哪几列？")
        self.run_agent = runner.start()
        self.addCleanup(runner.stop)
        driver = sync_playwright().start()
        self.addCleanup(driver.stop)
        browser = driver.chromium.launch(executable_path=str(CHROME), headless=True)
        self.addCleanup(browser.close)
        page = self.page = browser.new_page(viewport={"width": 1280, "height": 800})
        page.set_default_timeout(5000)
        page.goto((self.env.root / "微信会话管理.html").as_uri())
        page.locator('#people [data-id="123@chatroom"]').click()

    def test_preview_replace_recover_and_no_send(self):
        p = self.page
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        local = p.input_value("#editor textarea")
        self.assertIn("打印", local)
        self.assertTrue(p.is_disabled("#draftGenerate"))
        p.click("#draftContext summary")
        self.assertIn("打印", p.inner_text("#draftLines"))
        self.run_agent.assert_not_called()
        p.select_option("#draftAgent", "claude")
        p.click("#draftGenerate")
        p.locator("#draftUndo").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        self.assertEqual(self.run_agent.call_args.args[0], "claude")
        p.click("#draftUndo")
        self.assertEqual(p.input_value("#editor textarea"), local)
        p.fill("#editor textarea", "我自己写的内容")
        p.select_option("#draftAgent", "gemini")
        p.click("#draftGenerate")
        p.locator("#draftAlternative").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "我自己写的内容")
        self.assertEqual(self.run_agent.call_args.args[0], "gemini")
        for width in [390, 320]:
            p.set_viewport_size({"width": width, "height": 720})
            self.assertFalse(
                p.locator("#editor,#replyAssist,.draftRow,#modal").evaluate_all(
                    "els=>els.some(el=>el.scrollWidth>el.clientWidth+1)"
                )
            )
        p.click("#draftUse")
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        p.reload()
        p.locator("#failure").filter(has_text="已恢复").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), "你希望打印哪几列？")
        self.assertEqual(self.run_agent.call_count, 2)
        self.env.model.bridge.submit.assert_not_called()

    def test_quoted_message_and_stale_preview(self):
        p = self.page
        p.locator(".line [data-do=compose]").first.click()
        p.click("#draftLocal")
        p.locator("#draftAgents").wait_for()
        self.assertIn("导出", p.input_value("#editor textarea"))
        self.assertNotIn("打印", p.text_content("#draftLines"))
        p.keyboard.press("Escape")
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        before = p.input_value("#editor textarea")
        self.env.insert(fixture.ROOM, 2, "不要公开这条新消息")
        p.select_option("#draftAgent", "gemini")
        p.click("#draftGenerate")
        p.locator("#draftStatus").filter(has_text="已变化").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), before)
        self.run_agent.assert_not_called()
        self.env.model.bridge.submit.assert_not_called()

    def test_full_history_for_both_drafts_and_preserves_manual_edits(self):
        for i in range(116):
            self.env.insert(fixture.ROOM, 2, "第%d个历史片段" % i)
        self.env.insert(fixture.ROOM, 2, "希望按月导出")
        self.env.insert(fixture.ROOM, 1, "导出需要哪些字段？")
        self.env.insert(fixture.ROOM, 2, "日期和金额")
        p = self.page
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        self.assertIn("按月", p.input_value("#editor textarea"))
        self.assertIn("日期和金额", p.input_value("#editor textarea"))
        self.assertEqual(p.locator("#draftDepth").count(), 0)
        p.locator("#draftContext summary").filter(has_text="122 条").wait_for()
        p.click("#draftContext summary")
        p.locator("#draftLines").evaluate("el=>{el.scrollTop=0;el.dispatchEvent(new Event('scroll'))}")
        p.locator("#draftLines").evaluate("el=>{el.scrollTop=0;el.dispatchEvent(new Event('scroll'))}")
        self.assertIn("按月导出报表", p.text_content("#draftLines"))
        p.fill("#editor textarea", "手写回复")
        self.assertIn("哪些字段", p.locator("#draftLines .ownTurn").last.text_content())
        p.select_option("#draftAgent", "gemini")
        p.click("#draftGenerate")
        p.locator("#draftStatus").filter(has_text="已结合 122 条").wait_for()
        sent = self.run_agent.call_args.args[2]
        self.assertEqual(len(sent), 122)
        self.assertEqual((sent[-2]["speaker"], sent[-2]["text"]), ("我", "导出需要哪些字段？"))
        self.assertEqual(sent[-1]["text"], "日期和金额")
        self.assertEqual(p.input_value("#editor textarea"), "手写回复")
        self.env.model.bridge.submit.assert_not_called()

    def test_new_message_during_inference_keeps_existing_reply(self):
        started, resume = threading.Event(), threading.Event()

        def delayed(*args):
            started.set()
            resume.wait(5)
            return "过时的建议"

        self.run_agent.side_effect = delayed
        p = self.page
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        before = p.input_value("#editor textarea")
        p.select_option("#draftAgent", "claude")
        p.click("#draftGenerate")
        self.assertTrue(started.wait(3))
        self.env.insert(fixture.ROOM, 2, "刚才的先不做了")
        resume.set()
        p.locator("#draftStatus").filter(has_text="生成期间").wait_for()
        self.assertEqual(p.input_value("#editor textarea"), before)
        self.run_agent.assert_called_once()
        self.env.model.bridge.submit.assert_not_called()

    def test_latest_incoming_sticker_after_my_reply_can_use_agent(self):
        self.env.insert(fixture.ROOM, 1, "A4 还是 A5？")
        table = fixture.events.table_for(fixture.ROOM)
        self.env.con.execute(
            f"INSERT INTO {table} VALUES(NULL,2,unixepoch(),47,'<msg><emoji/></msg>',NULL)"
        )
        p = self.page
        p.click(".toolbar [data-do=suggest]")
        p.locator("#draftAgents").wait_for()
        self.assertIn("选项", p.input_value("#editor textarea"))
        self.assertIn("A4", p.text_content("#draftLines"))
        self.assertIn("表情", p.text_content("#draftLines"))
        p.select_option("#draftAgent", "claude")
        p.click("#draftGenerate")
        p.locator("#draftStatus").filter(has_text="已结合").wait_for()
        sent = self.run_agent.call_args.args[2]
        self.assertIn("表情", sent[-1]["text"])
        self.assertEqual(sent[-2]["text"], "A4 还是 A5？")
        self.env.model.bridge.submit.assert_not_called()
